import Testing
import Foundation
import Network
@testable import ReolinkStreaming

/// What the player does when a stream ends, either because the camera closes
/// it or because someone calls `stop()`. The camera is a small RTSP server on
/// 127.0.0.1 in this process. It waits at the step a test needs, so no test
/// depends on how fast something runs.
@MainActor
@Suite("Live player: how a stream ends", .timeLimit(.minutes(1)))
struct LiveVideoPlayerTests {

    @Test("A stream the camera closes ends in failed", arguments: [["main"], ["main", "sub"]])
    func cameraClosesTheStream(paths: [String]) async throws {
        let camera = try await FakeCamera.start { $0.isPlaying ? .close : .ok }
        defer { camera.stop() }
        let player = camera.player(paths)

        player.start()
        await player.task?.value

        #expect(camera.saw("PLAY", on: paths.count))
        guard case .failed(let text) = player.state else {
            Issue.record("Expected failed, got \(player.state)")
            return
        }
        for path in paths { #expect(text.contains("\(path): ")) }
    }

    @Test("The state is connecting while the next address is tried")
    func nextAddress() async throws {
        let camera = try await FakeCamera.start { request in
            if request.connection == 2 { return .wait }
            return request.isPlaying ? .close : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { camera.saw("OPTIONS", on: 2) || player.state == .stopped }
        try #require(camera.saw("PLAY", on: 1))
        try #require(player.state == .connecting)

        camera.release()
        try await until { player.state == .playing }
        player.stop()
    }

    @Test("stop() during play stays stopped and tries no other address")
    func stopDuringPlay() async throws {
        let camera = try await FakeCamera.start { _ in .ok }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { player.state == .playing }
        let session = player.task
        player.stop()
        #expect(player.state == .stopped)

        await session?.value
        #expect(player.state == .stopped)
        try await until { camera.saw("TEARDOWN", on: 1) }
        #expect(camera.connectionCount == 1)
    }

    @Test("stop() while connecting stays stopped and tries no other address", arguments: ["DESCRIBE", "PLAY"])
    func stopWhileConnecting(waitingFor method: String) async throws {
        let camera = try await FakeCamera.start { $0.method == method ? .wait : .ok }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { camera.saw(method, on: 1) }
        let session = player.task
        player.stop()
        camera.release()

        await session?.value
        #expect(player.state == .stopped)
        #expect(camera.connectionCount == 1)
    }

    @Test("stop() right after start() never connects")
    func stopBeforeConnecting() async throws {
        let camera = try await FakeCamera.start { _ in .ok }
        defer { camera.stop() }
        let player = camera.player(["main"])

        player.start()
        let session = player.task
        player.stop()

        await session?.value
        #expect(player.state == .stopped)
        #expect(camera.connectionCount == 0)
    }

    /// The old session is still closing its connection when the new one plays:
    /// first after it played, then between two addresses.
    @Test("The end of an old session leaves the new one alone", arguments: [true, false])
    func stopThenStart(oldSessionPlayed: Bool) async throws {
        let camera = try await FakeCamera.start { request in
            guard request.connection == 1 else { return .ok }
            if request.method == "TEARDOWN" { return .wait }
            return request.method == "DESCRIBE" && !oldSessionPlayed ? .notFound : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { oldSessionPlayed ? player.state == .playing : camera.saw("TEARDOWN", on: 1) }
        let oldSession = player.task
        player.stop()
        player.start()
        let newSession = player.task
        try await until { player.state == .playing && camera.saw("PLAY", on: 2) }

        camera.release()
        await oldSession?.value
        #expect(player.state == .playing)
        #expect(player.task == newSession)
        #expect(camera.connectionCount == 2)
        #expect(!camera.saw("TEARDOWN", on: 2))

        // The player still holds the new connection, so it can close it.
        player.stop()
        try await until { camera.saw("TEARDOWN", on: 2) }
        await newSession?.value
        #expect(player.state == .stopped)
        #expect(camera.connectionCount == 2)
    }

    @Test("The failure text never holds the user name or password")
    func failureTextHidesCredentials() async throws {
        // The last address is cut short, as in a long description.
        let description = """
            v=0\r
            o=admin 1 1 IN IP4 127.0.0.1\r
            s=p@ss-w0rd\r
            a=control:rtsp://admin:p%40ss-w0rd@127.0.0.1/main\r
            m=audio 0 RTP/AVP 0\r
            a=control:rtsp://admin:p%40ss
            """
        let camera = try await FakeCamera.start { $0.method == "DESCRIBE" ? .describe(description) : .ok }
        defer { camera.stop() }
        let player = LiveVideoPlayer(
            url: try #require(URL(string: "rtsp://admin:p%40ss-w0rd@127.0.0.1:\(camera.port)/main")),
            username: "admin", password: "p@ss-w0rd"
        )

        player.start()
        await player.task?.value

        guard case .failed(let text) = player.state else {
            Issue.record("Expected failed, got \(player.state)")
            return
        }
        #expect(text.hasPrefix("All streams failed:\nmain: Protocol error: No video track in SDP.\nlen="))
        #expect(text.contains("m=audio 0 RTP/AVP 0"))
        // The last one is "admin" in the hex dump of the reply.
        for secret in ["admin", "p@ss", "p%40ss", "61 64 6D 69 6E"] {
            #expect(!text.contains(secret))
        }
    }

    @Test("An address without a path is not shown")
    func failureTextHidesTheAddress() async throws {
        let camera = try await FakeCamera.start { $0.method == "DESCRIBE" ? .notFound : .ok }
        defer { camera.stop() }
        let player = LiveVideoPlayer(
            url: try #require(URL(string: "rtsp://admin:secret@127.0.0.1:\(camera.port)")),
            username: "admin", password: "secret"
        )

        player.start()
        await player.task?.value

        #expect(player.state == .failed("All streams failed:\n(no path): RTSP 404 Not Found"))
    }

    /// Waits for something the player or the camera is about to do. The
    /// suite's time limit ends the wait if it never happens.
    private func until(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(2)) }
    }
}

// MARK: - Fake camera

/// Speaks enough RTSP to start a stream, and sends no video. The test's script
/// picks the reply to each request.
private final class FakeCamera: @unchecked Sendable {

