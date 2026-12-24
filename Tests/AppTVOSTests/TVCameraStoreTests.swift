import CloudKit
import Foundation
import ReolinkAPI
import Testing
@testable import AppTVOS

@Suite("Apple TV camera list")
@MainActor
struct TVCameraStoreTests {
    /// Stands in for iCloud and the cameras. Tests change it between loads.
    final class Fake: @unchecked Sendable {
        var account = CKAccountStatus.available
        var shared: Result<[CameraCredential], any Error> = .success([])
        var channels: [UUID: [ChannelStatus]] = [:]
    }

    private let fake = Fake()
    private let hub = UUID()
    private let porch = UUID()

    private func makeStore() -> TVCameraStore {
        let fake = fake
        return TVCameraStore(
            accountStatus: { fake.account },
            fetch: { try fake.shared.get() },
            channels: { fake.channels[$0.cameraID] ?? [] }
        )
    }

    private func shared(_ id: UUID, _ name: String, order: [Int] = []) -> CameraCredential {
        CameraCredential(cameraID: id, password: "pw", camera: .init(
            displayName: name, host: "10.0.0.5", port: 443, username: "admin", useHTTPS: true, channelOrder: order))
    }

    private func channel(_ number: Int, _ name: String?, type: String? = nil) -> ChannelStatus {
        ChannelStatus(channel: number, name: name, online: 1, typeInfo: type)
    }

    @Test("Each problem has its own screen")
    func problems() async {
        let store = makeStore()
        #expect(store.state == .loading)

        await store.load()
        #expect(store.state == .nothingShared)

        fake.shared = .failure(CKError(.networkUnavailable))
        await store.load()
        #expect(store.state == .failed)

        fake.account = .noAccount
        await store.load()
        #expect(store.state == .noAccount)
    }

    @Test("A password shared by 0.10, without camera details, isn't a camera yet")
    func olderRecord() async {
        fake.shared = .success([CameraCredential(cameraID: porch, password: "pw")])
        let store = makeStore()
        await store.load()
        #expect(store.state == .nothingShared)
    }

    @Test("A Home Hub shows one tile per camera, in the user's order, without empty slots")
    func hub() async {
        fake.shared = .success([shared(porch, "Porch"), shared(hub, "Home Hub", order: [2, 0])])
        fake.channels[hub] = [channel(0, "Garage"), channel(1, "", type: ""), channel(2, "Yard"), channel(3, nil, type: "Argus")]
        let store = makeStore()
        await store.load()
        #expect(store.state == .ready)
        #expect(store.tiles.map(\.name) == ["Yard", "Garage", "Camera 4", "Porch"])
        #expect(store.tiles.map(\.channel) == [2, 0, 3, 0])
        #expect(store.credential(for: hub)?.password == "pw")
    }

    @Test("Renaming or removing a camera shows after the next load")
    func changed() async {
        fake.shared = .success([shared(porch, "Porch"), shared(hub, "Yard")])
        let store = makeStore()
        await store.load()
        #expect(store.tiles.map(\.name) == ["Porch", "Yard"])

        fake.shared = .success([shared(hub, "Garden")])
        await store.load()
        #expect(store.tiles.map(\.name) == ["Garden"])
        #expect(store.credential(for: porch) == nil)
    }

    @Test("A failed refresh keeps the cameras, and signing out clears them")
    func refresh() async {
        fake.shared = .success([shared(hub, "Home Hub")])
        fake.channels[hub] = [channel(0, "Garage"), channel(1, "Yard")]
        let store = makeStore()
        await store.load()

        fake.shared = .failure(CKError(.networkUnavailable))
        await store.load()
        #expect(store.state == .ready)
        #expect(store.tiles.count == 2)

        fake.shared = .success([shared(hub, "Home Hub")])
        fake.channels[hub] = []
        await store.load()
        #expect(store.tiles.map(\.name) == ["Garage", "Yard"], "the hub didn't answer this time")

        fake.account = .noAccount
        await store.load()
        #expect(store.state == .noAccount)
        #expect(store.tiles.isEmpty)
        #expect(store.credential(for: hub) == nil)
    }

    @Test("Every page of results is read")
    nonisolated func pages() async throws {
        let pages = [["a", "b"], ["c"], [], ["d"]]
        func page(_ index: Int) -> ([String], Int?) {
            (pages[index], index + 1 < pages.count ? index + 1 : nil)
        }
        let all = try await TVCloud.allPages(first: { page(0) }, next: { page($0) })
        #expect(all == ["a", "b", "c", "d"])
    }

    @Test("A camera that is off doesn't hold up the others", .timeLimit(.minutes(1)))
    func slowCamera() async {
        let (off, turnOn) = AsyncStream.makeStream(of: Void.self)
        let credentials = [shared(porch, "Attic"), shared(hub, "Home Hub")]
        let answer = [channel(0, "Garage"), channel(1, "Yard")]
        let hub = hub
        let store = TVCameraStore(
            accountStatus: { .available },
            fetch: { credentials },
            channels: { credential in
                if credential.cameraID == hub { return answer }
                for await _ in off {}
                return []
            }
        )
        let load = Task { await store.load() }
        while store.tiles.count < 3, !Task.isCancelled { await Task.yield() }
        #expect(store.state == .ready)
        #expect(store.tiles.map(\.name) == ["Attic", "Garage", "Yard"])
        turnOn.finish()
        await load.value
    }

    @Test("A hub without cameras still has a tile, so the screen isn't blank")
    func emptyHub() async {
        fake.shared = .success([shared(hub, "Home Hub")])
        fake.channels[hub] = [channel(0, "", type: ""), channel(1, nil)]
        let store = makeStore()
        await store.load()
        #expect(store.tiles.map(\.name) == ["Home Hub"])
    }

    @Test("Leaving the app during a load isn't shown as a problem")
    func canceledLoad() async {
        fake.shared = .failure(CancellationError())
        let store = makeStore()
        let load = Task { await store.load() }
        load.cancel()
        await load.value
        #expect(store.state == .loading)
    }
}
