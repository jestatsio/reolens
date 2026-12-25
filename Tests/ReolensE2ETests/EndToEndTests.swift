import Foundation
import Testing
@testable import ReolinkAPI

/// End-to-end test for the Reolink CGI client.
///
/// Drives the full command pipeline against an in-process URL-protocol
/// stub that simulates a Reolink Home Hub: login (returns a token),
/// GetDevInfo (one camera attached), GetChannelstatus (one online
/// channel), GetMdState (no motion), then GetMdState again (motion
/// triggered) — all through the same `CGIClient` actor instance, which
/// must reuse its cached token across the second-and-later calls.
///
/// This is the smallest meaningful test that catches:
///   - URL construction (cgiURL append, query items)
///   - JSON encoding of batched commands
///   - Token issue/cache (only one Login should hit the wire)
///   - Per-command response decoding
///   - Retry after a dropped login (the test fakes "please login first"
///     mid-session and verifies the client logs in again and retries)
///
/// All without touching SwiftUI, the keychain, or any real network.
/// `.serialized` because the URLProtocol stub holds a process-wide
/// `static var server` reference. Running these tests in parallel would
/// have one test's requests land on another test's mock.
@Suite("Reolink end-to-end (mocked transport)", .serialized)
struct EndToEndTests {

    @Test("Full session flow: login → device info → channels → motion poll → token reuse")
    func fullSessionFlow() async throws {
        let mock = MockReolinkServer()
        await mock.reset()
        MockURLProtocol.server = mock

        let session = makeSession()
        let creds = CameraCredentials(
            host: "192.0.2.10",   // RFC 5737 — guaranteed to never be a real host
            port: 80,
            username: "admin",
            password: "hunter2"
        )
        let client = CGIClient(credentials: creds, urlSession: session)

        // 1. Initial login lands cached token.
        let token = try await client.login()
        #expect(!token.name.isEmpty)
        #expect(token.leaseTime > 0)

        // 2. GetDevInfo. The client should reuse the cached token (not log
        //    in again).
        let devInfo: DeviceInfoEnvelope = try await client.send(
            Commands.getDevInfo(),
            as: DeviceInfoEnvelope.self
        )
        #expect(devInfo.DevInfo.model == "Reolink Home Hub")
        #expect(devInfo.DevInfo.channelNum == 1)
        #expect(devInfo.DevInfo.isHomeHub)

        // 3. GetChannelstatus. One online camera.
        let channels: ChannelStatusEnvelope = try await client.send(
            Commands.getChannelStatus(),
            as: ChannelStatusEnvelope.self
        )
        #expect(channels.count == 1)
        #expect(channels.status.first?.isOnline == true)
        #expect(channels.status.first?.name == "Front Door")

        // 4. First motion poll: nothing happening.
        let quiet: MotionStateValue = try await client.send(
            Commands.getMdState(channel: 0),
            as: MotionStateValue.self
        )
        #expect(quiet.isTriggered == false)

        // 5. Flip the mock to "motion firing" and poll again. Same token.
        await mock.setMotion(triggered: true)
        let firing: MotionStateValue = try await client.send(
            Commands.getMdState(channel: 0),
            as: MotionStateValue.self
        )
        #expect(firing.isTriggered)

        // 6. Confirm token wasn't issued more than once across all calls.
        let stats = await mock.snapshot()
        #expect(stats.loginCount == 1, "client should reuse cached token, not re-login per call")
        #expect(stats.commandsSeen.contains("GetDevInfo"))
        #expect(stats.commandsSeen.contains("GetChannelstatus"))
        #expect(stats.commandsSeen.contains("GetMdState"))
    }

    @Test("Transparent re-login after the camera drops the login")
    func reloginOnExpiredToken() async throws {
        let mock = MockReolinkServer()
        await mock.reset()
        // The next GetDevInfo is refused, as after a restart of the camera.
        await mock.answer("GetDevInfo", with: .refused("GetDevInfo", -6, "please login first"))
        MockURLProtocol.server = mock

        let session = makeSession()
        let creds = CameraCredentials(host: "192.0.2.11", port: 80, username: "admin", password: "x")
        let client = CGIClient(credentials: creds, urlSession: session)

        let info: DeviceInfoEnvelope = try await client.send(
            Commands.getDevInfo(),
            as: DeviceInfoEnvelope.self
        )
        #expect(info.DevInfo.model == "Reolink Home Hub")

        let stats = await mock.snapshot()
        // First Login → Server issues token
        // GetDevInfo → mock refuses, client drops cached token
        // Second Login → Server issues fresh token
        // GetDevInfo retry → success
        #expect(stats.loginCount == 2, "client should re-login exactly once")
    }

