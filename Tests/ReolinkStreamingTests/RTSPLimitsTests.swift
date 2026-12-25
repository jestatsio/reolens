import Foundation
import Network
import Testing
@testable import ReolinkStreaming

/// Answers no camera gives. The camera is a listener on 127.0.0.1.
@Suite("Strange RTSP answers")
struct RTSPLimitsTests {

    @Test("A session time no camera would set doesn't end the app", arguments: ["inf", "nan", "1e300", "-1", "0"])
    func strangeSessionTime(time: String) async throws {
        let camera = try await TinyCamera.start(session: "1;timeout=\(time)")
        defer { camera.stop() }
        let client = camera.client()
        _ = try await client.connect()
        try await client.setupVideo()
        #expect(await (3...3600).contains(client.sessionTimeoutSeconds))
        _ = try await client.play()
        await client.close()
    }

    @Test("An answer without an end closes the connection", .timeLimit(.minutes(1)))
    func endlessAnswer() async throws {
        let camera = try await TinyCamera.start(session: nil)
        defer { camera.stop() }
        let client = camera.client()
        let connecting = Task { try await client.connect() }
        while !Task.isCancelled, await client.pendingResponse == nil { await Task.yield() }
        await client.handleReceived(data: Data(count: 2 * RTSPMessageParser.maxBody + 1), isComplete: false, error: nil)
        let error = await #expect(throws: RTSPError.self) { try await connecting.value }
        guard case .connectionFailed = error else {
            Issue.record("Ended with \(String(describing: error))")
            return
        }
    }
}

/// Answers every request with the same description and session.
private final class TinyCamera: @unchecked Sendable {
    private let listener: NWListener
    /// nil: it never answers.
    private let session: String?
    /// Runs every callback, and guards `connections`.
    private let queue = DispatchQueue(label: "TinyCamera")
    private var connections: [NWConnection] = []

    static func start(session: String?) async throws -> TinyCamera {
        let camera = try TinyCamera(session: session)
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

    private init(session: String?) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: parameters)
        self.session = session
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connections.append(connection)
            connection.start(queue: queue)
            read(from: connection, buffer: Data())
        }
    }

    func client() -> RTSPClient {
        RTSPClient(configuration: .init(
            url: URL(string: "rtsp://127.0.0.1:\(listener.port?.rawValue ?? 0)/main")!, username: "admin", password: "secret"
        ))
    }

    func stop() {
        listener.cancel()
        queue.sync { connections.forEach { $0.cancel() } }
    }

    private func read(from connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer + (data ?? Data())
            while let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                answer(on: connection)
                buffer = Data(buffer[end.upperBound...])
            }
            guard !isComplete, error == nil else { return }
            read(from: connection, buffer: buffer)
        }
    }

    private func answer(on connection: NWConnection) {
        guard let session else { return }
        let body = "v=0\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 H264/90000\r\na=control:track1\r\n"
        let text = "RTSP/1.0 200 OK\r\nSession: \(session)\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }
}