    struct Request {
        let connection: Int
        let method: String
        /// PLAY was already answered. The client sends its first keepalive as
        /// soon as its packet stream is open, so that is when to close it.
        let isPlaying: Bool
    }

    enum Reply {
        case ok
        case describe(String)
        case notFound
        /// `ok`, but only once the test calls `release()`.
        case wait
        case close
    }

    private static let video = """
        v=0\r
        m=video 0 RTP/AVP 96\r
        a=rtpmap:96 H264/90000\r
        a=control:track1\r\n
        """

    private let listener: NWListener
    private let script: @Sendable (Request) -> Reply
    /// Runs every callback, and guards everything below.
    private let queue = DispatchQueue(label: "FakeCamera")
    private var connections: [NWConnection] = []
    private var requests: [Request] = []
    private var waiting: [() -> Void] = []
    private var released = false

    static func start(script: @escaping @Sendable (Request) -> Reply) async throws -> FakeCamera {
        let camera = try FakeCamera(script: script)
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            camera.listener.stateUpdateHandler = { [listener = camera.listener] state in
                switch state {
                case .ready: ready.resume()
                case .failed(let error): ready.resume(throwing: error)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            camera.listener.start(queue: camera.queue)
        }
        return camera
    }

    private init(script: @escaping @Sendable (Request) -> Reply) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: parameters)
        self.script = script
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connections.append(connection)
            connection.start(queue: queue)
            read(from: connection, number: connections.count, buffer: Data())
        }
    }

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var connectionCount: Int { queue.sync { connections.count } }

    @MainActor
    func player(_ paths: [String]) -> LiveVideoPlayer {
        let urls = paths.compactMap { URL(string: "rtsp://127.0.0.1:\(port)/\($0)") }
        return LiveVideoPlayer(urls: urls, username: "admin", password: "secret")
    }

    func saw(_ method: String, on connection: Int) -> Bool {
        queue.sync { requests.contains { $0.method == method && $0.connection == connection } }
    }

    func release() {
        queue.sync {
            released = true
            waiting.forEach { $0() }
            waiting = []
        }
    }

    func stop() {
        listener.cancel()
        queue.sync { connections.forEach { $0.cancel() } }
    }

    private func read(from connection: NWConnection, number: Int, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer + (data ?? Data())
            while let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                answer(String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection, number: number)
                buffer = Data(buffer[end.upperBound...])
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                read(from: connection, number: number, buffer: buffer)
            }
        }
    }

    private func answer(_ text: String, on connection: NWConnection, number: Int) {
        let method = String(text.prefix { $0 != " " })
        let sequence = text.split(separator: "\r\n").first { $0.hasPrefix("CSeq:") } ?? ""
        let request = Request(
            connection: number, method: method,
            isPlaying: requests.contains { $0.method == "PLAY" && $0.connection == number }
        )
        requests.append(request)

        let send = { (status: String, body: String) in
            let reply = "RTSP/1.0 \(status)\r\n\(sequence)\r\nSession: 1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
        }
        let ok = { send("200 OK", method == "DESCRIBE" ? Self.video : "") }
        switch script(request) {
        case .ok: ok()
        case .describe(let body): send("200 OK", body)
        case .notFound: send("404 Not Found", "")
        case .wait: if released { ok() } else { waiting.append(ok) }
        case .close: connection.cancel()
        }
    }
}
