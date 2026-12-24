import Foundation
import Testing
@testable import AppShared

/// The camera list is one file for all of a person's devices, so losing it here loses it everywhere.
@MainActor
// One at a time, so that this suite never fills the main actor's queue while timing tests run.
@Suite("Camera list: never lost, never replaced", .serialized)
struct CameraListSafetyTests {

    /// A list in memory that can be damaged, refuse a write, or show up late.
    final class Storage: CameraListPersistence.Backend {
        var data: Data?
        var legacy: Data?
        var iCloudHasAnswered = true
        var readError: (any Error)?
        var refusesWrites = false
        var remoteChange: @MainActor () -> Void = {}

        func read() throws -> Data? {
            if let readError { throw readError }
            return data
        }
        func write(_ data: Data) throws {
            if refusesWrites { throw CocoaError(.fileWriteOutOfSpace) }
            self.data = data
        }
        func legacyList() -> Data? { legacy }
        func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) { remoteChange = handler }

        var cameras: [CameraEntry] {
            get throws { try JSONDecoder().decode([CameraEntry].self, from: #require(data)) }
        }
        /// Another device saves the list.
        func replace(with cameras: [CameraEntry]) throws { data = try JSONEncoder().encode(cameras) }
    }

    enum Damage: CaseIterable { case broken, newerVersion, noPermission, notDownloaded }

    private let storage = Storage()
    private let passwords = FakeKeychain()
    private let throwaway = ThrowawayDefaults("list")
    private let porch = CameraEntry(displayName: "Porch", host: "192.0.2.1", username: "admin")
    private let yard = CameraEntry(displayName: "Yard", host: "192.0.2.2", username: "admin")
    private let garage = CameraEntry(displayName: "Garage", host: "192.0.2.3", username: "admin")

    private func launch() -> CameraStore {
        CameraStore(
            listPersistence: CameraListPersistence(backend: storage, errors: AppErrorRecorder(storeURL: nil)),
            preferences: AppPreferences(defaults: throwaway.defaults),
            keychainStore: CameraKeychainStore(items: passwords))
    }

    /// Damages the list, does something, checks that the list is as it was, and repairs it.
    private func damaging(_ damage: Damage, while body: () throws -> Void) throws {
        let good = storage.data
        switch damage {
        case .broken: storage.data = Data("[{".utf8)
        case .newerVersion:
            let text = try #require(good.map { String(decoding: $0, as: UTF8.self) })
            storage.data = Data(text.replacingOccurrences(of: #""h264""#, with: #""h999""#).utf8)
        case .noPermission: storage.readError = CocoaError(.fileReadNoPermission)
        case .notDownloaded: storage.readError = CocoaError(.ubiquitousFileUnavailable)
        }
        let damaged = storage.data
        #expect(damage == .noPermission || damage == .notDownloaded || damaged != good)
        try body()
        #expect(storage.data == damaged)
        storage.readError = nil
        storage.data = good
    }

    @Test("Unreadable at launch: nothing is added or lost, and the next try finds the cameras", arguments: Damage.allCases)
    func unreadableAtLaunch(damage: Damage) throws {
        try storage.replace(with: [porch, yard])
        var store: CameraStore!
        try damaging(damage) {
            store = launch()
            #expect(store.camerasAreMissing)
            #expect(!store.add(garage, password: "secret"))
            #expect(store.cameras.isEmpty)
            #expect(passwords.stored.isEmpty)
            store.reloadFromStorageIfChanged()
            #expect(store.camerasAreMissing)
        }
        storage.remoteChange()
        #expect(store.cameras == [porch, yard])
        #expect(!store.camerasAreMissing)
    }

    @Test("Readable again, but nobody has looked yet: a new camera joins the list", arguments: Damage.allCases)
    func readableAgain(damage: Damage) throws {
        try storage.replace(with: [porch, yard])
        var store: CameraStore!
        try damaging(damage) { store = launch() }
        #expect(store.add(garage, password: "secret"))
        #expect(store.cameras == [porch, yard, garage])
        #expect(try storage.cameras == [porch, yard, garage])
    }

    @Test("Unreadable later: changes are undone, the person is told, and the password stays", arguments: Damage.allCases)
    func unreadableLater(damage: Damage) throws {
        try storage.replace(with: [porch, yard])
        passwords.stored = [porch.id.uuidString: "secret"]
        let store = launch()
        try damaging(damage) {
            store.setGridPreset(.twoByTwo, for: porch.id)
            #expect(store.listSaveFailed)
            store.rename(porch.id, to: "Front")
            store.remove(porch.id)
            #expect(store.cameras == [porch, yard])
            #expect(passwords.stored == [porch.id.uuidString: "secret"])
            #expect(!store.camerasAreMissing)
        }
        store.rename(porch.id, to: "Front")
        #expect(try storage.cameras.map(\.displayName) == ["Front", "Yard"])
    }

    @Test("A write that fails is undone and told; what the app notes by itself stays, quietly")
    func failedWrite() throws {
        try storage.replace(with: [porch])
        let store = launch()
        storage.refusesWrites = true

        store.recordTLSFingerprint("pin", for: porch.id)
        #expect(store.cameras.first?.tlsFingerprint == "pin")
        #expect(!store.listSaveFailed)

        #expect(!store.add(garage, password: "secret"))
        store.setGridPreset(.twoByTwo, for: porch.id)
        #expect(store.listSaveFailed)
        #expect(store.cameras.map(\.id) == [porch.id])
        #expect(store.cameras.first?.gridPreset == porch.gridPreset)
        #expect(store.cameras.first?.tlsFingerprint == "pin")
        #expect(passwords.stored.isEmpty)
        #expect(try storage.cameras == [porch])
    }

    // MARK: - A list that shows up late

    @Test("New device: the list that shows up keeps the cameras added here", arguments: [true, false])
    func listShowsUp(iCloudReportsIt: Bool) throws {
        let store = launch()
        #expect(store.add(garage, password: "secret"))
        storage.remoteChange()  // our own save
        try storage.replace(with: [porch, yard])
        if iCloudReportsIt {
            storage.remoteChange()
        } else {
            store.setGridPreset(.twoByTwo, for: garage.id)
        }
        #expect(store.cameras.map(\.id) == [porch.id, yard.id, garage.id])
        #expect(try storage.cameras == store.cameras)

        // From here on it's an ordinary list again.
        try storage.replace(with: [yard])
        storage.remoteChange()
        #expect(store.cameras == [yard])
    }

    @Test("New device: a camera renamed or removed elsewhere doesn't come back")
    func changedElsewhere() throws {
        let store = launch()
        #expect(store.add(garage, password: "a"))
        #expect(store.add(yard, password: "b"))
        var renamed = garage
        renamed.displayName = "Shed"
        try storage.replace(with: [renamed])
        storage.remoteChange()
        #expect(store.cameras == [renamed])
        #expect(try storage.cameras == [renamed])
    }

    @Test("Until iCloud has answered, a new list isn't started")
    func beforeICloudAnswers() throws {
        storage.iCloudHasAnswered = false
        let store = launch()
        #expect(!store.camerasAreMissing)
        #expect(!store.add(garage, password: "secret"))
        #expect(storage.data == nil)
        storage.iCloudHasAnswered = true
        #expect(store.add(garage, password: "secret"))
        #expect(try storage.cameras == [garage])
    }

    // MARK: - The list from before iCloud

    @Test("The old local list waits for iCloud, and never replaces its list", arguments: [true, false])
    func legacyList(iCloudHasOne: Bool) throws {
        storage.legacy = try JSONEncoder().encode([yard])
        storage.iCloudHasAnswered = false
        let store = launch()
        #expect(storage.data == nil)
        #expect(store.camerasAreMissing)
        #expect(!store.add(garage, password: "secret"))

        storage.iCloudHasAnswered = true
        if iCloudHasOne { try storage.replace(with: [porch]) }
        storage.remoteChange()
        #expect(store.cameras == (iCloudHasOne ? [porch] : [yard]))
        #expect(try storage.cameras == store.cameras)
    }

    @Test("The old local list stays away when iCloud's can't be read", arguments: Damage.allCases)
    func legacyListAndDamage(damage: Damage) throws {
        storage.legacy = try JSONEncoder().encode([yard])
        try storage.replace(with: [porch])
        try damaging(damage) { #expect(launch().camerasAreMissing) }
    }

    // MARK: - First launch

    @Test("First launch without a list works as before")
    func firstLaunch() throws {
        let store = launch()
        #expect(store.cameras.isEmpty)
        #expect(!store.camerasAreMissing)
        #expect(store.add(porch, password: "secret"))
        #expect(store.add(yard, password: "other"))
        #expect(store.selection == .device(yard.id))
        #expect(passwords.stored == [porch.id.uuidString: "secret", yard.id.uuidString: "other"])
        #expect(launch().cameras == [porch, yard])
        #expect(!store.listSaveFailed)
    }

    // MARK: - The file itself

    @Test("The file: none is nil, one without permission throws, and so does a refused write")
    func file() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "list-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "cameras.json")
        func setMode(_ mode: Int, _ url: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        let storage = ICloudCameraStorage(file: file)

        #expect(try storage.read() == nil)
        try storage.write(Data("a".utf8))
        #expect(try storage.read() == Data("a".utf8))

        try setMode(0o000, file)
        #expect(throws: (any Error).self) { try storage.read() }
        try setMode(0o600, file)
        try setMode(0o500, folder)
        #expect(throws: (any Error).self) { try storage.write(Data("b".utf8)) }
        try setMode(0o700, folder)
        #expect(try storage.read() == Data("a".utf8))
    }

    @Test("iCloud's search: its answer, the ten seconds, and a list it names that isn't here")
    func iCloudSearch() throws {
        /// An answer from iCloud, without iCloud.
        final class Search: NSMetadataQuery {
            nonisolated(unsafe) var names: [URL] = []
            override var results: [Any] { names.map(Item.init(file:)) }
        }
        final class Item: NSMetadataItem {
            private let file: URL
            init(file: URL) {
                self.file = file
                super.init(url: FileManager.default.temporaryDirectory)!
            }
            override func value(forAttribute key: String) -> Any? { key == NSMetadataItemURLKey ? file : nil }
        }
        let folder = URL(filePath: "/nowhere/\(UUID().uuidString)")
        let storage = ICloudCameraStorage(file: folder.appending(path: "Documents/cameras.json"), iCloudHasAnswered: false)
        var changes = 0
        storage.observeRemoteChanges { changes += 1 }
        #expect(!storage.mayStartList(at: .now + .seconds(60)))  // not searching yet

        let search = Search()
        storage.observe(search)
        #expect(!storage.mayStartList(at: .now + .seconds(9)))
        #expect(storage.mayStartList(at: .now + .seconds(11)))
        #expect(!storage.iCloudHasAnswered)
        #expect(try storage.read() == nil)

        NotificationCenter.default.post(name: .NSMetadataQueryDidFinishGathering, object: search)
        #expect(storage.iCloudHasAnswered)
        #expect(storage.mayStartList())
        #expect(changes == 1)

        search.names = [folder.appending(path: "Documents/Copies/cameras.json")]
        #expect(try storage.read() == nil)
        search.names.append(folder.appending(path: "Documents/cameras.json"))
        #expect(throws: CocoaError.self) { try storage.read() }
        NotificationCenter.default.post(name: .NSMetadataQueryDidUpdate, object: search)
        #expect(changes == 2)
    }
}

/// Passwords in memory, never in the real Keychain.
private final class FakeKeychain: KeychainItems {
    var stored: [String: String] = [:]
    func read(account: String, synced: Bool) -> String? { synced ? nil : stored[account] }
    func write(_ password: String, account: String, synced: Bool) -> Bool {
        stored[account] = password
        return true
    }
    func delete(account: String, synced: Bool) { if !synced { stored[account] = nil } }
    func modified(account: String, synced: Bool) -> Date? { nil }
}