    // MARK: - Helpers

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

// MARK: - In-process Reolink mock

/// A minimal, thread-safe stand-in for a Reolink device's CGI endpoint.
/// Tracks issued tokens, command counts, and a couple of toggleable
/// state flags so tests can assert behavior without touching the wire.
actor MockReolinkServer {
    struct Snapshot {
        let loginCount: Int
        let commandsSeen: Set<String>
        let issuedToken: String?
    }

    struct Reply {
        var status = 200
        var body: Data

        static func text(_ body: String, status: Int = 200) -> Reply {
            Reply(status: status, body: Data(body.utf8))
        }

        /// A login that works. One with a lease under a minute counts as run out.
        static func login(_ name: String, lease: Int = 3600) -> Reply {
            .text(#"[{"cmd":"Login","code":0,"value":{"Token":{"leaseTime":\#(lease),"name":"\#(name)"}}}]"#)
        }

        /// Nothing listens on the port.
        static let closedPort = Reply(status: 0, body: Data())

        /// A refusal the way real cameras write it, spaces included.
        static func refused(_ cmd: String, _ rspCode: Int, _ detail: String? = nil) -> Reply {
            let detail = detail.map { #""detail" : "\#($0)", "# } ?? ""
            return .text(#"[ { "cmd" : "\#(cmd)", "code" : 1, "error" : { \#(detail)"rspCode" : \#(rspCode) } } ]"#)
        }
    }

    /// Every request in order with the token it carried, e.g. "GetDevInfo tok-1".
    private(set) var requests: [String] = []
    private var scripted: [String: [Reply]] = [:]
    private var standing: [String: Reply] = [:]
    private var loginCount = 0
    private var commandsSeen: Set<String> = []
    private var issuedToken: String?
    private var motionTriggered = false

    func reset() {
        loginCount = 0
        commandsSeen = []
        issuedToken = nil
        motionTriggered = false
        requests = []
        scripted = [:]
        standing = [:]
    }

    func setMotion(triggered: Bool) { motionTriggered = triggered }

    /// The next requests for `cmd` get these replies, in order.
    func answer(_ cmd: String, with replies: Reply...) { scripted[cmd, default: []] += replies }
    /// Every request for `cmd` gets this reply; nil goes back to the normal one.
    func alwaysAnswer(_ cmd: String, with reply: Reply?) { standing[cmd] = reply }

    func snapshot() -> Snapshot {
        Snapshot(loginCount: loginCount, commandsSeen: commandsSeen, issuedToken: issuedToken)
    }

    /// Handle a single CGI request. A picture is a GET without a body.
    func respond(to body: Data?, token: String?) -> Reply {
        let cmd = body.map(Self.command) ?? "Snap"
        requests.append([cmd, token].compactMap(\.self).joined(separator: " "))
        if scripted[cmd]?.isEmpty == false { return scripted[cmd]!.removeFirst() }
        if let reply = standing[cmd] { return reply }
        return normalReply(to: cmd)
    }

    /// The body is the JSON array of one command.
    private static func command(in body: Data) -> String {
        // Decode the wrapping command array. We only inspect `cmd` —
        // the param payload is opaque for routing.
        struct Wrap: Decodable { let cmd: String }
        return (try? JSONDecoder().decode([Wrap].self, from: body))?.first?.cmd ?? "?"
    }

    private func normalReply(to cmd: String) -> Reply {
        commandsSeen.insert(cmd)

        switch cmd {
        case "Login":
            loginCount += 1
            let token = "tok-\(loginCount)"
            issuedToken = token
            return .login(token)

        case "GetDevInfo":
            return Reply(body: devInfoResponse())

        case "GetChannelstatus":
            return Reply(body: channelStatusResponse())

        case "GetMdState":
            return Reply(body: motionResponse(triggered: motionTriggered))

        case "Snap":
            return Reply(body: Self.jpeg)

        default:
            return .refused(cmd, -9, "not support")
        }
    }

    // MARK: response builders

    /// The start of a JPEG, which is all the app looks at.
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])

    private func devInfoResponse() -> Data {
        let json = """
        [{
          "cmd":"GetDevInfo","code":0,
          "value":{"DevInfo":{
            "name":"Hub","model":"Reolink Home Hub","type":"Hub",
            "hardVer":"IPC_RES1.0","firmVer":"v3.0.0.0",
            "serial":"E2E000000000","channelNum":1,
            "buildDay":"build 20251201","cfgVer":"v3.1.0.0","detail":"e2e",
            "diskNum":1,"wifi":1,"b485":0,"IOInputNum":0,"IOOutputNum":0,
            "audioNum":1,"pakSuffix":"pak","exactType":"NVR"
          }}
        }]
        """
        return Data(json.utf8)
    }

    private func channelStatusResponse() -> Data {
        let json = """
        [{
          "cmd":"GetChannelstatus","code":0,
          "value":{"count":1,"status":[
            {"channel":0,"name":"Front Door","online":1,"typeInfo":"Argus 4 Pro","sleep":0}
          ]}
        }]
        """
        return Data(json.utf8)
    }

    private func motionResponse(triggered: Bool) -> Data {
        let json = """
        [{
          "cmd":"GetMdState","code":0,
          "value":{"state":\(triggered ? 1 : 0),"channel":0}
        }]
        """
        return Data(json.utf8)
    }
}

// MARK: - URLProtocol stub

/// Routes every URLSession request that mentions `cgi-bin/api.cgi` into
/// the static `server` actor. The server is set per-test before each
/// run; tests that share a server must `await server.reset()` first.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var server: MockReolinkServer?
    /// For tests with several cameras. Any other host gets `server`.
    nonisolated(unsafe) static var serversByHost: [String: MockReolinkServer] = [:]

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path.contains("cgi-bin/api.cgi") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let server = request.url?.host().flatMap({ MockURLProtocol.serversByHost[$0] }) ?? MockURLProtocol.server else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let body = Self.readBody(from: request)
        let req = request
        let urlClient = client
        let token = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first { $0.name == "token" }?.value
        Task {
            let reply = await server.respond(to: body, token: token)
            if reply.status == 0 {
                urlClient?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            let url = req.url ?? URL(string: "http://mock/cgi-bin/api.cgi")!
            let response = HTTPURLResponse(
                url: url, statusCode: reply.status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            urlClient?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            urlClient?.urlProtocol(self, didLoad: reply.body)
            urlClient?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { /* nothing to cancel */ }

    static func readBody(from req: URLRequest) -> Data? {
        if let direct = req.httpBody { return direct }
        // URLSession converts bodies into a stream when you set
        // `httpBody`; drain it here.
        guard let stream = req.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufSize = 4096
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
        defer { buf.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buf, maxLength: bufSize)
            if read <= 0 { break }
            data.append(buf, count: read)
        }
        return data
    }
}
