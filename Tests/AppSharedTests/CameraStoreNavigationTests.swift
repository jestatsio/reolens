import Testing
import Foundation
import ReolinkAPI
@testable import AppShared

@MainActor
@Suite("Camera store: sections, open camera and rename")
struct CameraStoreNavigationTests {
    /// Never touches the real camera list or the real preferences.
    final class MemoryBackend: CameraListPersistence.Backend {
        var data: Data?
        func read() -> Data? { data }
        func write(_ data: Data) { self.data = data }
    }

    let backend = MemoryBackend()
    let preferences = AppPreferences(defaults: UserDefaults(suiteName: "nav-\(UUID().uuidString)")!)
    let porch = CameraEntry(displayName: "Porch", host: "10.0.0.1", username: "admin")
    let yard = CameraEntry(displayName: "Yard", host: "10.0.0.2", username: "admin")

    func makeStore() -> CameraStore {
        let persistence = CameraListPersistence(backend: backend)
        persistence.save([porch, yard])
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
    }

    @Test("rename trims, saves and ignores an empty name")
    func rename() {
        let store = makeStore()
        let session = openSession(porch, in: store)
        store.rename(porch.id, to: "  Front Door ")
        #expect(session.entry.displayName == "Front Door")
        #expect(store.cameras.first?.displayName == "Front Door")
        #expect(CameraListPersistence(backend: backend).load()?.first?.displayName == "Front Door")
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
        CameraListPersistence(backend: backend).save([porch, renamed])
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
        #expect(CameraStore(listPersistence: CameraListPersistence(backend: backend), preferences: preferences)
            .orderedCameras().map(\.id) == [yard.id, porch.id])
        store.moveCameras(fromOffsets: [1], toOffset: 0)
        #expect(store.orderedCameras().map(\.id) == [porch.id, yard.id])
    }
}
