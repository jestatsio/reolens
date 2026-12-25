import Foundation
import Testing
@testable import AppShared

/// Devices that save the camera list at the same moment, or while offline.
/// iCloud makes one list the file and keeps the others beside it.
@MainActor
@Suite("Camera list: two devices saved at once", .serialized)
struct CameraListConflictTests {

    struct Version {
        var id = 0
        var data: Data
        var date: Date?
        var cameras: [CameraEntry] {
            get throws { try JSONDecoder().decode([CameraEntry].self, from: data) }
        }
    }

    /// One device's copy of what iCloud has.
    final class Device: CameraListPersistence.Backend {
        enum Event: Equatable { case saved, resolved(Int) }

        var file: Version?
        var versions: [Version] = []
        var isSettled = true
        var iCloudHasAnswered = true
        var legacy: Data?
        var events: [Event] = []
        var readError: (any Error)?
        var refusesWrites = false
        /// Versions that aren't on this device yet.
        var missing: Set<Int> = []
        /// The app quits after saving, before it can tell iCloud.
        var quitsBeforeResolving = false
        /// What happens between looking at the list and changing it.
        var beforeStep: () throws -> Void = {}
        var steps = 0
        var now: Date? = Date(timeIntervalSince1970: 1_000)
        var remoteChange: @MainActor () -> Void = {}
        // For `Cloud`.
        var base: Int?
        var isChanged = false
        var clockError: TimeInterval = 0
        /// Whether iCloud's status tells that a newer file is on its way.
        var statusIsRight = true
        @MainActor private static var saves = 0

        private var isInStep = false

        func read() throws -> Data? {
            if let readError { throw readError }
            return file?.data
        }
        func write(_ data: Data) throws {
            #expect(isInStep)
            if refusesWrites { throw CocoaError(.fileWriteOutOfSpace) }
            // Two saves of one list have the keys in a different order. Here, other blanks at the end stand in for that.
            Self.saves += 1
            file = Version(data: data + String(Self.saves, radix: 2).utf8.map { $0 == UInt8(ascii: "0") ? 0x20 : 0x09 }, date: now)
            isChanged = true
            isSettled = true
            events.append(.saved)
        }
        func legacyList() throws -> Data? { legacy }
        func inOneStep(_ body: () throws -> Void) throws {
            try beforeStep()
            steps += 1
            isInStep = true
            defer { isInStep = false }
            try body()
        }
        func conflict() -> CameraListPersistence.Conflict? {
            guard !versions.isEmpty else { return nil }
            return .init(fileDate: file?.date, isSettled: isSettled, versions: versions.map { version in
                .init(date: version.date) {
                    if self.missing.contains(version.id) { throw CocoaError(.ubiquitousFileUnavailable) }
                    return version.data
                } markResolved: {
                    #expect(self.isInStep)
                    if self.quitsBeforeResolving { return }
                    self.versions.removeAll { $0.id == version.id }
                    self.events.append(.resolved(version.id))
                }
            })
        }
        func observeRemoteChanges(_ handler: @escaping @MainActor () -> Void) { remoteChange = handler }

        var cameras: [CameraEntry] {
            get throws { try #require(file).cameras }
        }
        /// iCloud puts another device's list in place.
        func replace(with cameras: [CameraEntry], date: TimeInterval? = 10) throws {
            file = Version(data: try JSONEncoder().encode(cameras), date: date.map(Date.init(timeIntervalSince1970:)))
        }
        func keepBeside(_ cameras: [CameraEntry], id: Int = 1, date: TimeInterval? = 5) throws {
            versions.append(Version(id: id, data: try JSONEncoder().encode(cameras), date: date.map(Date.init(timeIntervalSince1970:))))
        }
    }

    private let device = Device()
    private let throwaway = ThrowawayDefaults("conflict")
    private let errors = AppErrorRecorder(storeURL: nil)
    private let porch = CameraEntry(displayName: "Porch", host: "192.0.2.1", username: "admin")
    private let yard = CameraEntry(displayName: "Yard", host: "192.0.2.2", username: "admin")
    private let garage = CameraEntry(displayName: "Garage", host: "192.0.2.3", username: "admin")
    private let hall = CameraEntry(displayName: "Hall", host: "192.0.2.4", username: "admin")

    private static func launch(_ device: Device, _ defaults: UserDefaults, errors: AppErrorRecorder) -> CameraStore {
        let store = CameraStore(
            listPersistence: CameraListPersistence(backend: device, errors: errors),
            preferences: AppPreferences(defaults: defaults),
            keychainStore: CameraKeychainStore(items: FakeKeychain()))
        store.purgePreviews = { _ in }  // the real one creates a folder in the user's caches
        return store
    }

    private func launch() -> CameraStore { Self.launch(device, throwaway.defaults, errors: errors) }

