import Testing
import Foundation
import Synchronization
import ReolinkAPI
@testable import AppShared

/// Settings that are gone when the test ends.
final class ThrowawayDefaults {
    let defaults: UserDefaults = MemoryDefaults()

    init(_ prefix: String) {}

    /// A suite name for a test that needs the real `UserDefaults`. A path in the
    /// temporary folder, because a plain name leaves a file in
    /// `~/Library/Preferences`, even after the suite is removed.
    static func path(_ prefix: String) -> String {
        FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)").path
    }

    static func remove(_ path: String) {
        UserDefaults.standard.removePersistentDomain(forName: path)
        try? FileManager.default.removeItem(atPath: path + ".plist")
    }
}

@MainActor
@Suite("Camera store: sections, open camera and rename")
struct CameraStoreNavigationTests {
    /// Never touches the real camera list or the real preferences.
    final class MemoryBackend: CameraListPersistence.Backend {
        var data: Data?
        func read() -> Data? { data }
        func write(_ data: Data) { self.data = data }
        func conflict() -> CameraListPersistence.Conflict? { nil }
        func inOneStep(_ body: () throws -> Void) throws { try body() }
    }

    let backend = MemoryBackend()
    let throwaway: ThrowawayDefaults
    let preferences: AppPreferences
    let porch = CameraEntry(displayName: "Porch", host: "10.0.0.1", username: "admin")
    let yard = CameraEntry(displayName: "Yard", host: "10.0.0.2", username: "admin")

    init() {
        throwaway = ThrowawayDefaults("nav")
        preferences = AppPreferences(defaults: throwaway.defaults)
    }

