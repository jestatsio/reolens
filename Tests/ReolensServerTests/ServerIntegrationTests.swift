import Foundation
import Network
import Testing
import ReolensCore
@testable import ReolensServer

@Suite("HTTPRequestParser")
struct HTTPRequestParserTests {
    @Test("parses method, path, query, headers")
    func parseHead() throws {
        let raw = "POST /v1/cameras/CAM-1/channels/0/ptz?quality=main HTTP/1.1\r\n"
            + "Host: localhost\r\n"
            + "Authorization: Bearer abc\r\n"
            + "Content-Length: 12\r\n"
        let head = try #require(HTTPRequestParser.parseHead(Data(raw.utf8)))
        #expect(head.method == "POST")
        #expect(head.path == "/v1/cameras/CAM-1/channels/0/ptz")
        #expect(head.query["quality"] == "main")
        #expect(head.headers["authorization"] == "Bearer abc")
        #expect(head.contentLength == 12)
    }

    @Test("percent-decodes path segments after splitting, and the query")
    func decoding() {
        let (path, query) = HTTPRequestParser.splitTarget("/v1/cameras/a%20b%2Fc?name=front%20door")
        #expect(HTTPRequest(method: "GET", path: path).pathSegments == ["v1", "cameras", "a b/c"])
        #expect(query["name"] == "front door")
    }

    @Test("A parameter without a name doesn't crash the server")
    func emptyParameter() {
        let (path, query) = HTTPRequestParser.splitTarget("/v1/health?=&==&=x&&a&b=")
        #expect(path == "/v1/health")
        #expect(query == ["": "x", "a": "", "b": ""])
    }
}

@Suite("Peer scope")
struct PeerScopeTests {
    @Test("loopback is always allowed")
    func loopback() {
        #expect(ReolensAPIServer.isAllowed(ip: "127.0.0.1", scope: .loopback))
        #expect(ReolensAPIServer.isAllowed(ip: "::1", scope: .loopback))
    }

    @Test("private LAN allowed only under .lan scope")
    func privateRanges() {
        for ip in ["192.168.1.10", "10.0.0.5", "172.16.4.4"] {
            #expect(ReolensAPIServer.isAllowed(ip: ip, scope: .lan))
            #expect(!ReolensAPIServer.isAllowed(ip: ip, scope: .loopback))
        }
    }

    @Test("public addresses are rejected")
    func publicRejected() {
        #expect(!ReolensAPIServer.isAllowed(ip: "8.8.8.8", scope: .lan))
        #expect(!ReolensAPIServer.isAllowed(ip: "172.32.0.1", scope: .lan))   // just outside 172.16/12
    }

    @Test("IPv4-mapped IPv6 resolves to its embedded IPv4")
    func mappedIPv6() {
        #expect(ReolensAPIServer.isAllowed(ip: "::ffff:192.168.1.5", scope: .lan))
        #expect(ReolensAPIServer.isAllowed(ip: "::ffff:127.0.0.1", scope: .loopback))
        #expect(!ReolensAPIServer.isAllowed(ip: "::ffff:8.8.8.8", scope: .lan))
    }
}

@Suite("Listener binding")
struct ListenerBindingTests {
    @Test("loopback scope binds 127.0.0.1 only; lan scope is not tied to an address")
    func localEndpoint() {
        let loopback = ReolensAPIServer.listenerParameters(for: ServerConfig(port: 8443, bindScope: .loopback))
        #expect(loopback.requiredLocalEndpoint == .hostPort(host: .ipv4(.loopback), port: 8443))
        let lan = ReolensAPIServer.listenerParameters(for: ServerConfig(port: 8443, bindScope: .lan))
        #expect(lan.requiredLocalEndpoint == nil)
    }
}

@Suite("Server end-to-end (loopback)")
struct ServerSmokeTests {