    /// Without a store, as Shortcuts reads it.
    private var list: CameraListPersistence { CameraListPersistence(backend: device, errors: errors) }

    private func renamed(_ camera: CameraEntry, _ name: String) -> CameraEntry {
        var camera = camera
        camera.displayName = name
        return camera
    }

    // MARK: - Joining

    enum Moment: CaseIterable { case launch, report, change }

    @Test("iCloud picks a new device's list: the cameras in the other one stay", arguments: Moment.allCases)
    func joined(at moment: Moment) throws {
        try device.replace(with: [porch, yard])
        var store = launch()
        try device.replace(with: [garage])
        try device.keepBeside([porch, yard])
        var changed = porch
        switch moment {
        case .launch: store = launch()
        case .report: device.remoteChange()
        case .change:
            changed.gridPreset = .twoByTwo
            store.setGridPreset(.twoByTwo, for: porch.id)
        }
        #expect(store.cameras == [garage, changed, yard])
        #expect(try device.cameras == store.cameras)
        #expect(device.events == [.saved, .resolved(1)])

        device.remoteChange()
        store = launch()
        #expect(store.cameras == [garage, changed, yard])
        #expect(device.events.count == 2)
    }

    @Test("A camera added on a new device stays when iCloud picks the other list, open or closed", arguments: [true, false])
    func newDevice(isOpen: Bool) throws {
        var store = launch()
        #expect(store.add(garage, password: "secret"))
        try device.replace(with: [porch, yard])
        try device.keepBeside([garage])
        if isOpen { device.remoteChange() } else { store = launch() }
        #expect(store.cameras == [porch, yard, garage])
        #expect(try device.cameras == store.cameras)
        #expect(device.versions.isEmpty)
    }

    /// The dates of the file and of the version, and whether the version's camera wins.
    @Test("Of two states of a camera the one saved last wins, as a whole", arguments: [
        (10, 20, true), (20, 10, false), (10, 10, false), (10, nil, false), (nil, 10, false), (nil, nil, false),
        (10, 4_000_000_000, true),  // a clock that is far ahead
    ] as [(TimeInterval?, TimeInterval?, Bool)])
    func newestWins(fileDate: TimeInterval?, versionDate: TimeInterval?, versionWins: Bool) throws {
        var ours = renamed(porch, "File")
        ours.tlsFingerprint = "file"
        var theirs = renamed(porch, "Version")
        theirs.gridPreset = .twoByTwo
        try device.replace(with: [ours], date: fileDate)
        try device.keepBeside([theirs, yard], date: versionDate)
        theirs.tlsFingerprint = "file"  // see `fingerprint()`
        #expect(launch().cameras == [versionWins ? theirs : ours, yard])
    }

    /// Without one, the next HTTPS connection would trust any certificate.
    @Test("If the state that wins has no certificate fingerprint, the newest one for the same address stays")
    func fingerprint() throws {
        func state(_ fingerprint: String?, host: String = "192.0.2.1", port: Int = 80) -> CameraEntry {
            var camera = porch
            (camera.tlsFingerprint, camera.host, camera.port) = (fingerprint, host, port)
            return camera
        }
        func keepOthers() throws {
            try device.keepBeside([state("old")], id: 1, date: 10)
            try device.keepBeside([state("new")], id: 2, date: 20)
            try device.keepBeside([state("other host", host: "192.0.2.9")], id: 3, date: 30)
            try device.keepBeside([state("other port", port: 443)], id: 4, date: 31)
        }
        try device.replace(with: [state(nil)], date: 40)
        try keepOthers()
        #expect(launch().cameras == [state("new")])
        #expect(try device.cameras == [state("new")])

        try device.replace(with: [state("own")], date: 40)
        try keepOthers()
        #expect(launch().cameras == [state("own")])
    }

    /// The file can be the outdated one: a device that was offline for weeks saves something, and iCloud picks its list.
    @Test("A version is joined whatever its age", arguments: [
        (100, 69), (100, 131), (400, 1), (nil, 1), (100, nil),
    ] as [(Double?, Double?)])
    func age(fileDay: Double?, versionDay: Double?) throws {
        try device.replace(with: [porch], date: fileDay.map { $0 * 86_400 })
        try device.keepBeside([porch, yard, garage], date: versionDay.map { $0 * 86_400 })
        let store = launch()
        #expect(store.cameras == [porch, yard, garage])
        #expect(try device.cameras == store.cameras)
        #expect(device.events == [.saved, .resolved(1)])

        store.remove(yard.id)
        device.remoteChange()
        #expect(store.cameras == [porch, garage])
    }

