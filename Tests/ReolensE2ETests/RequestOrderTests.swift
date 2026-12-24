import Foundation
import Testing
@testable import ReolinkAPI

/// The camera must get requests in the order the app made them. A "stop" that
/// passes its "move" leaves the camera turning with nobody holding the key.
///
/// `StubCamera` holds a reply until the test has every request waiting, so
/// timing never decides a result. The time limit is there to name the test that
/// deadlocks; the run itself then has to be stopped. `.serialized` because
/// `StubCameraProtocol` finds its camera through a static.
@Suite("Requests reach the camera in order", .serialized, .timeLimit(.minutes(1)))
struct RequestOrderTests {
    private let camera = StubCamera()
    private let client: CGIClient

    init() {
        StubCameraProtocol.camera = camera
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubCameraProtocol.self]
        client = CGIClient(
            credentials: CameraCredentials(host: "192.0.2.20", port: 80, username: "admin", password: "x"),
            urlSession: URLSession(configuration: config)
        )
    }

    @Test("Move, then stop, with no token yet")
    func firstLogin() async throws {
        await camera.hold("Login")
        let move = await press(.left)
        let stop = await press(.stop)
        await camera.release("Login")

        try await move.value
        try await stop.value
        await expectRequests(["Login", "PtzCtrl Left T1", "PtzCtrl Stop T1"])
    }

    @Test("Move, then stop, with a token the camera refuses")
    func refusedToken() async throws {
        _ = try await client.login()
        await camera.forgetToken()
        await camera.hold("PtzCtrl Left T1")
        let move = await press(.left)
        let stop = await press(.stop)
        await camera.release("PtzCtrl Left T1")

        try await move.value
        try await stop.value
        await expectRequests([
            "Login", "PtzCtrl Left T1", "Login", "PtzCtrl Left T2", "PtzCtrl Stop T2"
        ])
    }

    @Test("A raw request logs in again before the next request goes")
    func refusedTokenRaw() async throws {
        _ = try await client.login()
        await camera.forgetToken()
        await camera.hold("GetChannelstatus T1")
        let status = await askChannelStatus()
        let stop = await press(.stop)
        await camera.release("GetChannelstatus T1")

        _ = try await status.value
        try await stop.value
        await expectRequests([
            "Login", "GetChannelstatus T1", "Login", "GetChannelstatus T2", "PtzCtrl Stop T2"
        ])
    }

    @Test("A failed login fails everything waiting on it, once, and the client recovers")
    func failedLogin() async throws {
        await camera.refuseLogins(true)
        await camera.hold("Login")
        let move = await press(.left)
        let stop = await press(.stop)
        await camera.release("Login")

        for task in [move, stop] {
            let error = await #expect(throws: ReolinkClientError.self) { try await task.value }
            guard case .loginFailed(let reason) = error else {
                Issue.record("expected loginFailed, got \(String(describing: error))")
                continue
            }
            #expect(reason?.rspCode == -7)
        }
        // One attempt, not one per request: cameras lock out repeated failures.
        await expectRequests(["Login"])

        await camera.refuseLogins(false)
        try await press(.left).value
        await expectRequests(["Login", "Login", "PtzCtrl Left T1"])
    }

    @Test("A request canceled while it waits is never sent")
    func canceledWaiter() async throws {
        await camera.hold("Login")
        let move = await press(.left)
        let canceled = await press(.up)
        let stop = await press(.stop)
        canceled.cancel()
        await camera.release("Login")

        try await move.value
        await #expect(throws: CancellationError.self) { try await canceled.value }
        try await stop.value
        await expectRequests(["Login", "PtzCtrl Left T1", "PtzCtrl Stop T1"])
    }

    @Test("A request that is already canceled returns at once and is never sent")
    func alreadyCanceled() async throws {
        _ = try await client.login()
        await camera.hold("PtzCtrl Left T1")
        let move = await press(.left)
        let canceled = Task.immediate {
            withUnsafeCurrentTask { $0?.cancel() }
            try await client.sendIgnoringValue(Commands.ptzCtrl(channel: 0, op: .up))
        }
        // The move still has no answer, so a call that waited in line would not return.
        await #expect(throws: CancellationError.self) { try await canceled.value }

        await camera.release("PtzCtrl Left T1")
        try await move.value
        await expectRequests(["Login", "PtzCtrl Left T1"])
    }

    @Test("Canceling a request while it is being sent lets the next one go")
    func canceledWhileSending() async throws {
        _ = try await client.login()
        await camera.hold("PtzCtrl Left T1")
        let move = await press(.left)
        let stop = await press(.stop)
        await camera.waitFor("PtzCtrl Left T1")
        move.cancel()

        // The camera never answers the move, so only the cancel can end its turn.
        let error = await #expect(throws: URLError.self) { try await move.value }
        #expect(error?.code == .cancelled)
        try await stop.value
        try await press(.right).value
        await expectRequests(["Login", "PtzCtrl Left T1", "PtzCtrl Stop T1", "PtzCtrl Right T1"])
        await camera.release("PtzCtrl Left T1")
    }

    @Test("Canceling the request that is logging in keeps the login for the next one")
    func canceledDuringLogin() async throws {
        await camera.hold("Login")
        let move = await press(.left)
        let stop = await press(.stop)
        move.cancel()
        await camera.release("Login")

        await #expect(throws: CancellationError.self) { try await move.value }
        try await stop.value
        await expectRequests(["Login", "PtzCtrl Stop T1"])
    }

    @Test("Logging out between two requests")
    func logout() async throws {
        _ = try await client.login()
        await camera.hold("PtzCtrl Left T1")
        let move = await press(.left)
        let logout = Task.immediate { await client.logout() }
        await settle()
        let stop = await press(.stop)
        await camera.release("PtzCtrl Left T1")

        try await move.value
        await logout.value
        try await stop.value
        await expectRequests([
            "Login", "PtzCtrl Left T1", "Logout T1", "Login", "PtzCtrl Stop T2"
        ])
    }

    @Test("A request whose connection drops lets the next one go before it tries again")
    func droppedConnection() async throws {
        _ = try await client.login()
        await camera.dropNext("GetChannelstatus T1")
        await camera.hold("GetChannelstatus T1")
        let status = await askChannelStatus()
        let stop = await press(.stop)
        await camera.release("GetChannelstatus T1")

        _ = try await status.value
        try await stop.value
        await expectRequests([
            "Login", "GetChannelstatus T1", "PtzCtrl Stop T1", "GetChannelstatus T1"
        ])
    }

    @Test("A snapshot waits for the login, not for the requests ahead of it")
    func snapshotRunsBeside() async throws {
        await camera.hold("Login")
        await camera.hold("PtzCtrl Left T1")
        let move = await press(.left)
        let stop = await press(.stop)
        let snapshot = Task.immediate { try await client.snapshotData(channel: 0) }
        await settle()
        await camera.release("Login")

        // The move still has no answer, so the stop is still waiting.
        _ = try await snapshot.value
        let requests = await camera.requests
        #expect(!requests.contains("PtzCtrl Stop T1"))

        await camera.release("PtzCtrl Left T1")
        try await move.value
        try await stop.value
    }

    // MARK: - Helpers

    private func expectRequests(_ expected: [String], sourceLocation: SourceLocation = #_sourceLocation) async {
        let requests = await camera.requests
        #expect(requests == expected, sourceLocation: sourceLocation)
    }

    private func press(_ op: PtzOp) async -> Task<Void, any Error> {
        let task = Task.immediate {
            try await client.sendIgnoringValue(Commands.ptzCtrl(channel: 0, op: op))
        }
        await settle()
        return task
    }

    private func askChannelStatus() async -> Task<Data, any Error> {
        let task = Task.immediate { try await client.sendCapturingRaw(Commands.getChannelStatus()) }
        await settle()
        return task
    }

    /// The client is an actor, so once it answers this it has run the request
    /// started just before up to the point where that request waits.
    private func settle() async {
        _ = await client.currentToken
    }
}

