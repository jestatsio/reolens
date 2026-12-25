import Foundation
import Testing
import ReolinkAPI
@testable import AppShared

/// A camera can leave the list on another device, or while the app is closed.
@MainActor
@Suite("Saved clip pictures of cameras that left the list")
struct StrayPicturesTests {

    private let storage = CameraListSafetyTests.Storage()
    private let throwaway = ThrowawayDefaults("pictures")
    private let folder = FileManager.default.temporaryDirectory.appending(path: "stray-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let cache: ThumbnailCache
    private let porch = CameraEntry(displayName: "Porch", host: "192.0.2.1", username: "admin")
    private let yard = CameraEntry(displayName: "Yard", host: "192.0.2.2", username: "admin")

    init() {
        cache = ThumbnailCache(directory: folder)
    }

    private func launch(_ backend: (any CameraListPersistence.Backend)? = nil) -> CameraStore {
        CameraStore(
            listPersistence: CameraListPersistence(backend: backend ?? storage, errors: AppErrorRecorder(storeURL: nil)),
            preferences: AppPreferences(defaults: throwaway.defaults),
            keychainStore: CameraKeychainStore(items: FakeKeychain()),
            purgePictures: { [cache] ids in await cache.purge(keeping: ids) })
    }

    private func savePictures() async {
        for camera in [porch, yard] {
            await cache.write(Data("picture".utf8), camera: camera.id, channel: 0, clip: "a.mp4")
        }
    }

    /// Which of the two cameras still have their picture, after `store` is done removing.
    private func kept(_ store: CameraStore) async -> [String] {
        await store.pictureCleanup?.value
        var names: [String] = []
        for camera in [porch, yard] {
            let picture = await cache.read(camera: camera.id, channel: 0, clip: "a.mp4")
            if picture != nil { names.append(camera.displayName) }
        }
        return names
    }

    @Test("A camera that another device removed loses its pictures at the next reload")
    func removedElsewhere() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try storage.replace(with: [porch, yard])
        await savePictures()
        let store = launch()
        #expect(await kept(store) == ["Porch", "Yard"])

        try storage.replace(with: [porch])
        storage.remoteChange()

        #expect(await kept(store) == ["Porch"])
    }

    @Test("A camera that another device removed is disconnected, the others aren't")
    func removedElsewhereEndsSession() throws {
        try storage.replace(with: [porch, yard])
        let store = launch()
        for camera in [porch, yard] {
            store.sessions[camera.id] = CameraSession(entry: camera, credentials: CameraCredentials(
                host: camera.host, port: camera.port, username: camera.username, password: "x", useHTTPS: false))
        }

        try storage.replace(with: [porch])
        storage.remoteChange()

        #expect(Array(store.sessions.keys) == [porch.id])
    }

    @Test("A camera that another device removed loses its pictures at the next save")
    func removedElsewhereSeenBySaving() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try storage.replace(with: [porch, yard])
        await savePictures()
        let store = launch()

        try storage.replace(with: [porch])
        store.rename(porch.id, to: "Front")

        #expect(await kept(store) == ["Porch"])
    }

    @Test("A removal that waited while the list changed keeps the pictures of a camera that was added", arguments: [true, false])
    func addedMeanwhile(newListIsComplete: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try storage.replace(with: [porch])
        await savePictures()
        // Until the first `await`, no removal runs.
        let store = launch()
        storage.iCloudHasAnswered = newListIsComplete
        try storage.replace(with: [porch, yard])
        storage.remoteChange()
        #expect(await kept(store) == ["Porch", "Yard"])

        // The skipped one is done when the same list comes back.
        storage.iCloudHasAnswered = true
        try storage.replace(with: [porch])
        storage.remoteChange()
        #expect(await kept(store) == ["Porch"])
    }

    @Test("A camera removed while the app was closed loses its pictures at launch")
    func removedWhileClosed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try storage.replace(with: [yard])
        await savePictures()

        let store = launch()

        #expect(await kept(store) == ["Yard"])
    }

    @Test("A list that was read as empty removes every camera's pictures")
    func emptyList() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try storage.replace(with: [])
        await savePictures()

        let store = launch()

        #expect(await kept(store).isEmpty)
    }

    @Test("A list that can't be read removes nothing", arguments: [true, false])
    func unreadable(broken: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        if broken {
            storage.data = Data("[{".utf8)
        } else {
            storage.readError = CocoaError(.ubiquitousFileUnavailable)
        }
        await savePictures()
        let store = launch()
        store.reloadFromStorageIfChanged()

        #expect(await kept(store) == ["Porch", "Yard"])
    }

    @Test("A missing list removes nothing, also with an old local list")
    func missing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        await savePictures()
        let without = launch()
        #expect(await kept(without) == ["Porch", "Yard"])

        storage.legacy = try JSONEncoder().encode([porch])
        let withOld = launch()
        #expect(await kept(withOld) == ["Porch", "Yard"])
    }

    @Test("Until iCloud has answered, nothing is removed")
    func iCloudNotAnswered() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        storage.iCloudHasAnswered = false
        try storage.replace(with: [porch])
        await savePictures()
        let store = launch()
        #expect(await kept(store) == ["Porch", "Yard"])

        // The list is the same, but now it is known to be all of it.
        storage.iCloudHasAnswered = true
        storage.remoteChange()

        #expect(await kept(store) == ["Porch"])
    }

    @Test("While a kept version is missing or a newer list is on its way, nothing is removed", arguments: [true, false])
    func unsettled(versionIsMissing: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = CameraListConflictTests.Device()
        try device.replace(with: [porch])
        try device.keepBeside([porch])
        if versionIsMissing {
            device.missing = [1]
        } else {
            device.isSettled = false
        }
        await savePictures()

        let store = launch(device)

        #expect(await kept(store) == ["Porch", "Yard"])
    }
}
