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
        var legacyError: (any Error)?
        var iCloudHasAnswered = true
        var waitedLongEnough = false
        var mayStartList: Bool { iCloudHasAnswered || waitedLongEnough }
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
        func legacyList() throws -> Data? {
            if let legacyError { throw legacyError }
            return legacy
        }
        func conflict() -> CameraListPersistence.Conflict? { nil }
        func inOneStep(_ body: () throws -> Void) throws { try body() }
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
    private let errors = AppErrorRecorder(storeURL: nil)
    private let porch = CameraEntry(displayName: "Porch", host: "192.0.2.1", username: "admin")
    private let yard = CameraEntry(displayName: "Yard", host: "192.0.2.2", username: "admin")
    private let garage = CameraEntry(displayName: "Garage", host: "192.0.2.3", username: "admin")

    private func launch(_ backend: (any CameraListPersistence.Backend)? = nil) -> CameraStore {
        let store = CameraStore(
            listPersistence: CameraListPersistence(backend: backend ?? storage, errors: errors),
            preferences: AppPreferences(defaults: throwaway.defaults),
            keychainStore: CameraKeychainStore(items: passwords))
        store.purgePreviews = { _ in }  // the real one creates a folder in the user's caches
        return store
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
            #expect(store.knownCameraIDs == nil)
        }
        storage.remoteChange()
        #expect(store.cameras == [porch, yard])
        #expect(!store.camerasAreMissing)
        #expect(store.knownCameraIDs == [porch.id, yard.id])
    }

    @Test("No list is not an empty list: the cameras may still be on their way", arguments: [true, false])
    func noListYet(iCloudHasAnswered: Bool) throws {
        storage.iCloudHasAnswered = iCloudHasAnswered
        let store = launch()
        #expect(!store.camerasAreMissing)
        #expect(store.knownCameraIDs == nil)
        storage.remoteChange()
        #expect(store.knownCameraIDs == nil)
        if !iCloudHasAnswered {
            #expect(!store.add(garage, password: "secret"))
            #expect(store.knownCameraIDs == nil)
        }
        try storage.replace(with: [porch, yard])
        storage.remoteChange()
        #expect(store.knownCameraIDs == [porch.id, yard.id])
    }

    @Test("The last camera removed, here or elsewhere, is an empty list, also after a restart", arguments: [true, false])
    func lastCameraRemoved(here: Bool) throws {
        try storage.replace(with: [porch])
        let store = launch()
        if here {
            storage.refusesWrites = true
            store.remove(porch.id)
            #expect(store.knownCameraIDs == [porch.id])
            storage.refusesWrites = false
            store.remove(porch.id)
        } else {
            try storage.replace(with: [])
            storage.remoteChange()
        }
        #expect(store.knownCameraIDs == [])
        #expect(launch().knownCameraIDs == [])

        storage.readError = CocoaError(.fileReadNoPermission)
        store.reloadFromStorageIfChanged()
        #expect(store.camerasAreMissing)
        #expect(store.knownCameraIDs == nil)
    }

    @Test("A first list, saved here or empty from elsewhere, counts at once", arguments: [true, false])
    func firstList(here: Bool) throws {
        let store = launch()
        if here {
            #expect(store.add(garage, password: "secret"))
        } else {
            try storage.replace(with: [])
            storage.remoteChange()
        }
        #expect(store.knownCameraIDs == (here ? [garage.id] : []))
    }

    // MARK: - What the widgets have

    enum Detour: CaseIterable { case signedOutAndIn, yesterdaysList, joinedLists }

    @Test("A camera missing from an old or another list keeps its new pictures and alerts", arguments: Detour.allCases)
    func missingForAWhile(detour: Detour) throws {
        let container = ThrowawayContainer()
        for camera in [porch, yard, garage] {
            try SharedContainer.saveSnapshot(Data(), cameraID: camera.id, channel: 0, cameraName: camera.displayName, in: container.url)
            try SharedContainer.appendMotionEvent(.init(
                id: UUID(), cameraID: camera.id, channel: 0, cameraName: camera.displayName, timestamp: .now,
                aiTags: [], triggerFrameRelativePath: nil), in: container.url)
        }
        func check(_ store: CameraStore, finds cameras: [CameraEntry]) throws {
            let listed = try #require(store.knownCameraIDs)
            #expect(listed == Set(cameras.map(\.id)))
            #expect(!SharedContainer.forgetCameras(except: listed, now: .now + 6 * 24 * 60 * 60, in: container.url))
        }
        let store: CameraStore
        switch detour {
        case .signedOutAndIn:  // this device still has its list from before iCloud
            try storage.replace(with: [porch])
            try check(launch(), finds: [porch])
            try storage.replace(with: [porch, yard, garage])
            store = launch()
        case .yesterdaysList:
            try storage.replace(with: [porch, yard])
            store = launch()
            try check(store, finds: [porch, yard])
            try storage.replace(with: [porch, yard, garage])
            storage.remoteChange()
        case .joinedLists:  // iCloud shows the version without a camera first
            try storage.replace(with: [porch, yard, garage])
            store = launch()
            try storage.replace(with: [porch])
            storage.remoteChange()
            try check(store, finds: [porch])
            try storage.replace(with: [porch, yard, garage])
            storage.remoteChange()
        }
        try check(store, finds: [porch, yard, garage])
        #expect(SharedContainer.readLatestSnapshots(in: container.url).count == 3)
        #expect(SharedContainer.readRecentMotionEvents(in: container.url).count == 3)
        for camera in [porch, yard, garage] {
            #expect(try SharedContainer.saveSnapshot(Data(), cameraID: camera.id, channel: 0, cameraName: "", in: container.url))
        }
    }

    @Test("A camera removed here takes its pictures along once that is saved, until another device brings it back")
    func removedHere() async throws {
        let container = ThrowawayContainer()
        func save(_ camera: CameraEntry) throws -> Bool {
            try SharedContainer.saveSnapshot(Data(), cameraID: camera.id, channel: 0, cameraName: camera.displayName, in: container.url)
        }
        try storage.replace(with: [porch, yard])
        let store = launch()
        #expect(try save(porch) && save(yard))
        storage.refusesWrites = true
        store.remove(porch.id)
        #expect(try save(porch))

        storage.refusesWrites = false
        await withCheckedContinuation { done in
            store.purgePreviews = { _ in
                SharedContainer.forgetCameras(in: container.url)
                done.resume()
            }
            store.remove(porch.id)
        }
        #expect(SharedContainer.readLatestSnapshots(in: container.url).map(\.cameraName) == ["Yard"])
        #expect(try !save(porch) && save(yard))

        try storage.replace(with: [porch, yard])
        storage.remoteChange()
        #expect(try save(porch))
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
            #expect(store.listIsUnreadable)  // so that coming to the front tries again
            store.rename(porch.id, to: "Front")
            store.remove(porch.id)
            #expect(store.cameras == [porch, yard])
            #expect(passwords.stored == [porch.id.uuidString: "secret"])
            #expect(!store.camerasAreMissing)
        }
        store.rename(porch.id, to: "Front")
        #expect(try storage.cameras.map(\.displayName) == ["Front", "Yard"])
    }

    @Test("A reload that finds the list unreadable says so and keeps the cameras", arguments: Damage.allCases)
    func reloadUnreadable(damage: Damage) throws {
        try storage.replace(with: [porch])
        let store = launch()
        try damaging(damage) {
            storage.remoteChange()
            #expect(store.listIsUnreadable)
            #expect(store.cameras == [porch])
        }
        store.reloadFromStorageIfChanged()
        #expect(!store.listIsUnreadable)
    }

    @Test("Unreadable at launch, then read only by a change that fails: the cameras don't seem gone")
    func readButNotShown() throws {
        try storage.replace(with: [porch])
        storage.readError = CocoaError(.fileReadNoPermission)
        let store = launch()
        storage.readError = nil
        storage.refusesWrites = true
        #expect(!store.add(garage, password: "secret"))
        #expect(store.camerasAreMissing)
        store.reloadFromStorageIfChanged()
        #expect(store.cameras == [porch])
        #expect(!store.listIsUnreadable)
    }

    @Test("A refused change leaves the camera's session as it was")
    func refusedChangeAndSession() throws {
        try storage.replace(with: [porch])
        passwords.stored = [porch.id.uuidString: "secret"]
        let store = launch()
        store.recordTLSFingerprint("pin", for: porch.id)
        let session = try #require(store.session(for: porch.id))
        storage.refusesWrites = true
        store.rename(porch.id, to: "Front")
        #expect(session.entry.displayName == "Porch")
        store.trust("new", for: porch.id)
        #expect(store.sessions[porch.id] === session)
        #expect(store.cameras.first?.tlsFingerprint == "pin")
        store.remove(porch.id)
        #expect(store.sessions[porch.id] === session)
    }

    @Test("A new certificate is asked about once, and never after the person trusted it")
    func newCertificate() throws {
        try storage.replace(with: [porch])
        passwords.stored = [porch.id.uuidString: "secret"]
        let store = launch()
        store.recordTLSFingerprint("old", for: porch.id)
        store.recordTLSFingerprint("new", for: porch.id)
        #expect(store.cameras.first?.tlsFingerprint == "old")
        let first = try #require(store.session(for: porch.id))
        let change = TrustChangeRequest(deviceID: porch.id, expected: "old", observed: "new")
        store.certificateChanged(change, in: first)
        #expect(store.pendingTrustChange == change)

        store.trust("new", for: porch.id)
        store.pendingTrustChange = nil
        let second = try #require(store.sessions[porch.id])
        #expect(second !== first)
        // The old session signs out and sees the new certificate again.
        store.certificateChanged(change, in: first)
        #expect(store.pendingTrustChange == nil)
        #expect(store.sessions[porch.id] === second)

        // Another device trusted it, and this session still expects the old one.
        store.pendingTrustChange = change
        store.certificateChanged(change, in: second)
        #expect(store.pendingTrustChange == nil)
        #expect(store.sessions[porch.id] !== second)
    }

    @Test("A list that stays unreadable is recorded once, not on every try")
    func recordedOnce() async throws {
        try storage.replace(with: [porch])
        let store = launch()
        storage.readError = CocoaError(.fileReadNoPermission)
        for _ in 0..<5 { store.reloadFromStorageIfChanged() }
        storage.readError = nil
        store.reloadFromStorageIfChanged()
        storage.readError = CocoaError(.fileReadNoPermission)
        store.reloadFromStorageIfChanged()
        await errors.record(.persistence(.write(path: "last")))
        for _ in 0..<500 where await errors.snapshot().count <= 3 { await Task.yield() }
        #expect(await errors.snapshot().count == 3)
    }

    @Test("Sharing passwords is off limits while the cameras are missing")
    func passwordSharing() throws {
        // The switch is a real preference, so put it back.
        let original = UserDefaults.standard.object(forKey: Keychain.syncDefaultsKey)
        defer { UserDefaults.standard.set(original, forKey: Keychain.syncDefaultsKey) }
        try storage.replace(with: [porch])
        storage.readError = CocoaError(.fileReadNoPermission)
        let store = launch()
        store.migrateKeychainSync(toSync: true)
        #expect(!store.iCloudKeychainSyncEnabled)
    }

    @Test("A write that fails is undone and told; what the app notes by itself stays, quietly")
    func failedWrite() throws {
        try storage.replace(with: [porch])
        let store = launch()
        storage.refusesWrites = true

        store.recordTLSFingerprint("pin", for: porch.id)
        store.recordDualLens(deviceID: porch.id, channel: 2)
        #expect(store.cameras.first?.tlsFingerprint == "pin")
        #expect(store.isDualLensOverride(deviceID: porch.id, channel: 2))
        #expect(!store.listSaveFailed)

        #expect(!store.add(garage, password: "secret"))
        store.setGridPreset(.twoByTwo, for: porch.id)
        #expect(store.listSaveFailed)
        #expect(store.cameras.map(\.id) == [porch.id])
        #expect(store.cameras.first?.gridPreset == porch.gridPreset)
        #expect(store.cameras.first?.tlsFingerprint == "pin")
        #expect(passwords.stored.isEmpty)
        #expect(try storage.cameras == [porch])

        // What was noted goes along with the next change.
        storage.refusesWrites = false
        #expect(store.add(garage, password: "secret"))
        #expect(try storage.cameras.first?.tlsFingerprint == "pin")
        #expect(try storage.cameras.first?.dualLensOverrides == [2])
    }

    // MARK: - Changes on two devices

    @Test("A change here keeps what another device changed, reported or not", arguments: [true, false])
    func bothChanged(iCloudReportsIt: Bool) throws {
        try storage.replace(with: [porch, yard, garage])
        let store = launch()
        let attic = CameraEntry(displayName: "Attic", host: "192.0.2.4", username: "admin")
        let hall = CameraEntry(displayName: "Hall", host: "192.0.2.5", username: "admin")
        var shed = yard
        shed.displayName = "Shed"
        // Elsewhere: Yard renamed, Garage removed, Attic added at the front.
        try storage.replace(with: [attic, porch, shed])
        if iCloudReportsIt { storage.remoteChange() }

        store.rename(porch.id, to: "Front")
        #expect(store.add(hall, password: "secret"))
        #expect(store.cameras.map(\.displayName) == ["Attic", "Front", "Shed", "Hall"])
        #expect(try storage.cameras == store.cameras)
    }

    @Test("Both sides changed one camera: ours wins, but a removal stays a removal")
    func sameCamera() throws {
        try storage.replace(with: [porch, yard, garage])
        let store = launch()
        var theirs = porch
        theirs.displayName = "Theirs"
        try storage.replace(with: [theirs, garage])
        store.rename(porch.id, to: "Ours")
        #expect(store.cameras.map(\.displayName) == ["Ours", "Garage"])

        // Removed here, changed there.
        theirs = garage
        theirs.displayName = "Theirs"
        try storage.replace(with: [store.cameras[0], theirs])
        store.remove(garage.id)
        #expect(store.cameras.map(\.displayName) == ["Ours"])

        // Removed there, changed here.
        try storage.replace(with: [])
        store.rename(porch.id, to: "Late")
        #expect(store.cameras.isEmpty)
        #expect(try storage.cameras.isEmpty)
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

        // From here on it's an ordinary list again: nothing joins a second time.
        let hall = CameraEntry(displayName: "Hall", host: "192.0.2.5", username: "admin")
        try storage.replace(with: [hall])
        storage.remoteChange()
        #expect(store.cameras == [hall])
    }

    /// The person adds a camera that is in a list this device has, but hasn't looked at.
    @Test("A camera added just after another device added it is there once, and has the password", arguments: [true, false])
    func addedOnBoth(hasOther: Bool) throws {
        let store = launch()
        if hasOther { #expect(store.add(garage, password: "secret")) }
        var theirs = yard
        theirs.tlsFingerprint = "yard"
        try storage.replace(with: [porch, theirs])
        #expect(store.add(CameraEntry(displayName: "Again", host: yard.host, username: "admin"), password: "yard"))
        #expect(store.cameras == [porch, theirs] + (hasOther ? [garage] : []))
        #expect(try storage.cameras == store.cameras)
        #expect(store.selection == .device(yard.id))
        #expect(passwords.stored[yard.id.uuidString] == "yard")
        #expect(passwords.stored.count == (hasOther ? 2 : 1))
    }

    @Test("New device: it stays protected when the app starts again", arguments: [1, 3])
    func listShowsUpAfterRestart(restarts: Int) throws {
        #expect(launch().add(garage, password: "secret"))
        var store = launch()
        for _ in 1..<restarts { store = launch() }
        try storage.replace(with: [porch])
        storage.remoteChange()
        #expect(store.cameras.map(\.id) == [porch.id, garage.id])

        // Joined once, also after another start.
        store = launch()
        try storage.replace(with: [yard])
        storage.remoteChange()
        #expect(store.cameras == [yard])
    }

    @Test("New device: it stays protected when its own list couldn't be read at the next start", arguments: [true, false])
    func listShowsUpAfterUnreadableStart(iCloudReportsIt: Bool) throws {
        #expect(launch().add(garage, password: "secret"))
        storage.readError = CocoaError(.fileReadNoPermission)
        let store = launch()
        storage.readError = nil
        if iCloudReportsIt { storage.remoteChange() } else { #expect(store.add(yard, password: "other")) }
        let ours = iCloudReportsIt ? [garage] : [garage, yard]
        #expect(store.cameras == ours)
        try storage.replace(with: [porch])
        storage.remoteChange()
        #expect(store.cameras == [porch] + ours)
    }

    @Test("New device: an unsaved note isn't taken for a change from another device")
    func unsavedNote() throws {
        let store = launch()
        #expect(store.add(garage, password: "secret"))
        storage.refusesWrites = true
        store.recordDualLens(deviceID: garage.id, channel: 0)
        storage.remoteChange()
        #expect(store.isDualLensOverride(deviceID: garage.id, channel: 0))
        storage.refusesWrites = false
        try storage.replace(with: [porch])
        storage.remoteChange()
        #expect(store.cameras.map(\.id) == [porch.id, garage.id])
    }

    @Test("New device: a camera added after another was removed is kept, too")
    func addedAgain() throws {
        let store = launch()
        #expect(store.add(garage, password: "a"))
        store.remove(garage.id)
        #expect(store.add(yard, password: "b"))
        try storage.replace(with: [porch])
        storage.remoteChange()
        #expect(store.cameras.map(\.id) == [porch.id, yard.id])
    }

    @Test("New device: a join that can't be saved loses nothing and alarms nobody", arguments: [true, false])
    func joinRefused(iCloudReportsIt: Bool) throws {
        let store = launch()
        #expect(store.add(garage, password: "secret"))
        try storage.replace(with: [porch])
        storage.refusesWrites = true
        if iCloudReportsIt { storage.remoteChange() } else { store.recordUID("uid", for: garage.id) }
        #expect(!store.listSaveFailed)
        storage.refusesWrites = false
        storage.remoteChange()
        #expect(store.cameras.map(\.id) == [porch.id, garage.id])
        #expect(try storage.cameras == store.cameras)
    }

    @Test("New device: a camera renamed or removed elsewhere doesn't come back", arguments: [true, false])
    func changedElsewhere(iCloudReportsIt: Bool) throws {
        let store = launch()
        #expect(store.add(garage, password: "a"))
        #expect(store.add(yard, password: "b"))
        var renamed = garage
        renamed.displayName = "Shed"
        try storage.replace(with: [renamed])
        if iCloudReportsIt { storage.remoteChange() } else { #expect(store.add(porch, password: "c")) }
        #expect(store.cameras == (iCloudReportsIt ? [renamed] : [renamed, porch]))
        #expect(try storage.cameras == store.cameras)

        // That list came from ours, so it has been shared: it may be replaced now.
        try storage.replace(with: [])
        storage.remoteChange()
        #expect(store.cameras.isEmpty)
    }

    /// The one case in which a removed camera returns: nothing tells this
    /// list from one made without us. It happens once per device at most.
    @Test("New device: when others remove every camera it added before it saw a change of theirs, they return")
    func comesBackOnce() throws {
        let store = launch()
        #expect(store.add(garage, password: "a"))
        try storage.replace(with: [porch])  // Garage removed elsewhere, Porch added
        storage.remoteChange()
        #expect(store.cameras.map(\.id) == [porch.id, garage.id])
        try storage.replace(with: [porch])
        storage.remoteChange()
        #expect(store.cameras == [porch])
    }

    @Test("Until iCloud has answered, a new list isn't started, but nobody waits forever")
    func beforeICloudAnswers() throws {
        storage.iCloudHasAnswered = false
        let store = launch()
        #expect(!store.camerasAreMissing)
        #expect(!store.add(garage, password: "secret"))
        #expect(storage.data == nil)
        #expect(!store.camerasAreMissing)
        storage.waitedLongEnough = true
        #expect(store.add(garage, password: "secret"))
        #expect(try storage.cameras == [garage])

        // iCloud did have one.
        try storage.replace(with: [porch])
        storage.iCloudHasAnswered = true
        storage.remoteChange()
        #expect(store.cameras.map(\.id) == [porch.id, garage.id])
    }

    @Test("A refused first camera leaves no mark: one replaced elsewhere later stays gone", arguments: [true, false])
    func refusedFirstCamera(listArrivesWhileRunning: Bool) throws {
        storage.iCloudHasAnswered = false
        #expect(!launch().add(garage, password: "secret"))
        if !listArrivesWhileRunning { try storage.replace(with: [porch]) }
        let store = launch()
        try storage.replace(with: [porch])
        storage.iCloudHasAnswered = true
        storage.remoteChange()
        #expect(store.cameras == [porch])

        try storage.replace(with: [yard])
        storage.remoteChange()
        #expect(store.cameras == [yard])
        #expect(try storage.cameras == [yard])
    }

    // MARK: - Shortcuts

    @Test("Shortcuts says why there are no cameras to pick", arguments: Damage.allCases)
    func shortcuts(damage: Damage) throws {
        let list = CameraListPersistence(backend: storage, errors: errors)
        #expect(try CameraEntityQuery.loadCameras(from: list).isEmpty)  // a person without cameras
        try storage.replace(with: [porch, yard])
        try damaging(damage) {
            let error = #expect(throws: CameraEntityQuery.ListUnavailable.self) {
                try CameraEntityQuery.loadCameras(from: list)
            }
            #expect(error.map { String(localized: $0.localizedStringResource) } == UnreadableCameraListView.message)
        }
        #expect(try CameraEntityQuery.loadCameras(from: list).map(\.displayName) == ["Porch", "Yard"])
    }

    // MARK: - The list from before iCloud

    @Test("The old local list waits for iCloud, and never replaces its list", arguments: [true, false])
    func legacyList(iCloudHasOne: Bool) throws {
        storage.legacy = try JSONEncoder().encode([yard])
        storage.iCloudHasAnswered = false
        let store = launch()
        #expect(storage.data == nil)
        #expect(store.camerasAreMissing)
        storage.waitedLongEnough = true  // that is only for a new list
        #expect(!store.add(garage, password: "secret"))
        #expect(storage.data == nil)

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

    @Test("The old local list never replaces cameras on screen, even if iCloud's file is gone")
    func legacyListAndMissingFile() throws {
        storage.legacy = try JSONEncoder().encode([garage])
        try storage.replace(with: [porch, yard])
        let store = launch()
        storage.data = nil
        storage.remoteChange()
        #expect(store.cameras == [porch, yard])
        #expect(storage.data == nil)
        store.rename(porch.id, to: "Front")
        #expect(store.cameras.map(\.displayName) == ["Front", "Yard"])
        #expect(try storage.cameras == store.cameras)
    }

    @Test("An old local list that can't be decoded blocks only until iCloud has answered")
    func brokenLegacyList() throws {
        storage.legacy = Data("[{".utf8)
        storage.iCloudHasAnswered = false
        let store = launch()
        #expect(store.camerasAreMissing)
        storage.iCloudHasAnswered = true
        storage.remoteChange()
        #expect(!store.camerasAreMissing)
        #expect(store.add(garage, password: "secret"))
        #expect(try storage.cameras == [garage])
        // Starting anew here is protected like on a new device.
        try storage.replace(with: [porch])
        storage.remoteChange()
        #expect(store.cameras == [porch, garage])
    }

    @Test("An old local list without permission still blocks")
    func lockedLegacyList() throws {
        storage.legacyError = CocoaError(.fileReadNoPermission)
        let store = launch()
        #expect(store.camerasAreMissing)
        #expect(!store.add(garage, password: "secret"))
        #expect(storage.data == nil)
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

    /// Is told about the file as iCloud is, while the one who wants it waits.
    private final class Neighbor: NSObject, NSFilePresenter, @unchecked Sendable {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        private(set) var requests: [String] = []
        private let beforeWriter: @Sendable (Neighbor) -> Void

        init(of file: URL, beforeWriter: @escaping @Sendable (Neighbor) -> Void = { _ in }) {
            presentedItemURL = file
            self.beforeWriter = beforeWriter
            presentedItemOperationQueue.maxConcurrentOperationCount = 1
        }

        func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
            requests.append("read")
            reader(nil)
        }
        func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
            requests.append("write")
            beforeWriter(self)
            writer(nil)
        }
        func savePresentedItemChanges(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
            requests.append("save first")
            completionHandler(nil)
        }
        func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
            requests.append("delete")
            completionHandler(nil)
        }
    }

    @Test("The file: for others, reading and saving is one step, and a plain one has no conflict")
    func fileInOneStep() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "list-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "cameras.json")
        let storage = ICloudCameraStorage(file: file)
        try storage.write(Data("a".utf8))
        #expect(storage.conflict() == nil)

        func requests(during body: () throws -> Void) rethrows -> [String] {
            let neighbor = Neighbor(of: file)
            NSFileCoordinator.addFilePresenter(neighbor)
            defer { NSFileCoordinator.removeFilePresenter(neighbor) }
            try body()
            neighbor.presentedItemOperationQueue.waitUntilAllOperationsAreFinished()
            return neighbor.requests
        }
        let step = try requests {
            try storage.inOneStep {
                #expect(try storage.read() == Data("a".utf8))
                try storage.write(Data("b".utf8))
                #expect(try storage.read() == Data("b".utf8))
            }
        }
        #expect(step == ["write", "save first"])

        struct Failure: Error {}
        #expect(throws: Failure.self) { try storage.inOneStep { throw Failure() } }
        // The step is over, also after an error.
        #expect(try requests { try storage.write(Data("c".utf8)) } == ["write", "save first"])
        #expect(try requests { _ = try storage.read() } == ["read", "save first"])
        #expect(try storage.read() == Data("c".utf8))
    }

    /// The coordinator hands out the new place of a file that was moved while we waited.
    @Test("The file is renamed or deleted while we wait for it: that one isn't taken for the list",
          arguments: ["cameras 2.json", ".Trash/cameras.json"])
    func fileMovedMeanwhile(newName: String) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "list-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appending(path: ".Trash"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "cameras.json"), moved = folder.appending(path: newName)
        let storage = ICloudCameraStorage(file: file)
        try storage.write(Data("ours".utf8))

        let neighbor = Neighbor(of: file) { neighbor in
            let iCloud = NSFileCoordinator(filePresenter: neighbor)
            iCloud.coordinate(writingItemAt: file, options: .forMoving, writingItemAt: moved, options: .forReplacing, error: nil) {
                try? FileManager.default.moveItem(at: $0, to: $1)
                iCloud.item(at: $0, didMoveTo: $1)
            }
        }
        NSFileCoordinator.addFilePresenter(neighbor)
        defer { NSFileCoordinator.removeFilePresenter(neighbor) }
        #expect(throws: CocoaError.self) { try storage.write(Data("new".utf8)) }
        #expect(try Data(contentsOf: moved) == Data("ours".utf8))
    }

    /// An answer from iCloud, without iCloud.
    private final class Search: NSMetadataQuery {
        nonisolated(unsafe) var names: [URL] = []
        override var results: [Any] { names.map(Item.init(file:)) }

        private final class Item: NSMetadataItem {
            private let file: URL
            init(file: URL) {
                self.file = file
                super.init(url: FileManager.default.temporaryDirectory)!
            }
            override func value(forAttribute key: String) -> Any? { key == NSMetadataItemURLKey ? file : nil }
        }
    }

    /// The real storage, but in a temporary folder.
    private struct FileBackend: CameraListPersistence.Backend {
        let storage: ICloudCameraStorage
        var afterWriting: () throws -> Void = {}
        func read() throws -> Data? { try storage.read() }
        func write(_ data: Data) throws {
            try storage.write(data)
            try afterWriting()
        }
        func conflict() -> CameraListPersistence.Conflict? { storage.conflict() }
        func inOneStep(_ body: () throws -> Void) throws { try storage.inOneStep(body) }
        func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) { storage.observeRemoteChanges(handler) }
    }

    /// iCloud's folder, but a temporary one.
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "list-\(UUID().uuidString)/Documents")
        var file: URL { url.appending(path: "cameras.json") }
        private let start = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded() - 100)

        init() throws {
            try FileManager.default.createDirectory(at: url.appending(path: "Old/Documents"), withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        @discardableResult
        func save(_ cameras: [CameraEntry], as name: String, date: TimeInterval) throws -> URL {
            let file = url.appending(path: name)
            try JSONEncoder().encode(cameras).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(date)], ofItemAtPath: file.path)
            return file
        }
    }

    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    /// Returns when everyone who asked for the file before is done with it.
    private func othersAreDone(with file: URL) async {
        await withCheckedContinuation { done in
            // Not the main queue: while it waits for the file, this could never let go of it.
            NSFileCoordinator().coordinate(with: [.writingIntent(with: file)], queue: OperationQueue()) { @Sendable _ in
                done.resume()
            }
        }
    }

    /// Apple's TN2336: two new files with one name aren't versions, iCloud renames one.
    @Test("Two devices each created a list: the one that iCloud renamed is joined, and then deleted")
    func renamedList() async throws {
        let folder = try Folder()
        var newerPorch = porch
        newerPorch.displayName = "Front"
        let file = try folder.save([garage, porch], as: "cameras.json", date: 10)
        let second = try folder.save([yard, newerPorch], as: "cameras 2.json", date: 20)
        let hall = CameraEntry(displayName: "Hall", host: "192.0.2.4", username: "admin")
        let tenth = try folder.save([hall], as: "cameras 10.json", date: 5)
        let broken = try folder.save([], as: "cameras 3.json", date: 5)
        try Data("[{".utf8).write(to: broken)
        let attic = CameraEntry(displayName: "Attic", host: "192.0.2.5", username: "admin")
        let monthOld = try folder.save([garage, attic], as: "cameras 4.json", date: -31 * 86_400)
        let others = try ["cameras.json 2.json", "cameras old.json", "my cameras 2.json", "cameras 2.json.txt", "Old/cameras 2.json"]
            .map { try folder.save([CameraEntry(displayName: $0, host: "192.0.2.9", username: "admin")], as: $0, date: 30) }

        let storage = ICloudCameraStorage(file: file)
        let store = launch(FileBackend(storage: storage))
        #expect(store.cameras == [garage, porch])  // iCloud hasn't named the others yet
        let search = Search()
        search.names = [file, second, tenth, broken, monthOld] + others
        storage.observe(search)
        NotificationCenter.default.post(name: .NSMetadataQueryDidFinishGathering, object: search)

        #expect(store.cameras == [garage, newerPorch, yard, hall, attic])
        #expect(try JSONDecoder().decode([CameraEntry].self, from: Data(contentsOf: file)) == store.cameras)
        for joined in [second, tenth, monthOld] {
            await othersAreDone(with: joined)
            #expect(!exists(joined))
        }
        for other in others + [broken] { #expect(exists(other)) }

        store.remove(yard.id)
        NotificationCenter.default.post(name: .NSMetadataQueryDidUpdate, object: search)  // still names the deleted one
        #expect(store.cameras == [garage, newerPorch, hall, attic])
        #expect(!store.listSaveFailed)
    }

    @Test("iCloud brings a newer renamed list just before we delete the one we joined: it is joined, too")
    func renamedListChanges() async throws {
        let folder = try Folder()
        try folder.save([porch], as: "cameras.json", date: 10)
        let second = try folder.save([yard], as: "cameras 2.json", date: 20)
        let storage = ICloudCameraStorage(file: folder.file)
        let search = Search()
        search.names = [folder.file, second]
        storage.observe(search)
        var newer: [CameraEntry]? = [yard, garage]
        let store = launch(FileBackend(storage: storage) {
            if let cameras = newer { try folder.save(cameras, as: "cameras 2.json", date: 30) }
            newer = nil
        })
        #expect(store.cameras == [porch, yard])
        await othersAreDone(with: second)
        #expect(exists(second))

        NotificationCenter.default.post(name: .NSMetadataQueryDidUpdate, object: search)
        #expect(store.cameras == [porch, yard, garage])
        await othersAreDone(with: second)
        #expect(!exists(second))
    }

    @Test("iCloud makes the renamed list the file just before we delete it: it stays")
    func renamedListBecomesTheFile() async throws {
        let folder = try Folder()
        let file = try folder.save([porch], as: "cameras.json", date: 10)
        let second = try folder.save([yard], as: "cameras 2.json", date: 20)
        let storage = ICloudCameraStorage(file: file)
        let search = Search()
        search.names = [file, second]
        storage.observe(search)
        let neighbor = Neighbor(of: second) { neighbor in
            let iCloud = NSFileCoordinator(filePresenter: neighbor)
            iCloud.coordinate(writingItemAt: second, options: .forMoving, writingItemAt: file, options: .forReplacing, error: nil) {
                // We are asked again for every later writer.
                guard FileManager.default.fileExists(atPath: $0.path) else { return }
                try? FileManager.default.removeItem(at: $1)
                try? FileManager.default.moveItem(at: $0, to: $1)
                iCloud.item(at: $0, didMoveTo: $1)
            }
        }
        NSFileCoordinator.addFilePresenter(neighbor)
        defer { NSFileCoordinator.removeFilePresenter(neighbor) }
        #expect(launch(FileBackend(storage: storage)).cameras == [porch, yard])
        _ = try storage.read()  // the main thread waits for the file while the deletion is on its way
        await othersAreDone(with: second)
        await othersAreDone(with: file)
        #expect(!exists(second))
        // Moved here, not the joined list: the move did happen.
        #expect(try JSONDecoder().decode([CameraEntry].self, from: Data(contentsOf: file)) == [yard])
    }

    @Test("A renamed list that can't be deleted is joined once per run, so a camera can still be removed")
    func renamedListStays() async throws {
        let folder = try Folder()
        try folder.save([porch], as: "cameras.json", date: 10)
        let second = try folder.save([yard], as: "cameras 2.json", date: 20)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: second.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: second.path) }
        let search = Search()
        search.names = [folder.file, second]
        func start() -> CameraStore {
            let storage = ICloudCameraStorage(file: folder.file)
            storage.observe(search)
            return launch(FileBackend(storage: storage))
        }
        var store = start()
        #expect(store.cameras == [porch, yard])
        await othersAreDone(with: second)
        #expect(exists(second))
        store.remove(yard.id)
        NotificationCenter.default.post(name: .NSMetadataQueryDidUpdate, object: search)
        #expect(store.cameras == [porch])

        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: second.path)
        store = start()
        #expect(store.cameras == [porch, yard])
        await othersAreDone(with: second)
        #expect(!exists(second))
    }

    @Test("iCloud's search: its answer, the ten seconds, and a list it names that isn't here")
    func iCloudSearch() throws {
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

        search.names = ["Copies/cameras.json", "cameras 2.json"].map { folder.appending(path: "Documents/\($0)") }
        #expect(try storage.read() == nil)
        search.names.append(folder.appending(path: "Documents/cameras.json"))
        #expect(throws: CocoaError.self) { try storage.read() }
        NotificationCenter.default.post(name: .NSMetadataQueryDidUpdate, object: search)
        #expect(changes == 2)
    }

    @Test("The dates of the lists are those on disk, also right after a change")
    func freshDates() throws {
        let folder = try Folder()
        try folder.save([porch], as: "cameras.json", date: 10)
        let second = try folder.save([yard], as: "cameras 2.json", date: 20)
        let storage = ICloudCameraStorage(file: folder.file)
        let search = Search()
        search.names = [second]
        storage.observe(search)
        func dates() throws -> [Date?] {
            let conflict = try #require(storage.conflict())
            return [conflict.fileDate] + conflict.versions.map(\.date)
        }
        let before = try dates()
        try folder.save([porch], as: "cameras.json", date: 11)
        try folder.save([yard], as: "cameras 2.json", date: 21)
        #expect(try dates() == before.map { $0?.addingTimeInterval(1) })
    }

    @Test("iCloud's search also finds the lists it renamed")
    func searchPredicate() {
        let names = ["cameras.json", "cameras 2.json", "cameras 10.json", "bookmarks_v1.json"]
        #expect(names.filter { ICloudCameraStorage.searchPredicate.evaluate(with: [NSMetadataItemFSNameKey: $0]) } == names.dropLast())
    }

    @Test("A version that isn't here is asked for once, and the list is read again when it has come")
    func requestVersion() async throws {
        let folder = try Folder()
        let version = try folder.save([porch], as: "version", date: 10)
        let storage = ICloudCameraStorage(file: folder.file)
        var changes = 0
        storage.observeRemoteChanges {
            changes += 1
            // Would wait forever if the request still held the version.
            NSFileCoordinator().coordinate(writingItemAt: version, options: [], error: nil) { _ in }
            storage.requestVersion(at: version)  // it still isn't here
        }
        storage.requestVersion(at: version)
        #expect(changes == 0)
        for _ in 0..<3 { await othersAreDone(with: version) }
        #expect(changes == 1)
    }

    // MARK: - Any order of events

    @Test("Any order of events loses no camera, brings none back and leaves passwords alone", arguments: [true, false])
    func anyOrder(iCloudReportsChanges: Bool) async throws {
        for seed in 0..<Self.sequences {
            try CameraListSafetyTests().runSequence(seed: seed, reports: iCloudReportsChanges)
            await Task.yield()  // others need the main actor, too
        }
    }

    private static let sequences: UInt64 = 60

    /// One device with the app, and "elsewhere": devices that always see the current list.
    /// Leaves out the case in `comesBackOnce`, and a late list that takes our
    /// file's place while the app isn't running or couldn't read its own list:
    /// only iCloud's conflict version has our cameras then (`CameraListConflictTests`).
    private func runSequence(seed: UInt64, reports: Bool) throws {
        var random = SeededRandom(state: seed)
        var names: [UUID: String] = [:]  // what the list has to hold
        var kept: [String: String] = [:]  // the passwords this device has to hold
        var count = 0
        func newCamera() -> CameraEntry {
            count += 1
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", count))!
            // Odd ones are renamed only here, even ones only elsewhere.
            return CameraEntry(id: id, displayName: "Camera \(count)", host: "192.0.2.1", port: count, username: "admin")
        }
        func byName(_ list: [CameraEntry]) -> [UUID: String] {
            Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.displayName) })
        }
        func elsewhere(_ change: (inout [CameraEntry]) -> Void) throws {
            var list = storage.data == nil ? [] : try storage.cameras
            change(&list)
            try storage.replace(with: list)
            if reports { storage.remoteChange() }
        }

        storage.iCloudHasAnswered = Bool.random(using: &random)
        var othersHaveAList = false  // one that hasn't arrived here
        switch Int.random(in: 0..<3, using: &random) {
        case 0: break
        case 1: othersHaveAList = true
        default:
            let first = [newCamera(), newCamera(), newCamera()]
            try storage.replace(with: first)
            for camera in first { names[camera.id] = camera.displayName }
        }
        var store = launch()
        var unseen = false  // a late list is there, but ours hasn't joined it

        for step in 0..<25 {
            let canSave = storage.readError == nil && !storage.refusesWrites
                && (storage.data != nil || storage.iCloudHasAnswered)
            switch Int.random(in: 0..<13, using: &random) {
            case 0, 1:
                let camera = newCamera()
                #expect(store.add(camera, password: "\(count)") == canSave, "seed \(seed), step \(step)")
                if canSave {
                    names[camera.id] = camera.displayName
                    kept[camera.id.uuidString] = "\(count)"
                }
            case 2:
                guard let camera = store.cameras.randomElement(using: &random) else { break }
                store.remove(camera.id)
                #expect(store.listSaveFailed == !canSave, "seed \(seed), step \(step)")
                if canSave {
                    names[camera.id] = nil
                    kept[camera.id.uuidString] = nil
                }
            case 3:
                guard let camera = store.cameras.filter({ $0.port % 2 == 1 }).randomElement(using: &random) else { break }
                store.rename(camera.id, to: "Here \(step)")
                #expect(store.listSaveFailed == !canSave, "seed \(seed), step \(step)")
                if canSave, names[camera.id] != nil { names[camera.id] = "Here \(step)" }
            case 4:
                guard let camera = store.cameras.filter({ $0.port % 2 == 1 }).randomElement(using: &random) else { break }
                store.recordUID("\(step)", for: camera.id)
                #expect(!store.listSaveFailed, "seed \(seed), step \(step)")
            case 5 where !othersHaveAList:
                let camera = newCamera()
                names[camera.id] = camera.displayName
                try elsewhere { $0.append(camera) }
            case 6 where !othersHaveAList && storage.data != nil:
                guard let camera = try storage.cameras.randomElement(using: &random) else { break }
                let rest = Set(try storage.cameras.map(\.id)).subtracting([camera.id])
                let looksLate = throwaway.defaults.bool(forKey: CameraStore.startedListKey)
                    && !store.cameras.isEmpty && rest.isDisjoint(with: store.cameras.map(\.id))
                if looksLate && !unseen { break }  // `comesBackOnce`
                names[camera.id] = nil
                try elsewhere { list in list.removeAll { $0.id == camera.id } }
            case 7 where !othersHaveAList && storage.data != nil:
                guard let camera = try storage.cameras.filter({ $0.port % 2 == 0 }).randomElement(using: &random) else { break }
                names[camera.id] = "There \(step)"
                try elsewhere { list in
                    for i in list.indices where list[i].id == camera.id { list[i].displayName = "There \(step)" }
                }
            case 8 where othersHaveAList && !store.camerasAreMissing:
                othersHaveAList = false
                unseen = true
                let late = [newCamera(), newCamera()]
                for camera in late { names[camera.id] = camera.displayName }
                try elsewhere { $0 = late }
            case 9 where !unseen:
                store = launch()
            case 10:
                storage.readError = Bool.random(using: &random) ? CocoaError(.ubiquitousFileUnavailable) : nil
            case 11:
                storage.refusesWrites = Bool.random(using: &random)
            default:
                storage.iCloudHasAnswered = true
                if store.listIsUnreadable { store.reloadFromStorageIfChanged() }
            }
            store.listSaveFailed = false
            #expect(passwords.stored == kept, "seed \(seed), step \(step)")
            let stored = storage.data == nil ? [] : try storage.cameras
            if byName(stored) == names {
                unseen = false
            } else {
                #expect(unseen, "seed \(seed), step \(step): \(stored.map(\.displayName)), not \(names.values.sorted())")
            }
        }

        storage.iCloudHasAnswered = true
        storage.readError = nil
        storage.refusesWrites = false
        if reports {
            storage.remoteChange()
        } else {
            let last = newCamera()
            names[last.id] = last.displayName
            #expect(store.add(last, password: "last"))
        }
        #expect(byName(store.cameras) == names, "seed \(seed)")
        #expect(try names.isEmpty || byName(storage.cameras) == names, "seed \(seed)")
    }
}

/// The same numbers for the same seed (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Passwords in memory, never in the real Keychain.
final class FakeKeychain: KeychainItems {
    var stored: [String: String] = [:]
    func read(account: String, synced: Bool) -> String? { synced ? nil : stored[account] }
    func write(_ password: String, account: String, synced: Bool) -> Bool {
        stored[account] = password
        return true
    }
    func delete(account: String, synced: Bool) { if !synced { stored[account] = nil } }
    func modified(account: String, synced: Bool) -> Date? { nil }
    func exists(account: String, synced: Bool) -> Bool? { !synced && stored[account] != nil }
}