/// Grants T1, T2, … and accepts only the latest one.
private actor StubCamera {
    enum Reply { case data(Data), drop }

    private(set) var requests: [String] = []
    private var loginCount = 0
    private var validToken: String?
    private var refusesLogins = false
    private var toDrop: Set<String> = []
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var arrivals: [String: CheckedContinuation<Void, Never>] = [:]

    func forgetToken() { validToken = nil }
    func refuseLogins(_ refuse: Bool) { refusesLogins = refuse }
    func dropNext(_ request: String) { toDrop.insert(request) }

    func hold(_ request: String) { held[request] = [] }
    func release(_ request: String) {
        for waiter in held.removeValue(forKey: request) ?? [] { waiter.resume() }
    }

    /// Returns once `request` has reached the camera.
    func waitFor(_ request: String) async {
        guard !requests.contains(request) else { return }
        await withCheckedContinuation { arrivals[request] = $0 }
    }

    func reply(to request: String, token: String?) async -> Reply {
        requests.append(request)
        arrivals.removeValue(forKey: request)?.resume()
        if held[request] != nil {
            await withCheckedContinuation { held[request]?.append($0) }
        }
        if toDrop.remove(request) != nil { return .drop }
        if request == "Login" {
            guard !refusesLogins else { return refusal(-7, "login failed") }
            loginCount += 1
            let token = "T\(loginCount)"
            validToken = token
            return .data(Data(#"[{"cmd":"Login","code":0,"value":{"Token":{"leaseTime":3600,"name":"\#(token)"}}}]"#.utf8))
        }
        guard token == validToken else { return refusal(-6, "please login first") }
        if request.hasPrefix("Logout") { validToken = nil }
        if request.hasPrefix("Snap") { return .data(MockReolinkServer.jpeg) }
        return .data(Data(#"[{"cmd":"Any","code":0,"value":{"rspCode":200}}]"#.utf8))
    }

    private func refusal(_ rspCode: Int, _ detail: String) -> Reply {
        .data(MockReolinkServer.Reply.refused("Any", rspCode, detail).body)
    }
}

private final class StubCameraProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var camera: StubCamera?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        struct Command: Decodable {
            struct Param: Decodable { let op: String? }
            let param: Param?
        }
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let token = query.first { $0.name == "token" }?.value
        let command = MockURLProtocol.readBody(from: request)
            .flatMap { try? JSONDecoder().decode([Command].self, from: $0).first }
        // "Login", "PtzCtrl Left T1", "Snap T1"
        let name = [query.first { $0.name == "cmd" }?.value, command?.param?.op, token]
            .compactMap(\.self).joined(separator: " ")
        let camera = Self.camera!
        // Swift 6.4 ignores `@unchecked Sendable` on a second URLProtocol subclass in a module.
        nonisolated(unsafe) let request = self
        Task { request.finish(with: await camera.reply(to: name, token: token)) }
    }

    private func finish(with reply: StubCamera.Reply) {
        switch reply {
        case .data(let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .drop:
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        }
    }
}
