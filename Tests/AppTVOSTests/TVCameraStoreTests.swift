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
        /// Cameras whose records iCloud listed but couldn't send.
        var failed: [UUID] = []
        var channels: [UUID: [ChannelStatus]] = [:]
        /// What goes wrong at a camera. One with the password "wrong" refuses it anyway.
        var errors: [UUID: any Error] = [:]
        var time = ContinuousClock.now
        /// How many requests the cameras got.
        var asked = 0
        /// The passwords the cameras got, in order.
        var signIns: [String] = []
        var fetches = 0
    }

    /// Holds each call until the test answers it, so answers can come late.
    @MainActor
    final class Held<Value: Sendable> {
        private var calls: [CheckedContinuation<Value, Never>] = []

        func call() async -> Value {
            await withCheckedContinuation { calls.append($0) }
        }

        func wait(for count: Int) async throws {
            while calls.count < count, !Task.isCancelled { await Task.yield() }
            try #require(calls.count >= count)
        }

        func answer(_ call: Int, _ value: Value) {
            calls[call].resume(returning: value)
        }
    }

    private static let refused = ReolinkClientError.loginFailed(CGIError(rspCode: -7, detail: "password wrong"))
    /// A wrong password, or a hub that is starting up.
    private static let loginFailed = ReolinkClientError.loginFailed(CGIError(rspCode: -7, detail: "login failed"))

    private let fake = Fake()
    private let hub = UUID()
    private let porch = UUID()

    private func makeStore() -> TVCameraStore {
        let fake = fake
        return TVCameraStore(
            accountStatus: { fake.account },
            fetch: {
                fake.fetches += 1
                return (try fake.shared.get(), Set(fake.failed.map(CameraCredential.recordName)))
            },
            // Cameras are asked at the same time, so they take turns here.
            channels: { @MainActor in
                fake.signIns.append($0.password)
                if $0.password == "wrong" { throw Self.refused }
                if let error = fake.errors[$0.cameraID] { throw error }
                return fake.channels[$0.cameraID] ?? []
            },
            now: { fake.time }
        )
    }

    /// Runs the repeat without real time. `during` gets the number of each
    /// 10 second wait, and the repeat ends after the last one.
    private func look(_ store: TVCameraStore, waits: Int, during: (Int) -> Void = { _ in }) async {
        var wait = 0
        await store.keepLooking { duration in
            #expect(duration == .seconds(10))
            wait += 1
            if wait > waits { throw CancellationError() }
            fake.time += duration
            during(wait)
        }
    }

    private func shared(
        _ id: UUID, _ name: String, password: String = "pw", host: String = "10.0.0.5", order: [Int] = []
    ) -> CameraCredential {
        CameraCredential(cameraID: id, password: password, camera: .init(
            displayName: name, host: host, port: 443, username: "admin", useHTTPS: true, channelOrder: order))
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
        fake.channels[hub] = [channel(0, "Garage"), channel(1, "", type: ""), channel(2, "Yard"), channel(3, nil, type: "Argus"), channel(.max, "Not a slot")]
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
            fetch: { (credentials, []) },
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

    @Test("An older load that finishes last doesn't replace a newer one", .timeLimit(.minutes(1)))
    func overlappingLoads() async throws {
        let icloud = Held<[CameraCredential]>()
        let store = TVCameraStore(accountStatus: { .available }, fetch: { (await icloud.call(), []) }, channels: { _ in [] })
        let older = Task { await store.load() }
        try await icloud.wait(for: 1)
        let newer = Task { await store.load() }
        try await icloud.wait(for: 2)

        icloud.answer(1, [shared(porch, "Garden")])
        await newer.value
        icloud.answer(0, [shared(porch, "Porch"), shared(hub, "Removed")])
        await older.value
        #expect(store.tiles.map(\.name) == ["Garden"])
    }

    @Test("An older hub answer doesn't replace a newer one", .timeLimit(.minutes(1)))
    func overlappingHubAnswers() async throws {
        let answers = Held<[ChannelStatus]>()
        let credentials = [shared(hub, "Home Hub")]
        let store = TVCameraStore(accountStatus: { .available }, fetch: { (credentials, []) }, channels: { _ in await answers.call() })
        let older = Task { await store.load() }
        try await answers.wait(for: 1)
        let newer = Task { await store.load() }
        try await answers.wait(for: 2)

        answers.answer(1, [channel(0, "Garden")])
        await newer.value
        answers.answer(0, [channel(0, "Porch")])
        await older.value
        #expect(store.tiles.map(\.name) == ["Garden"])
    }

    @Test(
        "After signing out or changing accounts, the old cameras get no new request",
        .timeLimit(.minutes(1)), arguments: [CKAccountStatus.noAccount, .available]
    )
    func oldCamerasAreLeftAlone(account: CKAccountStatus) async throws {
        let fake = fake
        let hub = hub
        let firstRequest = Held<Void>()
        fake.shared = .success([shared(hub, "Home Hub")])
        let store = TVCameraStore(
            accountStatus: { fake.account },
            fetch: { (try fake.shared.get(), []) },
            channels: { credential in
                guard credential.cameraID == hub else { return [] }
                return try await TVCloud.retrying(pause: .zero) {
                    fake.asked += 1
                    if fake.asked == 1 { await firstRequest.call() }
                    throw URLError(.timedOut)
                }
            }
        )
        let older = Task { await store.load() }
        try await firstRequest.wait(for: 1)

        fake.account = account
        fake.shared = .success([shared(porch, "Porch")])
        await store.accountChanged()
        firstRequest.answer(0, ())
        await older.value
        #expect(fake.asked == 1)
        #expect(store.credential(for: hub) == nil)
    }

    @Test(
        "A hub that a newer load interrupted is asked again, even without a new list",
        .timeLimit(.minutes(1)), arguments: [CKAccountStatus.temporarilyUnavailable, .available]
    )
    func interruptedHub(account: CKAccountStatus) async throws {
        let fake = fake
        let firstRequest = Held<Void>()
        let answer = [channel(0, "Garage"), channel(1, "Yard")]
        fake.shared = .success([shared(hub, "Home Hub")])
        let store = TVCameraStore(
            accountStatus: { fake.account },
            fetch: { (try fake.shared.get(), []) },
            channels: { _ in
                fake.asked += 1
                if fake.asked == 1 { await firstRequest.call() }
                return answer
            }
        )
        let older = Task { await store.load() }
        try await firstRequest.wait(for: 1)

        fake.account = account
        fake.shared = .failure(CKError(.networkUnavailable))
        await store.load()
        firstRequest.answer(0, ())
        await older.value
        #expect(store.state == .ready)
        #expect(store.tiles.map(\.name) == ["Garage", "Yard"])
    }

    @Test("Leaving the app stops the requests to the cameras", .timeLimit(.minutes(1)))
    func canceledRequests() async throws {
        let fake = fake
        let firstRequest = Held<Void>()
        fake.shared = .success([shared(hub, "Home Hub")])
        let store = TVCameraStore(
            accountStatus: { .available },
            fetch: { (try fake.shared.get(), []) },
            channels: { _ in
                try await TVCloud.retrying(pause: .zero) {
                    fake.asked += 1
                    if fake.asked == 1 { await firstRequest.call() }
                    throw URLError(.timedOut)
                }
            }
        )
        let load = Task { await store.load() }
        try await firstRequest.wait(for: 1)
        load.cancel()
        firstRequest.answer(0, ())
        await load.value
        #expect(fake.asked == 1)

        await store.refresh()
        #expect(fake.asked == 4, "the canceled request got no answer, so the hub is asked again")
    }

    @Test("A late answer after signing out doesn't bring cameras back", .timeLimit(.minutes(1)))
    func lateAnswerAfterSignOut() async throws {
        let fake = fake
        let icloud = Held<[CameraCredential]>()
        let store = TVCameraStore(accountStatus: { fake.account }, fetch: { (await icloud.call(), []) }, channels: { _ in [] })
        let load = Task { await store.load() }
        try await icloud.wait(for: 1)
        fake.account = .noAccount
        await store.load()

        icloud.answer(0, [shared(porch, "Porch")])
        await load.value
        #expect(store.state == .noAccount)
        #expect(store.tiles.isEmpty)
        #expect(store.credential(for: porch) == nil)
    }

    @Test("A late failure or a late account answer doesn't clear newer cameras", .timeLimit(.minutes(1)), arguments: [true, false])
    func lateFailure(accountAnswersLate: Bool) async throws {
        let accounts = Held<CKAccountStatus>()
        let icloud = Held<Result<[CameraCredential], any Error>>()
        let store = TVCameraStore(
            accountStatus: { await accounts.call() },
            fetch: { (try await icloud.call().get(), []) },
            channels: { _ in [] }
        )
        let older = Task { await store.load() }
        try await accounts.wait(for: 1)
        if !accountAnswersLate {
            accounts.answer(0, .available)
            try await icloud.wait(for: 1)
        }
        let newer = Task { await store.load() }
        try await accounts.wait(for: 2)
        accounts.answer(1, .available)
        try await icloud.wait(for: accountAnswersLate ? 1 : 2)
        icloud.answer(accountAnswersLate ? 0 : 1, .success([shared(porch, "Porch")]))
        await newer.value

        if accountAnswersLate {
            accounts.answer(0, .noAccount)
        } else {
            icloud.answer(0, .failure(CKError(.notAuthenticated)))
        }
        await older.value
        #expect(store.state == .ready)
        #expect(store.tiles.map(\.name) == ["Porch"])
    }

    @Test("A record iCloud can't send keeps its camera, and other changes still show")
    func oneRecordFails() async {
        fake.shared = .success([shared(porch, "Porch"), shared(hub, "Yard")])
        let store = makeStore()
        await store.load()

        fake.shared = .success([shared(hub, "Garden")])
        fake.failed = [porch]
        await store.load()
        #expect(store.tiles.map(\.name) == ["Garden", "Porch"])
        #expect(store.credential(for: porch)?.password == "pw")
    }

    @Test("When the records can't be read, the screen doesn't say to turn sharing on")
    func recordsFail() async {
        fake.shared = .success([CameraCredential(cameraID: hub, password: "pw")])
        fake.failed = [porch]
        let store = makeStore()
        await store.load()
        #expect(store.state == .failed)
    }

    @Test("iCloud asking to sign in clears the cameras")
    func notAuthenticated() async {
        fake.shared = .success([shared(porch, "Porch")])
        let store = makeStore()
        await store.load()

        fake.shared = .failure(CKError(.notAuthenticated))
        await store.load()
        #expect(store.state == .noAccount)
        #expect(store.credential(for: porch) == nil)
    }

    @Test("iCloud being away for a moment keeps the cameras")
    func temporarilyUnavailable() async {
        fake.account = .temporarilyUnavailable
        let store = makeStore()
        await store.load()
        #expect(store.state == .unavailable)

        fake.account = .available
        fake.shared = .success([shared(porch, "Porch")])
        await store.load()
        fake.account = .temporarilyUnavailable
        await store.accountChanged()
        #expect(store.state == .ready)
        #expect(store.tiles.map(\.name) == ["Porch"])
        #expect(fake.signIns.count == 1, "nothing changed, so the camera isn't asked again")
    }

    @Test("iCloud going away during a load has the same screen")
    func unavailableDuringFetch() async {
        fake.shared = .failure(CKError(.accountTemporarilyUnavailable))
        let store = makeStore()
        await store.load()
        #expect(store.state == .unavailable)
    }

    @Test("A restricted account has no cameras")
    func restricted() async {
        fake.shared = .success([shared(porch, "Porch")])
        let store = makeStore()
        await store.load()

        fake.account = .restricted
        await store.load()
        #expect(store.state == .restricted)
        #expect(store.credential(for: porch) == nil)
    }

    @Test("Another account never sees the last one's cameras", .timeLimit(.minutes(1)))
    func accountChanged() async throws {
        let icloud = Held<[CameraCredential]>()
        let store = TVCameraStore(accountStatus: { .available }, fetch: { (await icloud.call(), []) }, channels: { _ in [] })
        let first = Task { await store.load() }
        try await icloud.wait(for: 1)
        icloud.answer(0, [shared(porch, "Porch")])
        await first.value
        #expect(store.state == .ready)

        let change = Task { await store.accountChanged() }
        try await icloud.wait(for: 2)
        #expect(store.state == .loading)
        #expect(store.tiles.isEmpty)
        #expect(store.credential(for: porch) == nil)
        icloud.answer(1, [shared(hub, "Yard")])
        await change.value
        #expect(store.tiles.map(\.name) == ["Yard"])
    }

    @Test("An account change while iCloud is away still counts when it's back")
    func accountChangedWhileAway() async {
        fake.shared = .success([shared(porch, "Porch")])
        let store = makeStore()
        await store.load()

        fake.account = .temporarilyUnavailable
        await store.accountChanged()
        fake.account = .available
        fake.shared = .failure(CKError(.networkUnavailable))
        await store.load()
        #expect(store.state == .failed)
        #expect(store.credential(for: porch) == nil)
    }

    @Test("Without cameras the TV looks every 10 seconds, with cameras once a minute")
    func howOftenItLooks() async {
        let store = makeStore()
        await look(store, waits: 3) { wait in
            #expect(fake.fetches == wait)
            if wait == 3 { fake.shared = .success([shared(porch, "Porch")]) }
        }
        #expect(store.state == .ready)

        fake.fetches = 0
        await look(store, waits: 12) { wait in
            #expect(fake.fetches == 1 + (wait - 1) / 6)
        }
        #expect(fake.fetches == 3)
    }

    @Test("While there are cameras, new ones appear and removed ones go")
    func listChanges() async {
        fake.shared = .success([shared(porch, "Porch")])
        let store = makeStore()
        await look(store, waits: 12) { wait in
            if wait == 1 { fake.shared = .success([shared(porch, "Porch"), shared(hub, "Yard")]) }
            if wait == 7 {
                #expect(store.tiles.map(\.name) == ["Porch", "Yard"])
                fake.shared = .success([shared(hub, "Yard")])
            }
        }
        #expect(store.tiles.map(\.name) == ["Yard"])
        #expect(store.credential(for: porch) == nil)
    }

    @Test("The repeat signs in only to cameras that are new or have new details")
    func repeatedSignIns() async {
        fake.shared = .success([shared(porch, "Porch", password: "wrong")])
        let store = makeStore()
        await look(store, waits: 30) { wait in
            if wait == 13 {
                #expect(fake.signIns == ["wrong"])
                fake.shared = .success([shared(porch, "Porch", password: "wrong"), shared(hub, "Yard", password: "new")])
            }
            if wait == 19 {
                #expect(fake.signIns == ["wrong", "new"])
                fake.shared = .success([shared(porch, "Porch", password: "right"), shared(hub, "Yard", password: "new")])
            }
        }
        #expect(fake.signIns == ["wrong", "new", "right"])
        #expect(store.credential(for: porch)?.password == "right")

        await store.load()
        #expect(fake.signIns.count == 5, "Try Again asks every camera")
    }

    @Test("A hub that was off, or that answered with an error, gets its tiles later without a press", arguments: [
        URLError(.cannotConnectToHost), URLError(.networkConnectionLost), ReolinkClientError.http(status: 503, body: nil),
        ReolinkClientError.loginFailed(CGIError(rspCode: -5, detail: "max session")), ReolinkClientError.emptyResponse
    ] as [any Error])
    func hubReadyLater(error: any Error) async {
        fake.shared = .success([shared(hub, "Home Hub"), shared(porch, "Porch", password: "wrong")])
        fake.channels[hub] = [channel(0, "Garage"), channel(1, "Yard")]
        fake.errors[hub] = error
        let store = makeStore()
        await look(store, waits: 18) { wait in
            if wait == 12 {
                #expect(store.tiles.map(\.name) == ["Home Hub", "Porch"])
                fake.errors = [:]
            }
        }
        #expect(store.tiles.map(\.name) == ["Garage", "Yard", "Porch"])
        #expect(fake.signIns.count { $0 == "pw" } == 3, "once per look, and not again after its list")
        #expect(fake.signIns.count { $0 == "wrong" } == 1, "the camera that refused isn't asked again")
    }

    @Test("A hub that only says \"login failed\" gets one more try, because it says that while it starts up")
    func loginFailed() async {
        fake.shared = .success([shared(hub, "Home Hub")])
        fake.channels[hub] = [channel(0, "Garage"), channel(1, "Yard")]
        fake.errors[hub] = Self.loginFailed
        let store = makeStore()
        await look(store, waits: 12) { wait in
            if wait == 1 { fake.errors = [:] }
        }
        #expect(store.tiles.map(\.name) == ["Garage", "Yard"])
        #expect(fake.signIns.count == 2)

        fake.errors[hub] = Self.loginFailed
        await look(store, waits: 60)
        #expect(fake.signIns.count == 4, "the second one in a row counts as a refused password")
        await look(store, waits: 60)
        #expect(fake.signIns.count == 5, "and the next opening gets only one try")

        fake.shared = .success([shared(hub, "Home Hub", password: "new")])
        await look(store, waits: 60)
        #expect(fake.signIns.count == 7, "a new password starts over")
    }

    @Test("Opening the app asks a camera that refused the password only after five minutes")
    func openedAgain() async {
        fake.shared = .success([shared(porch, "Porch", password: "wrong"), shared(hub, "Yard")])
        let store = makeStore()
        func wrong() -> Int { fake.signIns.count { $0 == "wrong" } }
        await look(store, waits: 0)
        for _ in 1...10 {
            fake.time += .seconds(29)
            await look(store, waits: 0)
        }
        #expect(wrong() == 1)
        #expect(fake.signIns.count == 12, "the other camera is asked at each opening")

        fake.time += .seconds(10)
        await look(store, waits: 30)
        #expect(wrong() == 2)
        fake.time -= .seconds(1)
        await look(store, waits: 0)
        #expect(wrong() == 2, "the five minutes start again")

        await store.checkAgain()
        #expect(wrong() == 3, "a press doesn't wait")
        fake.shared = .success([shared(porch, "Porch", password: "wrong", host: "10.0.0.6"), shared(hub, "Yard")])
        await look(store, waits: 0)
        #expect(wrong() == 4, "new details don't wait")
    }

    @Test("A slow answer from a camera doesn't add to the minute between two looks")
    func slowLook() async {
        let fake = fake
        fake.shared = .success([shared(hub, "Home Hub")])
        let start = fake.time
        var looks: [Duration] = []
        let store = TVCameraStore(
            accountStatus: { .available },
            fetch: { @MainActor in
                looks.append(fake.time - start)
                return (try fake.shared.get(), [])
            },
            channels: { @MainActor _ in
                fake.time += .seconds(49)
                throw URLError(.timedOut)
            },
            now: { fake.time }
        )
        await store.keepLooking {
            fake.time += $0
            if looks.count == 3 { throw CancellationError() }
        }
        #expect(looks == [.zero, .seconds(69), .seconds(138)])
    }

    @Test("A new address with the same password is asked, a new name isn't")
    func newAddress() async {
        fake.shared = .success([shared(porch, "Porch")])
        let store = makeStore()
        await store.load()

        fake.shared = .success([shared(porch, "Garden", order: [1])])
        await store.refresh()
        #expect(store.tiles.map(\.name) == ["Garden"])
        #expect(fake.signIns.count == 1)

        fake.shared = .success([shared(porch, "Garden", host: "10.0.0.6", order: [1])])
        await store.refresh()
        #expect(fake.signIns.count == 2)
    }

    @Test("A camera whose record failed once isn't asked again")
    func recordFailsOnce() async {
        fake.shared = .success([shared(porch, "Porch", password: "wrong"), shared(hub, "Yard")])
        let store = makeStore()
        await store.load()

        fake.shared = .success([shared(hub, "Yard")])
        fake.failed = [porch]
        await store.refresh()
        fake.shared = .success([shared(porch, "Porch", password: "wrong"), shared(hub, "Yard")])
        fake.failed = []
        await store.refresh()
        #expect(fake.signIns.sorted() == ["pw", "wrong"])
    }

    @Test("A hub keeps its tiles when the repeat doesn't ask it, and when it gets new details")
    func hubDuringTheRepeat() async {
        fake.shared = .success([shared(hub, "Home Hub")])
        fake.channels[hub] = [channel(0, "Garage"), channel(1, "Yard")]
        let store = makeStore()
        await look(store, waits: 12) { wait in
            #expect(store.tiles.map(\.name) == ["Garage", "Yard"])
            fake.channels = [:]
            if wait == 7 { fake.shared = .success([shared(hub, "Home Hub", password: "new")]) }
        }
        #expect(fake.signIns == ["pw", "new"])
        #expect(store.tiles.map(\.name) == ["Garage", "Yard"])
    }

    @Test("A hub whose answer the repeat cut off is asked again", .timeLimit(.minutes(1)))
    func repeatInterruptsHub() async throws {
        let fake = fake
        let answers = Held<[ChannelStatus]>()
        fake.shared = .success([shared(hub, "Home Hub")])
        let store = TVCameraStore(
            accountStatus: { .available }, fetch: { (try fake.shared.get(), []) }, channels: { _ in await answers.call() }
        )
        let older = Task { await store.load() }
        try await answers.wait(for: 1)
        let newer = Task { await store.refresh() }
        try await answers.wait(for: 2)
        answers.answer(0, [])
        answers.answer(1, [channel(0, "Garage"), channel(1, "Yard")])
        await older.value
        await newer.value
        #expect(store.tiles.map(\.name) == ["Garage", "Yard"])
    }

    @Test("After signing out and in again, a hub is asked again, but not a camera that refused the password")
    func signedInAgain() async {
        fake.shared = .success([shared(hub, "Home Hub"), shared(porch, "Porch", password: "wrong")])
        fake.channels[hub] = [channel(0, "Garage"), channel(1, "Yard")]
        let store = makeStore()
        await store.load()
        fake.account = .noAccount
        await store.refresh()
        #expect(store.tiles.isEmpty)

        fake.account = .available
        await store.refresh()
        #expect(fake.signIns.sorted() == ["pw", "pw", "wrong"])
        #expect(store.tiles.map(\.name) == ["Garage", "Yard", "Porch"])

        fake.shared = .success([shared(hub, "Home Hub", password: "wrong"), shared(porch, "Porch", password: "wrong")])
        await store.refresh()
        #expect(fake.signIns.count { $0 == "wrong" } == 2, "the hub has a new password now, and refuses it")

        await store.accountChanged()
        #expect(fake.signIns.count { $0 == "wrong" } == 2)
        await store.load()
        #expect(fake.signIns.count { $0 == "wrong" } == 4, "Try Again asks every camera")
    }

    @Test("A second press on Check Again does nothing while the first check runs", .timeLimit(.minutes(1)))
    func checkAgain() async throws {
        let fake = fake
        let icloud = Held<[CameraCredential]>()
        let store = TVCameraStore(
            accountStatus: { .available },
            fetch: {
                fake.fetches += 1
                return (await icloud.call(), [])
            },
            channels: { _ in [] }
        )
        let first = Task { await store.checkAgain() }
        try await icloud.wait(for: 1)
        let second = Task { await store.checkAgain() }
        for _ in 0..<20 { await Task.yield() }
        #expect(fake.fetches == 1)
        icloud.answer(0, [])
        if fake.fetches > 1 { icloud.answer(1, []) }
        await first.value
        await second.value

        let third = Task { await store.checkAgain() }
        try await icloud.wait(for: fake.fetches + 1)
        icloud.answer(fake.fetches - 1, [])
        await third.value
        #expect(store.state == .nothingShared)
    }
}