    func makeStore(keychainStore: CameraKeychainStore? = nil) -> CameraStore {
        let persistence = CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil))
        try! persistence.update { _ in [porch, yard] }
        return CameraStore(listPersistence: persistence, preferences: preferences, keychainStore: keychainStore)
    }

    /// Built directly: `session(for:)` would read the Keychain.
    func openSession(_ entry: CameraEntry, in store: CameraStore) -> CameraSession {
        let session = CameraSession(entry: entry, credentials: CameraCredentials(
            host: entry.host, port: entry.port, username: entry.username, password: "x", useHTTPS: false))
        store.sessions[entry.id] = session
        return session
    }

    @Test("choosing a camera opens Live, choosing a section keeps the camera")
    func sidebar() {
        let store = makeStore()
        store.sidebarItem = .camera(.channel(deviceID: yard.id, channel: 2))
        #expect(store.section == .live)
        #expect(store.selection == .channel(deviceID: yard.id, channel: 2))

        store.sidebarItem = .section(.activity)
        #expect(store.sidebarItem == .section(.activity))
        #expect(store.selection == .channel(deviceID: yard.id, channel: 2))

        store.section = .live
        #expect(store.sidebarItem == .camera(.channel(deviceID: yard.id, channel: 2)))
        // The Live row is all cameras.
        store.sidebarItem = .section(.live)
        #expect(store.selection == nil)
        #expect(store.sidebarItem == .section(.live))
        #expect(preferences.lastViewedCameraID == yard.id)
        store.selection = .device(yard.id)

        store.section = .recordings
        store.sidebarItem = nil
        #expect(store.selection != nil)
        store.section = .live
        store.sidebarItem = nil
        #expect(store.selection == nil)
    }

    @Test("the iPhone path follows the open camera")
    func livePath() {
        let store = makeStore()
        store.selection = nil
        #expect(store.livePath.isEmpty)
        store.livePath = [.camera(.device(porch.id)), .camera(.channel(deviceID: porch.id, channel: 1))]
        #expect(store.selection == .channel(deviceID: porch.id, channel: 1))
        store.livePath = []
        #expect(store.selection == nil)
    }

    @Test("an alert tap leaves any section and opens its camera")
    func alertTap() {
        let store = makeStore()
        store.section = .settings
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        AppIntentFocus.request(.recording(deviceID: porch.id, channelID: 0, at: at))
        store.applyPendingIntentFocus()
        #expect(store.section == .live)
        #expect(store.selection == .channel(deviceID: porch.id, channel: 0))
        #expect(store.pendingRecordingScroll?.at == at)

        // The daily summary is a sheet, so it opens over the current section.
        store.section = .activity
        AppIntentFocus.request(.digest(day: at))
        store.applyPendingIntentFocus()
        #expect(store.section == .activity)
        #expect(store.pendingDigestDay == at)
    }

    @Test("the same live alert twice is two alerts")
    func liveAlertTwice() {
        let store = makeStore()
        for target in [AppIntentFocus.Target.liveChannel(deviceID: porch.id, channelID: 0), .liveCamera(deviceID: porch.id)] {
            let before = store.liveAlertCount
            for tap in 1...2 {
                AppIntentFocus.request(target)
                store.applyPendingIntentFocus()
                // Everything else the store says is the same after the second.
                #expect(store.liveAlertCount == before + tap)
            }
        }

        let before = store.liveAlertCount
        AppIntentFocus.request(.recording(deviceID: porch.id, channelID: 0, at: .now))
        store.applyPendingIntentFocus()
        AppIntentFocus.request(.liveCamera(deviceID: UUID()))
        store.applyPendingIntentFocus()
        #expect(store.liveAlertCount == before)
    }

    @Test("an alert tap closes the wizard for this launch, but not for a camera that is gone")
    func alertTapDuringSetup() {
        let defaults = MemoryDefaults()
        let home = AppHome(store: makeStore(keychainStore: CameraKeychainStore(items: FakeItems(), defaults: defaults)), footage: nil, defaults: defaults)
        home.runSetupAgain()
        AppIntentFocus.request(.liveCamera(deviceID: UUID()))
        home.followRequest()
        #expect(home.screen == .setup)
        AppIntentFocus.request(.liveCamera(deviceID: porch.id))
        home.followRequest()
        #expect(home.screen == .app)
        home.refresh()
        #expect(home.screen == .app)
        // Neither finished nor seen, so the next launch decides again.
        #expect(defaults.string(forKey: AppHome.progressKey) == nil)
        #expect(defaults.string(forKey: AppHome.whatsNewSeenKey) == nil)
    }

    @Test("a widget's link opens its camera, and nothing when the camera isn't in the list")
    func widgetLink() throws {
        let store = makeStore()
        store.section = .settings
        store.selection = .device(porch.id)
        let stranger = try #require(AppIntentFocus.Target(link: AppIntentFocus.Target.link(cameraID: UUID(), channel: 0)))
        AppIntentFocus.request(stranger)
        store.applyPendingIntentFocus()
        #expect(store.section == .settings)
        #expect(store.selection == .device(porch.id))

        let link = AppIntentFocus.Target.link(cameraID: yard.id, channel: 2)
        AppIntentFocus.request(try #require(AppIntentFocus.Target(link: link)))
        store.applyPendingIntentFocus()
        #expect(store.section == .live)
        #expect(store.selection == .channel(deviceID: yard.id, channel: 2))
    }

    @Test("a camera's picture has the camera's name, or its hub's when it has none", arguments: [
        ("Driveway", "Driveway"), (" Shed ", "Shed"), ("  ", "Porch"), ("", "Porch"), (nil, "Porch"),
    ] as [(String?, String)])
    func pictureName(name: String?, saved: String) {
        let session = openSession(porch, in: makeStore())
        #expect(session.name(of: ChannelStatus(channel: 1, name: name, online: 1, typeInfo: "Argus")) == saved)
    }

    @Test("rename trims, saves and ignores an empty name")
    func rename() {
        let store = makeStore()
        let session = openSession(porch, in: store)
        store.rename(porch.id, to: "  Front Door ")
        #expect(session.entry.displayName == "Front Door")
        #expect(store.cameras.first?.displayName == "Front Door")
        #expect(try! CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil)).load()?.first?.displayName == "Front Door")
        store.rename(porch.id, to: "   ")
        #expect(store.cameras.first?.displayName == "Front Door")
    }

    @Test("a rename from another device arrives without losing the open camera")
    func syncedRename() {
        let store = makeStore()
        store.selection = .device(yard.id)
        let session = openSession(yard, in: store)
        var renamed = yard
        renamed.displayName = "Garden"
        try! CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil)).update { _ in [porch, renamed] }
        store.reloadFromStorageIfChanged()
        #expect(store.cameras.last?.displayName == "Garden")
        #expect(session.entry.displayName == "Garden")
        #expect(store.selection == .device(yard.id))
    }

    @Test("a camera removed on another device closes, an open one that stays doesn't", arguments: [true, false])
    func syncedRemoval(opensRemoved: Bool) throws {
        let store = makeStore()
        store.selection = .device(opensRemoved ? yard.id : porch.id)
        try CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil)).update { _ in [porch] }
        store.reloadFromStorageIfChanged()
        #expect(store.cameras == [porch])
        #expect(store.selection == (opensRemoved ? nil : .device(porch.id)))
    }

    private var moved: CameraEntry {
        var camera = yard
        (camera.host, camera.port, camera.useHTTPS) = ("10.0.0.9", 443, true)
        return camera
    }

    @Test("one rotation counts for every stream, and the saved picture follows")
    func rotation() async {
        let turns = Mutex<[[Int: Int]?]>([])
        let store = makeStore()
        store.turnPictures = { _, new, old in turns.withLock { $0 += [old, new] } }
        store.rotateClockwise(deviceID: yard.id, channel: 2)
        store.rotateClockwise(deviceID: yard.id, channel: 2)
        #expect(store.rotation(for: yard.id, channel: 2) == 180)
        #expect(store.rotation(for: yard.id, channel: 1) == 0)
        // An older version on another device reads each stream's own.
        #expect(store.cameras.last?.channelStreamRotations == ["2:main": 180, "2:sub": 180, "2:ext": 180])
        store.setRotation(0, for: yard.id, channel: 2)
        #expect(store.cameras.last?.channelStreamRotations == [:])
        await store.lastTurn?.value
        let changes: [[Int: Int]?] = [[:], [2: 90], [2: 90], [2: 180], [2: 180], [:]]
        #expect(turns.withLock { $0 } == changes)
        // The next launch knows only how it is now.
        turns.withLock { $0 = [] }
        store.cameras = []
        store.cameras = [yard]
        await store.lastTurn?.value
        let launch: [[Int: Int]?] = [nil, [:]]
        #expect(turns.withLock { $0 } == launch)
    }

    @Test("rotations of an older version: the open camera counts, then the grid")
    func oldRotations() {
        var camera = yard
        camera.channelStreamRotations = ["0:main": 90, "0:sub": 270, "1:sub": 180]
        #expect([0, 1, 2].map(camera.rotation) == [90, 180, 0])
        #expect(camera.turns == [0: 90, 1: 180])
        // Turned here, then turned back in an older version, which knows only the open camera.
        camera.setRotation(90, channel: 2)
        camera.channelStreamRotations["2:main"] = nil
        #expect(camera.rotation(channel: 2) == 0)
    }

    @Test("an alert always names its camera")
    func alertName() {
        func channel(_ number: Int, _ name: String?) -> ChannelStatus {
            ChannelStatus(channel: number, name: name, online: 1, typeInfo: nil)
        }
        let store = makeStore()
        let session = openSession(porch, in: store)
        session.channels = [channel(0, " Door "), channel(1, "Gate")]
        #expect(session.alertName(channel: 0) == "Door")
        // The hub leaves a name out while the camera is out of reach.
        session.channels = [channel(0, " "), channel(1, nil)]
        #expect(session.alertName(channel: 0) == "Door")
        session.channels = []
        #expect(session.alertName(channel: 1) == "Gate")
        // One it never named.
        #expect(session.alertName(channel: 4) == "Porch, Camera 5")
        #expect(openSession(yard, in: store).alertName(channel: 0) == "Yard")
    }

    @Test("a new address keeps everything else, and the next session uses it")
    func changeAddress() throws {
        let store = makeStore()
        store.recordTLSFingerprint("pin", for: yard.id)
        store.recordControlTransport(.baichuan, for: yard.id)
        store.setRotation(90, for: yard.id, channel: 0)
        let porchSession = openSession(porch, in: store)
        _ = openSession(yard, in: store)
        guard case .valid(let new) = CameraEntryDraft(displayName: "", host: " 10.0.0.9 ", port: "443", username: "admin", useHTTPS: true)
            .validate(existing: [porch]) else { throw CocoaError(.coderInvalidValue) }

        #expect(store.changeAddress(of: yard.id, to: new))
        var expected = moved
        expected.tlsFingerprint = "pin"
        expected.channelStreamRotations = ["0:main": 90, "0:sub": 90, "0:ext": 90]
        #expect(store.cameras == [porch, expected])
        #expect(try CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil)).load() == [porch, expected])
        #expect(store.sessions[yard.id] == nil)
        #expect(store.sessions[porch.id] === porchSession)
    }

    @Test("a new address from another device ends the session with the old one")
    func syncedAddress() throws {
        let store = makeStore()
        let porchSession = openSession(porch, in: store)
        _ = openSession(yard, in: store)
        try CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil)).update { _ in [porch, moved] }
        store.reloadFromStorageIfChanged()
        #expect(store.sessions[yard.id] == nil)
        #expect(store.sessions[porch.id] === porchSession)
    }

    @Test("a change here keeps a new address from another device, and the other way round")
    func addressAndNameChangedAtOnce() throws {
        let list = CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil))
        var movedAndRenamed = moved
        movedAndRenamed.displayName = "Garden"

        var store = makeStore()
        store.recordControlTransport(.http, for: yard.id)
        try list.update { _ in [porch, moved] }
        store.rename(yard.id, to: "Garden")
        #expect(store.cameras == [porch, movedAndRenamed])
        #expect(try list.load() == [porch, movedAndRenamed])

        store = makeStore()
        var renamed = yard
        renamed.displayName = "Garden"
        try list.update { _ in [porch, renamed] }
        store.changeAddress(of: yard.id, to: moved)
        #expect(store.cameras.last?.host == moved.host)
    }

    @Test("only HTTPS switched on ends the session, too")
    func httpsAlone() {
        let store = makeStore()
        _ = openSession(yard, in: store)
        var secure = yard
        secure.useHTTPS = true
        store.changeAddress(of: yard.id, to: secure)
        #expect(store.sessions[yard.id] == nil)
    }

    @Test("Save waits for another address, and one of another camera is refused")
    func addressForm() {
        var draft = CameraEntryDraft(yard)
        #expect(draft.isAddress(of: yard))
        draft.host = " 10.0.0.2 "
        #expect(draft.isAddress(of: yard))
        draft.host = porch.host
        #expect(!draft.isAddress(of: yard))
        guard case .invalid(let errors) = draft.validate(existing: [porch]) else {
            Issue.record("Two cameras at one address")
            return
        }
        #expect(errors[.host] != nil)
    }

    @Test("a camera can move to either end of the list")
    func moves() {
        let store = makeStore()
        store.moveCameras(fromOffsets: [0], toOffset: 2)
        #expect(store.orderedCameras().map(\.id) == [yard.id, porch.id])
        // The order is saved in the injected preferences, not the real ones.
        #expect(CameraStore(listPersistence: CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil)), preferences: preferences)
            .orderedCameras().map(\.id) == [yard.id, porch.id])
        store.moveCameras(fromOffsets: [1], toOffset: 0)
        #expect(store.orderedCameras().map(\.id) == [porch.id, yard.id])
    }

    @Test("Move Up and Move Down go one place, and stop at the ends")
    func movesByOne() {
        let store = makeStore()
        store.move(porch.id, by: 1)
        #expect(store.orderedCameras().map(\.id) == [yard.id, porch.id])
        store.move(porch.id, by: 1)
        store.move(yard.id, by: -1)
        store.move(UUID(), by: 1)
        #expect(store.orderedCameras().map(\.id) == [yard.id, porch.id])
        store.move(porch.id, by: -1)
        #expect(store.orderedCameras().map(\.id) == [porch.id, yard.id])
    }

    @Test("a move in one part of the sidebar leaves the other part alone")
    func movesInGroup() throws {
        let attic = CameraEntry(displayName: "Attic", host: "10.0.0.3", username: "admin")
        let store = makeStore()
        try CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil)).update { _ in [porch, yard, attic] }
        store.reloadFromStorageIfChanged()
        // Yard is a hub, between two cameras without one.
        let group = [porch.id, attic.id]
        store.move(porch.id, by: 1, among: group)
        #expect(store.orderedCameras().map(\.id) == [attic.id, yard.id, porch.id])
        store.moveCameras([attic.id, porch.id], fromOffsets: [1], toOffset: 0)
        #expect(store.orderedCameras().map(\.id) == [porch.id, yard.id, attic.id])
        store.move(yard.id, by: 1, among: [yard.id])
        // Not in the list any more.
        store.moveCameras([UUID(), porch.id], fromOffsets: [0], toOffset: 2)
        #expect(store.orderedCameras().map(\.id) == [porch.id, yard.id, attic.id])
    }

    @Test("the app reopens the last camera, or the list when that camera is gone")
    func reopensLastCamera() {
        #expect(makeStore().selection == nil)
        preferences.lastViewedCameraID = yard.id
        #expect(makeStore().selection == .device(yard.id))
        preferences.lastViewedCameraID = UUID()
        #expect(makeStore().selection == nil)
    }

    @Test("opening a camera is remembered, going back to the list doesn't forget it")
    func remembersCamera() {
        let store = makeStore()
        store.selection = .channel(deviceID: yard.id, channel: 1)
        store.selection = nil
        #expect(preferences.lastViewedCameraID == yard.id)
    }

    @Test("an alert's clip is forgotten when the person opens another camera")
    func leavesAlert() {
        let store = makeStore()
        AppIntentFocus.request(.recording(deviceID: porch.id, channelID: 0, at: .now))
        store.applyPendingIntentFocus()
        store.selection = .channel(deviceID: porch.id, channel: 0)
        #expect(store.pendingRecordingScroll != nil)
        store.livePath = []
        #expect(store.pendingRecordingScroll == nil)
    }

    private func hub(in store: CameraStore) {
        openSession(porch, in: store).channels = [
            ChannelStatus(channel: 0, name: "Garden Gate", online: 1, typeInfo: nil),
            ChannelStatus(channel: 1, name: "Café", online: 1, typeInfo: nil),
            // An empty place on the hub.
            ChannelStatus(channel: 2, name: "", online: 0, typeInfo: ""),
        ]
    }

    @Test("search finds a hub by the name of one of its cameras, and shows only that camera")
    func searchInHub() {
        let store = makeStore()
        hub(in: store)
        #expect(store.orderedCameras(matching: " cafe").map(\.id) == [porch.id])
        #expect(store.channels(of: porch.id, matching: " cafe").map(\.channel) == [1])
        #expect(store.orderedCameras(matching: "attic").isEmpty)
    }

    @Test("a hub found by its own name, or no search, shows all its cameras")
    func searchForHub() {
        let store = makeStore()
        hub(in: store)
        #expect(store.orderedCameras(matching: "porch").map(\.id) == [porch.id])
        #expect(store.channels(of: porch.id, matching: "porch").map(\.channel) == [0, 1])
        #expect(store.channels(of: porch.id, matching: "").map(\.channel) == [0, 1])
    }

    @Test("the Camera menu counts a hub's cameras one by one")
    func allCameras() {
        let store = makeStore()
        hub(in: store)
        #expect(store.allCameras == [
            .channel(deviceID: porch.id, channel: 0), .channel(deviceID: porch.id, channel: 1), .device(yard.id),
        ])
    }

    @Test("the only camera of a hub opens itself, not the hub; one without a hub opens as a device")
    func onlyCamera() {
        let store = makeStore()
        hub(in: store)
        store.sessions[porch.id]?.channels.remove(at: 1)
        // Not even a name.
        openSession(yard, in: store).channels = [ChannelStatus(channel: 0, name: nil, online: 1, typeInfo: nil)]
        #expect(store.allCameras == [.channel(deviceID: porch.id, channel: 0), .device(yard.id)])
        #expect(GridCamera(session: store.sessions[porch.id]!, channel: store.sessions[porch.id]!.channels[0]).title == "Garden Gate")
        #expect(GridCamera(session: store.sessions[yard.id]!, channel: store.sessions[yard.id]!.channels[0]).title == "Yard")
    }
}
