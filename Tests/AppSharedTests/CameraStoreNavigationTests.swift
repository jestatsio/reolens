import Testing
import Foundation
import ReolinkAPI
@testable import AppShared

/// A `UserDefaults` suite removed when its test ends. Its name is a path in the
/// temporary folder: a plain name leaves a file in `~/Library/Preferences`,
/// even after the suite is removed.
final class ThrowawayDefaults {
    private let name: String
    let defaults: UserDefaults

    init(_ prefix: String) {
        name = Self.path(prefix)
        defaults = UserDefaults(suiteName: name)!
    }

    deinit { Self.remove(name) }

    /// A suite name for a test that makes its own `UserDefaults`.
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

    func makeStore() -> CameraStore {
        let persistence = CameraListPersistence(backend: backend, errors: AppErrorRecorder(storeURL: nil))
        try! persistence.update { _ in [porch, yard] }
        return CameraStore(listPersistence: persistence, preferences: preferences)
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
        #expect(store.pendingIntentNavigation == nil)

        let link = AppIntentFocus.Target.link(cameraID: yard.id, channel: 2)
        AppIntentFocus.request(try #require(AppIntentFocus.Target(link: link)))
        store.applyPendingIntentFocus()
        #expect(store.section == .live)
        #expect(store.selection == .channel(deviceID: yard.id, channel: 2))
        #expect(store.pendingIntentNavigation == .liveChannel(deviceID: yard.id, channelID: 2))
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
}