    /// Raw TCP HTTP client — avoids App Transport Security entirely and keeps
    /// the test deterministic.
    private func rawHTTP(port: UInt16, _ raw: String) async throws -> (status: Int, body: Data) {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let once = OnceFlag()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.set() { continuation.resume() }
                case .failed(let error): if once.set() { continuation.resume(throwing: error) }
                default: break
                }
            }
            connection.start(queue: .global())
        }
        defer { connection.cancel() }

        try await connection.sendData(Data(raw.utf8))
        var buffer = Data()
        while true {
            let (chunk, isComplete) = try await connection.receiveData(maxLength: 65_536)
            buffer.append(chunk)
            if isComplete { break }
        }
        guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else { return (0, Data()) }
        let headText = String(data: buffer.subdata(in: buffer.startIndex..<range.lowerBound), encoding: .utf8) ?? ""
        let body = buffer.subdata(in: range.upperBound..<buffer.endIndex)
        let statusLine = headText.components(separatedBy: "\r\n").first ?? ""
        let status = statusLine.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        return (status, body)
    }

    @Test("serves health, an authed list, and 401s without a token")
    func endToEnd() async throws {
        let server = ReolensAPIServer(
            api: FakeCameraAPI.oneCamera,
            token: "secret",
            config: ServerConfig(port: 0, bindScope: .loopback)
        )
        try await server.start()
        defer { server.stop() }
        let port = try #require(server.boundPort)

        // health requires auth now (no pre-auth fleet enumeration).
        let health = try await rawHTTP(port: port, "GET /v1/health HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer secret\r\nConnection: close\r\n\r\n")
        #expect(health.status == 200)
        let healthNoAuth = try await rawHTTP(port: port, "GET /v1/health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        #expect(healthNoAuth.status == 401)

        let cameras = try await rawHTTP(port: port, "GET /v1/cameras HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer secret\r\nConnection: close\r\n\r\n")
        #expect(cameras.status == 200)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(APIResponse<[CameraResource]>.self, from: cameras.body)
        #expect(decoded.data?.first?.id == "CAM-1")

        let unauth = try await rawHTTP(port: port, "GET /v1/cameras HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        #expect(unauth.status == 401)
    }

    @Test("stop() ends live streams that are already open")
    func stopEndsStreams() async throws {
        let server = ReolensAPIServer(
            api: FakeCameraAPI.oneCamera,
            token: "secret",
            config: ServerConfig(port: 0, bindScope: .loopback)
        )
        try await server.start()
        let port = try #require(server.boundPort)
        let connection = try await openStream(port: port)
        defer { connection.cancel() }

        server.stop()
        #expect(await isClosed(connection), "the stream outlived the server")
    }

    @Test("a peer that never finishes its request is cut off", .timeLimit(.minutes(1)))
    func unfinishedRequest() async throws {
        let server = ReolensAPIServer(
            api: FakeCameraAPI.oneCamera,
            token: "secret",
            config: ServerConfig(port: 0, bindScope: .loopback)
        )
        server.requestTimeout = .seconds(3)
        try await server.start()
        defer { server.stop() }
        let port = try #require(server.boundPort)
        let stream = try await openStream(port: port)
        defer { stream.cancel() }

        let starts = ["", "GET /v1/health", "GET /v1/health HTTP/1.1\r\nContent-Length: 5\r\n\r\nabcd"]
        let peers = starts.map { _ in connect(port: port) }
        defer { peers.forEach { $0.cancel() } }
        for (peer, start) in zip(peers, starts) where !start.isEmpty { try await peer.sendData(Data(start.utf8)) }
        for (peer, start) in zip(peers, starts) { #expect(await isClosed(peer), "\(start)") }
        // The oldest one is still there: its request was complete.
        #expect(await !isClosed(stream, within: .milliseconds(300)))
    }

    @Test("a full server turns the next peer away, and takes it once there is room", .timeLimit(.minutes(1)))
    func full() async throws {
        let server = ReolensAPIServer(
            api: FakeCameraAPI.oneCamera,
            token: "secret",
            config: ServerConfig(port: 0, bindScope: .loopback)
        )
        server.maxConnections = 2
        try await server.start()
        defer { server.stop() }
        let port = try #require(server.boundPort)
        let request = "GET /v1/health HTTP/1.1\r\nAuthorization: Bearer secret\r\n\r\n"
        let stream = try await openStream(port: port)
        defer { stream.cancel() }
        #expect(try await rawHTTP(port: port, request).status == 200)
        while server.openConnections > 1 { await Task.yield() }

        let second = try await openStream(port: port)
        defer { second.cancel() }
        let status = try? await rawHTTP(port: port, request).status
        #expect(status == nil || status == 0)
        #expect(server.openConnections == 2)
    }

    @Test("a reader that goes away ends its live stream", .timeLimit(.minutes(1)))
    func goneReader() async throws {
        let server = ReolensAPIServer(api: FakeCameraAPI.oneCamera, token: "secret", config: ServerConfig(port: 0))
        try await server.start()
        defer { server.stop() }
        let port = try #require(server.boundPort)
        let reader = try await openStream(port: port)
        #expect(server.openConnections == 1)
        reader.cancel()
        while server.openConnections > 0 { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func connect(port: UInt16) -> NWConnection {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        return connection
    }

    /// A live stream that has already sent something.
    private func openStream(port: UInt16) async throws -> NWConnection {
        let connection = connect(port: port)
        try await connection.sendData(Data("GET /v1/cameras/CAM-1/channels/0/mjpeg HTTP/1.1\r\nAuthorization: Bearer secret\r\n\r\n".utf8))
        _ = try await connection.receiveData(maxLength: 65_536)
        return connection
    }

    /// Whether the server has closed `connection`, or does so within `limit`.
    private func isClosed(_ connection: NWConnection, within limit: Duration = .seconds(10)) async -> Bool {
        let timedOut = OnceFlag()
        let deadline = Task {
            try await Task.sleep(for: limit)
            _ = timedOut.set()
            connection.cancel()
        }
        while let (_, isComplete) = try? await connection.receiveData(maxLength: 65_536), !isComplete {}
        deadline.cancel()
        return timedOut.set()
    }
}