    @Test("A certificate fingerprint is kept, however old the list that has it")
    func oldFingerprint() throws {
        var trusted = porch
        trusted.tlsFingerprint = "old"
        try device.replace(with: [porch], date: 100 * 86_400)
        try device.keepBeside([trusted], date: 1)
        #expect(launch().cameras == [trusted])
    }

    @Test("Cameras entered again on a new device aren't there twice when the real list arrives", arguments: [true, false], [true, false])
    func enteredAgain(isOpen: Bool, hasAnother: Bool) throws {
        func again(_ camera: CameraEntry) -> CameraEntry {
            CameraEntry(displayName: "Again", host: camera.host, port: camera.port, username: camera.username)
        }
        var store = launch()
        let own = [again(porch), again(yard)] + (hasAnother ? [hall] : [])
        for camera in own { #expect(store.add(camera, password: "secret")) }
        try device.replace(with: [porch, yard, garage])
        try device.keepBeside(own)
        if isOpen { device.remoteChange() } else { store = launch() }
        #expect(store.cameras == [porch, yard, garage] + (hasAnother ? [hall] : []))
        #expect(try device.cameras == store.cameras)
        #expect(device.versions.isEmpty)
    }

    @Test("The real list arrives before iCloud has kept the other one: only new cameras are added to it")
    func enteredAgainWithoutVersion() throws {
        let store = launch()
        #expect(store.add(CameraEntry(displayName: "Again", host: porch.host, username: "admin"), password: "secret"))
        #expect(store.add(hall, password: "secret"))
        try device.replace(with: [porch, yard])
        device.remoteChange()
        #expect(store.cameras == [porch, yard, hall])
        #expect(try device.cameras == store.cameras)
    }

    @Test("The fingerprint of a camera that is left out goes to the one that stays", arguments: [true, false])
    func fingerprintOfLeftOut(hasVersion: Bool) throws {
        var again = CameraEntry(displayName: "Again", host: porch.host, username: "admin")
        let store = launch()
        #expect(store.add(again, password: "secret"))
        store.recordTLSFingerprint("porch", for: again.id)
        again.tlsFingerprint = "porch"
        try device.replace(with: [porch, yard])
        if hasVersion { try device.keepBeside([again]) }
        device.remoteChange()
        var trusted = porch
        trusted.tlsFingerprint = "porch"
        #expect(store.cameras == [trusted, yard])
        #expect(try device.cameras == store.cameras)
    }

    @Test("The fingerprint of a left out camera is also kept when the app starts with the version there")
    func fingerprintOfLeftOutAtLaunch() throws {
        var again = CameraEntry(displayName: "Again", host: porch.host, username: "admin")
        again.tlsFingerprint = "porch"
        try device.replace(with: [porch, yard])
        try device.keepBeside([again])
        var trusted = porch
        trusted.tlsFingerprint = "porch"
        #expect(launch().cameras == [trusted, yard])
        #expect(try device.cameras == [trusted, yard])
    }

    @Test("A change made here doesn't drop a fingerprint that another device just saved, but trusting a new one does")
    func fingerprintAndChange() throws {
        try device.replace(with: [porch])
        let store = launch()
        var trusted = porch
        trusted.tlsFingerprint = "porch"
        try device.replace(with: [trusted])
        store.rename(porch.id, to: "Front")
        #expect(store.cameras == [renamed(trusted, "Front")])

        try device.replace(with: [renamed(trusted, "Elsewhere")])
        store.trust("new", for: porch.id)
        trusted.tlsFingerprint = "new"
        #expect(store.cameras == [renamed(trusted, "Front")])
        #expect(try device.cameras == store.cameras)
    }

    @Test("A camera that was added a second time isn't added again, whichever list has it")
    func sameLogin() throws {
        func camera(_ name: String, _ host: String, port: Int = 80, user: String = "admin", _ transport: ControlTransport? = nil) -> CameraEntry {
            CameraEntry(displayName: name, host: host, port: port, username: user, controlTransport: transport)
        }
        let again = [camera("Porch again", "192.0.2.1"), camera("Yard again", "Yard.local ", user: "Admin")]
        let forgotten = camera("Forgotten", "192.0.2.7")
        let others = [
            camera("Other port", "192.0.2.1", port: 8_000), camera("Other user", "192.0.2.1", user: "guest"),
            camera("Behind the same router", "192.0.2.1", port: 443, .https),
        ]
        try device.replace(with: again, date: 10)
        try device.keepBeside([porch, camera("Yard", " yard.LOCAL"), forgotten] + others, id: 1, date: 30)
        try device.keepBeside([camera("Forgotten, older", "192.0.2.7")], id: 2, date: 20)
        #expect(launch().cameras == again + [forgotten] + others)
        #expect(device.versions.isEmpty)
    }

    @Test("The missing cameras come after the file's, in the same order on every device", arguments: [true, false])
    func order(isReversed: Bool) throws {
        try device.replace(with: [garage], date: 30)
        try device.keepBeside([porch, yard], id: 1, date: 10)
        try device.keepBeside([hall, renamed(yard, "Newer")], id: 2, date: 20)
        if isReversed { device.versions.reverse() }
        #expect(launch().cameras == [garage, hall, renamed(yard, "Newer"), porch])
    }

    @Test("Versions without a date, or with the same one, lead to one list on every device", arguments: [nil, 10])
    func sameDates(date: TimeInterval?) throws {
        var results: Set<[CameraEntry]> = []
        try device.keepBeside([porch, yard], id: 1, date: date)
        try device.keepBeside([hall, renamed(yard, "Shed")], id: 2, date: date)
        let versions = device.versions
        for versions in [versions, versions.reversed()] {
            try device.replace(with: [garage])
            device.versions = versions
            results.insert(launch().cameras)
        }
        #expect(results.count == 1)
        #expect(results.first?.count == 4)
    }

    @Test("A version that has nothing new is only marked")
    func nothingNew() throws {
        try device.replace(with: [porch, yard])
        try device.keepBeside([yard])
        #expect(launch().cameras == [porch, yard])
        #expect(device.events == [.resolved(1)])
    }

    @Test("Two devices removed their last camera at once: the empty version is marked")
    func bothEmpty() throws {
        try device.replace(with: [])
        try device.keepBeside([])
        #expect(launch().cameras.isEmpty)
        #expect(device.events == [.resolved(1)])
    }

    @Test("Without versions nothing is held, saved or marked")
    func noConflict() throws {
        try device.replace(with: [porch])
        launch().reloadFromStorageIfChanged()
        #expect(device.steps == 0)
        #expect(device.events.isEmpty)
    }

    // MARK: - What can't be read or saved

    @Test("A version that can't be read stays for later, the others are joined",
          arguments: CameraListSafetyTests.Damage.allCases)
    func unreadableVersion(damage: CameraListSafetyTests.Damage) throws {
        try device.replace(with: [garage])
        try device.keepBeside([porch], id: 1)
        try device.keepBeside([yard], id: 2)
        let good = device.versions[0]
        switch damage {
        case .broken: device.versions[0].data = Data("[{".utf8)
        case .newerVersion:
            let text = String(decoding: good.data, as: UTF8.self).replacingOccurrences(of: #""h264""#, with: #""h999""#)
            #expect(Data(text.utf8) != good.data)
            device.versions[0].data = Data(text.utf8)
        case .noPermission, .notDownloaded: device.missing = [1]
        }
        let store = launch()
        #expect(store.cameras == [garage, yard])
        #expect(!store.listIsUnreadable)
        for _ in 0..<3 { device.remoteChange() }
        #expect(device.events == [.saved, .resolved(2)])
        #expect(device.versions.map(\.id) == [1])

        device.versions[0] = good
        device.missing = []
        device.remoteChange()
        #expect(store.cameras == [garage, yard, porch])
        #expect(device.versions.isEmpty)
    }

    @Test("While the list itself can't be read, no version is touched", arguments: CameraListSafetyTests.Damage.allCases)
    func unreadableFile(damage: CameraListSafetyTests.Damage) throws {
        try device.replace(with: [garage])
        try device.keepBeside([porch])
        let good = try #require(device.file)
        switch damage {
        case .broken: device.file?.data = Data("[{".utf8)
        case .newerVersion:
            device.file?.data = Data(String(decoding: good.data, as: UTF8.self).replacingOccurrences(of: #""h264""#, with: #""h999""#).utf8)
        case .noPermission: device.readError = CocoaError(.fileReadNoPermission)
        case .notDownloaded: device.readError = CocoaError(.ubiquitousFileUnavailable)
        }
        let store = launch()
        #expect(store.camerasAreMissing)
        #expect(!store.add(yard, password: "secret"))
        device.remoteChange()
        #expect(device.events.isEmpty)
        #expect(device.versions.count == 1)

        device.file = good
        device.readError = nil
        device.remoteChange()
        #expect(store.cameras == [garage, porch])
    }

    @Test("A joined list that can't be saved is shown, and nothing is marked until it can", arguments: Moment.allCases)
    func refusedSave(at moment: Moment) async throws {
        try device.replace(with: [porch, yard])
        var store = launch()
        try device.replace(with: [garage])
        try device.keepBeside([porch, yard])
        device.refusesWrites = true
        switch moment {
        case .launch: store = launch()
        case .report: device.remoteChange()
        case .change:
            store.rename(porch.id, to: "Front")
            #expect(store.listSaveFailed)
            #expect(store.cameras == [porch, yard])
            device.remoteChange()
        }
        #expect(store.cameras == [garage, porch, yard])
        #expect(!store.listIsUnreadable)
        #expect(device.events.isEmpty)
        #expect(device.versions.count == 1)
        for _ in 0..<10_000 where await errors.snapshot().isEmpty { await Task.yield() }
        #expect(await errors.snapshot().first?.context == "cameraList.save")

        device.refusesWrites = false
        #expect(store.add(hall, password: "secret"))
        #expect(store.cameras == [garage, porch, yard, hall])
        #expect(try device.cameras == store.cameras)
        #expect(device.events == [.saved, .resolved(1)])
    }

    @Test("The app quits between saving and marking: the next launch only marks")
    func quitBeforeMarking() throws {
        try device.replace(with: [garage])
        try device.keepBeside([porch])
        device.quitsBeforeResolving = true
        _ = launch()
        #expect(try device.cameras == [garage, porch])
        #expect(device.versions.count == 1)
        device.quitsBeforeResolving = false
        #expect(launch().cameras == [garage, porch])
        #expect(device.events == [.saved, .resolved(1)])
    }

    // MARK: - A newer file is on its way

    /// iCloud can list this device's own list as the one that lost before it
    /// puts the other one in place. File and version are then the same.
    @Test("Our own list lost, but the other one isn't here yet: ours isn't given up", arguments: [true, false], [true, false])
    func ownListLost(iCloudSaysSo: Bool, hasNewerVersion: Bool) throws {
        try device.replace(with: [garage])
        device.versions = [Version(id: 1, data: try #require(device.file).data, date: device.file?.date)]
        if hasNewerVersion { try device.keepBeside([garage], id: 2, date: 20) }
        device.isSettled = !iCloudSaysSo
        let store = launch()
        device.remoteChange()
        #expect(store.cameras == [garage])
        #expect(device.steps == 0)  // it would wait for the other list

        try device.replace(with: [porch, yard])
        device.isSettled = true
        device.remoteChange()
        #expect(store.cameras == [porch, yard, garage])
        #expect(try device.cameras == store.cameras)
        #expect(device.versions.isEmpty)
    }

    @Test("While a newer file is on its way, only a change made here is saved")
    func changeBeforeNewerFile() throws {
        try device.replace(with: [porch])
        try device.keepBeside([porch, yard])
        device.isSettled = false
        let store = launch()
        #expect(store.cameras == [porch, yard])
        #expect(device.events.isEmpty)
        // The file already looks like the result, but it's about to be replaced.
        store.remove(yard.id)
        #expect(store.cameras == [porch])
        #expect(device.events == [.saved, .resolved(1)])
    }

    @Test("The newer file becomes known only when the list is about to be saved")
    func unsettledInStep() throws {
        try device.replace(with: [garage])
        try device.keepBeside([porch])
        device.beforeStep = { [device] in device.isSettled = false }
        #expect(launch().cameras == [garage, porch])
        #expect(device.events.isEmpty)
    }

    // MARK: - Changes made here

    @Test("A change made here and a conflict: both count")
    func ownChange() throws {
        try device.replace(with: [porch, yard, garage])
        let store = launch()
        func conflict() throws {
            device.events = []
            try device.keepBeside([hall, porch, yard, garage], date: 20)
        }
        try conflict()
        store.rename(porch.id, to: "Front")
        #expect(store.cameras == [renamed(porch, "Front"), yard, garage, hall])
        #expect(device.events == [.saved, .resolved(1)])

        try device.replace(with: [renamed(porch, "Front"), yard, garage])
        try conflict()
        store.remove(yard.id)
        #expect(store.cameras.map(\.displayName) == ["Porch", "Garage", "Hall"])
        #expect(try device.cameras == store.cameras)
        #expect(device.versions.isEmpty)
    }

    @Test("A list that arrives between reading and saving isn't lost", arguments: [true, false])
    func arrivesInBetween(isFirstCamera: Bool) throws {
        if !isFirstCamera { try device.replace(with: [porch]) }
        let store = launch()
        device.beforeStep = { [device, porch, yard] in try device.replace(with: [porch, yard]) }
        #expect(store.add(garage, password: "secret"))
        #expect(store.cameras == [porch, yard, garage])
        #expect(try device.cameras == store.cameras)
    }

    @Test("A list that arrives while versions are being joined isn't lost")
    func arrivesWhileJoining() throws {
        try device.replace(with: [garage])
        try device.keepBeside([porch])
        device.beforeStep = { [device, garage, hall] in try device.replace(with: [garage, hall]) }
        #expect(launch().cameras == [garage, hall, porch])
        #expect(try device.cameras == [garage, hall, porch])
    }

    @Test("iCloud's list arrives just before the old local one would be copied: it stays")
    func arrivesBeforeLegacyList() throws {
        device.legacy = try JSONEncoder().encode([yard])
        device.beforeStep = { [device, porch] in try device.replace(with: [porch]) }
        #expect(launch().cameras == [porch])
        #expect(try device.cameras == [porch])
        #expect(device.events.isEmpty)
    }

    @Test("The old local list can't be copied: that isn't reported as done")
    func refusedLegacyCopy() throws {
        device.legacy = try JSONEncoder().encode([yard])
        device.refusesWrites = true
        #expect(launch().camerasAreMissing)
        #expect(device.file == nil)
        device.refusesWrites = false
        #expect(launch().cameras == [yard])
        #expect(try device.cameras == [yard])
    }

    @Test("The old local list can't be copied: that is recorded once, not on every try")
    func refusedLegacyCopyRecordedOnce() async throws {
        device.legacy = try JSONEncoder().encode([yard])
        device.refusesWrites = true
        let store = launch()
        for _ in 0..<5 { store.reloadFromStorageIfChanged() }
        await errors.record(.persistence(.write(path: "last")))
        for _ in 0..<500 where await errors.snapshot().count <= 2 { await Task.yield() }
        #expect(await errors.snapshot().count == 2)
    }

    // MARK: - The file is missing

    @Test("Only a list beside the missing file is left: it is shown, and saved with the next change", arguments: [true, false])
    func missingFile(hasLegacyList: Bool) throws {
        if hasLegacyList { device.legacy = try JSONEncoder().encode([hall]) }
        try device.keepBeside([porch, yard])
        let store = launch()
        #expect(store.cameras == [porch, yard])
        #expect(!store.listIsUnreadable)
        #expect(try list.load() == [porch, yard])  // as Shortcuts does
        device.remoteChange()
        #expect(device.events.isEmpty)

        store.remove(yard.id)
        device.remoteChange()
        #expect(store.cameras == [porch])
        #expect(try device.cameras == [porch])
        #expect(device.versions.isEmpty)
    }

    @Test("While iCloud may still have the file, a list beside it is shown but nothing can be saved")
    func missingFileMayCome() throws {
        try device.keepBeside([porch])
        device.iCloudHasAnswered = false
        let store = launch()
        #expect(store.cameras == [porch])
        #expect(!store.add(yard, password: "secret"))
        #expect(device.events.isEmpty)

        try device.replace(with: [garage])
        device.iCloudHasAnswered = true
        device.remoteChange()
        #expect(store.cameras == [garage, porch])
    }

    @Test("The file goes missing while the app runs: the cameras on screen stay, also with another list beside it")
    func fileGoesMissing() throws {
        try device.replace(with: [porch, yard])
        let store = launch()
        device.file = nil
        device.remoteChange()
        #expect(store.cameras == [porch, yard])
        try device.keepBeside([garage, yard], date: 20)
        device.remoteChange()
        #expect(store.cameras == [porch, yard, garage])
        #expect(device.events.isEmpty)

        store.remove(yard.id)
        device.remoteChange()
        #expect(store.cameras == [porch, garage])
        #expect(try device.cameras == [porch, garage])
    }

    @Test("The file is missing for a moment: Shortcuts doesn't save the old local list in its place")
    func shortcutWhileMissing() throws {
        device.legacy = try JSONEncoder().encode([hall])
        try device.replace(with: [porch, yard])
        let store = launch()
        device.file = nil
        #expect(try list.load() == [hall])
        #expect(device.file == nil)
        #expect(device.events.isEmpty)

        device.remoteChange()
        #expect(store.cameras == [porch, yard])
        store.rename(porch.id, to: "Front")
        #expect(try device.cameras == [renamed(porch, "Front"), yard])
    }

    @Test("The file is missing and the list beside it can't be read: the old local one is shown, but not saved")
    func nothingReadable() throws {
        try device.keepBeside([porch])
        device.missing = [1]
        #expect(launch().cameras.isEmpty)
        #expect(try list.load() == nil)
        device.legacy = try JSONEncoder().encode([hall])
        #expect(launch().cameras == [hall])
        #expect(device.events.isEmpty)
        device.missing = []
        #expect(launch().cameras == [porch])
    }

    // MARK: - Any order of events

    /// iCloud for a few pretend devices, as Apple describes it: whoever saves
    /// on top of a list that isn't the newest has a conflict, and iCloud picks.
    @MainActor
    private struct Cloud {
        var file: Version?
        var versions: [Version] = []
        var lastID = 0

        private mutating func keep(_ version: Version) -> Version {
            lastID += 1
            var version = version
            version.id = lastID
            return version
        }

        private func resolved(by device: Device) -> [Int] {
            device.events.compactMap { if case .resolved(let id) = $0 { id } else { nil } }
        }

        /// Marks can arrive long before or after the list that was saved with them.
        mutating func uploadMarks(_ device: Device) {
            let resolved = resolved(by: device)
            versions.removeAll { resolved.contains($0.id) }
        }

        mutating func upload(_ device: Device, wins: Bool) {
            guard device.isChanged, let changed = device.file else { return }
            device.isChanged = false
            if let file, file.id != device.base {
                if !wins {
                    // The device hears that it lost before it has the other list.
                    let lost = keep(changed)
                    versions.append(lost)
                    device.versions.append(lost)
                    device.isSettled = !device.statusIsRight
                    // One that it had just created is renamed, which leaves a gap.
                    if device.base == nil { device.file = nil }
                    return
                }
                versions.append(keep(file))
            }
            file = keep(changed)
            device.base = file?.id
        }

        func download(_ device: Device, dateError: Double?) {
            guard !device.isChanged, let file else { return }
            device.file = file
            device.file?.date = dateError.flatMap { file.date?.addingTimeInterval($0) }
            device.base = file.id
            device.isSettled = true
        }

        func downloadVersions(_ device: Device, all: Bool = false, using random: inout SeededRandom) {
            let resolved = resolved(by: device)
            var here = versions.filter { !resolved.contains($0.id) }.shuffled(using: &random)
            if !all { here.removeLast(.random(in: 0...here.count, using: &random)) }
            device.versions = here
            device.isSettled = !device.statusIsRight || device.isChanged || device.base == file?.id
        }
    }

    /// Up to 0.10, Reolens doesn't look at versions, and saves its whole list without reading first.
    @MainActor
    private final class OldReolens {
        private let device: Device
        private(set) var cameras: [CameraEntry] = []
        init(_ device: Device) { self.device = device }

        func reload() throws {
            if let file = device.file { cameras = try file.cameras }
        }
        func save(_ change: (inout [CameraEntry]) -> Void) throws {
            change(&cameras)
            try device.inOneStep { try device.write(JSONEncoder().encode(cameras)) }
        }
    }

    /// What this promises after any order of events, once all devices are online:
    /// - Whatever was added on a device and removed on none is in the list of all devices, and no
    ///   version is left. A camera that two devices added under two IDs is there once at least.
    /// - All devices have the same list, and nobody saves again after a few rounds.
    /// - What is removed after that stays removed.
    @Test("Any order of events on two or three devices: no camera is lost, all agree, and it ends", arguments: [2, 3])
    func anyOrder(devices: Int) async throws {
        for seed in 0..<Self.sequences {
            try Self.runSequence(seed: seed, devices: devices)
            await Task.yield()  // others need the main actor, too
        }
    }

    private static let sequences = UInt64(ProcessInfo.processInfo.environment["CONFLICT_SEQUENCES"] ?? "") ?? 60

    private static func runSequence(seed: UInt64, devices count: Int) throws {
        var random = SeededRandom(state: seed)
        var cloud = Cloud()
        let devices = (0..<count).map { _ in Device() }
        let throwaways = devices.map { _ in ThrowawayDefaults("devices") }
        let errors = AppErrorRecorder(storeURL: nil)
        func launch(_ i: Int) -> CameraStore { Self.launch(devices[i], throwaways[i].defaults, errors: errors) }
        var stores = devices.indices.map(launch)
        // The first device can have an old version of the app. Its store is then unused.
        let old = Int.random(in: 0..<3, using: &random) == 0 ? OldReolens(devices[0]) : nil
        func isOld(_ i: Int) -> Bool { i == 0 && old != nil }

        var expected: Set<String> = []  // the addresses that were added somewhere and removed nowhere
        var time = 0.0
        // How long a step takes. With three days, a list can get months old.
        let step: Double = [1, 3_600, 3 * 86_400].randomElement(using: &random)!
        // One device's clock can be wrong by up to 20 seconds.
        for device in devices where Bool.random(using: &random) { device.clockError = .random(in: -20...20, using: &random) }
        for device in devices { device.statusIsRight = .random(using: &random) }
        func dateError() -> Double? { [0, 0, 0, 5, nil].randomElement(using: &random)! }

        func shown(_ i: Int) -> [CameraEntry] { isOld(i) ? old!.cameras : stores[i].cameras }
        func reload(_ i: Int) throws { if isOld(i) { try old!.reload() } else { devices[i].remoteChange() } }
        func add(_ i: Int) throws {
            // Now and then a camera that another device may already have.
            var host = "\(cloud.lastID)-\(time).example"
            if Int.random(in: 0..<6, using: &random) == 0, let known = expected.sorted().randomElement(using: &random) { host = known }
            guard !shown(i).contains(where: { $0.host == host }) else { return }
            let camera = CameraEntry(displayName: "Device \(i)", host: host, username: "admin")
            if isOld(i) {
                try old!.save { $0.append(camera) }
            } else if !stores[i].add(camera, password: "secret") {
                return
            }
            expected.insert(host)
        }
        func remove(_ i: Int, _ camera: CameraEntry) throws {
            if isOld(i) {
                try old!.save { $0.removeAll { $0.id == camera.id } }
            } else {
                stores[i].listSaveFailed = false
                stores[i].remove(camera.id)
                if stores[i].listSaveFailed { return }
            }
            expected.remove(camera.host)
        }
        /// All devices are online and can save. Returns how many rounds it takes until nobody does anything.
        func settle() throws -> Int {
            for round in 1...30 {
                let before = devices.map(\.events.count)
                for i in devices.indices {
                    time += 1
                    devices[i].now = Date(timeIntervalSince1970: 1_000 + time + devices[i].clockError)
                    if Bool.random(using: &random) { cloud.uploadMarks(devices[i]) }
                    cloud.upload(devices[i], wins: .random(using: &random))
                    cloud.uploadMarks(devices[i])
                    cloud.download(devices[i], dateError: dateError())
                    // The file can be here before the versions are.
                    if Bool.random(using: &random) { try reload(i) }
                    cloud.downloadVersions(devices[i], all: true, using: &random)
                    try reload(i)
                }
                if devices.map(\.events.count) == before, devices.allSatisfy({ !$0.isChanged && $0.base == cloud.file?.id }) {
                    return round
                }
            }
            return .max
        }
        // Half of the time all devices already have a list and have changed it.
        if Bool.random(using: &random) {
            for i in devices.indices {
                try add(i)
                _ = try settle()
            }
        }
        for _ in 0..<40 {
            time += step
            let i = Int.random(in: 0..<count, using: &random)
            let device = devices[i]
            device.now = Date(timeIntervalSince1970: 1_000 + time + device.clockError)
            switch Int.random(in: 0..<17, using: &random) {
            case 0, 1: try add(i)
            case 2:
                if let camera = shown(i).randomElement(using: &random) { try remove(i, camera) }
            case 3:
                guard let camera = shown(i).randomElement(using: &random) else { break }
                if isOld(i) {
                    try old!.save { $0[$0.firstIndex(of: camera)!].displayName = "Old, \(time)" }
                } else {
                    stores[i].rename(camera.id, to: "Device \(i), \(time)")
                }
            case 4, 5: cloud.upload(device, wins: .random(using: &random))
            case 6: cloud.uploadMarks(device)
            case 7, 8:
                cloud.download(device, dateError: dateError())
                if isOld(i) { try reload(i) }  // otherwise it would remove what it hasn't seen
            case 9, 10: cloud.downloadVersions(device, using: &random)
            case 11, 12: try reload(i)
            case _ where isOld(i): break
            case 13: stores[i] = launch(i)
            case 14:
                device.quitsBeforeResolving = true
                if Bool.random(using: &random) { try add(i) } else { device.remoteChange() }
                device.quitsBeforeResolving = false
                stores[i] = launch(i)
            case 15:
                guard let camera = stores[i].cameras.randomElement(using: &random) else { break }
                stores[i].recordUID("\(time)", for: camera.id)
            default:
                device.refusesWrites = Bool.random(using: &random)
                device.readError = .random(using: &random) ? CocoaError(.ubiquitousFileUnavailable) : nil
                device.missing = .random(using: &random) ? Set(device.versions.prefix(1).map(\.id)) : []
            }
        }

        func check(_ what: String) throws {
            #expect(try settle() <= 12, "seed \(seed), \(what)")
            let cameras = try cloud.file?.cameras ?? []
            for i in devices.indices {
                #expect(try (devices[i].file?.cameras ?? []) == cameras, "seed \(seed), \(what)")
                // A UID that the app couldn't note stays on screen until the next change.
                var shown = shown(i)
                for i in shown.indices where i < cameras.count { shown[i].uid = cameras[i].uid }
                #expect(shown == cameras, "seed \(seed), \(what)")
            }
            #expect(cloud.versions.isEmpty, "seed \(seed), \(what)")
            #expect(expected.subtracting(cameras.map(\.host)).isEmpty, "seed \(seed), \(what)")
        }
        for device in devices {
            device.refusesWrites = false
            device.readError = nil
            device.missing = []
        }
        try check("after the changes")

        // Only a device that started its own list and hasn't seen a change since
        // can bring its cameras back, once.
        var removals = 0
        let total = stores[count - 1].cameras.count
        while let camera = stores[count - 1].cameras.first, removals <= total + count {
            try remove(count - 1, camera)
            removals += 1
            try check("after removing")
        }
        #expect(stores[count - 1].cameras.isEmpty, "seed \(seed)")
    }
}
