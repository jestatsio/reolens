import Testing
import Foundation
import Metal
import Network
import QuartzCore
import VideoToolbox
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
        let lines = paths.map { "\n\($0): Protocol error: the camera or hub closed the stream" }
        #expect(try await failure(of: player) == "All streams failed:" + lines.joined())
        #expect(camera.saw("PLAY", on: paths.count))
    }

    @Test("A PLAY answer that arrives along with the close is a failure")
    func closeWithPlayAnswer() async throws {
        let camera = try await FakeCamera.start { $0.method == "PLAY" ? .wait : .ok }
        defer { camera.stop() }
        let client = RTSPClient(configuration: .init(
            url: try #require(URL(string: "rtsp://127.0.0.1:\(camera.port)/main")), username: "admin", password: "secret"
        ))
        _ = try await client.connect()
        try await client.setupVideo()
        let play = Task { try await client.play() }
        try await until { camera.saw("PLAY", on: 1) }

        // Over loopback the two arrive apart, so hand them over as one read.
        await client.handleReceived(data: Data("RTSP/1.0 200 OK\r\n\r\n".utf8), isComplete: true, error: nil)

        await #expect(throws: RTSPError.self) { try await play.value }
    }

    @Test("The connection of the last address is closed when it fails")
    func lastConnectionCloses() async throws {
        let camera = try await FakeCamera.start { request in
            request.method == "DESCRIBE" ? .describe("v=0\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 JPEG/90000\r\n") : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["main"])

        player.start()
        let text = try await failure(of: player)
        #expect(camera.saw("PLAY", on: 1))
        try await until { camera.saw("TEARDOWN", on: 1) }
        #expect(player.state == .failed(text))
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

    @Test(
        "A dropped stream leaves no picture, and the next one shows its own",
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs a GPU to draw the video layer")
    )
    func pictureOnlyWhileLive() async throws {
        let camera = try await FakeCamera.start { request in
            if request.isPlaying { return .video }
            return request.connection == 2 ? .wait : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])
        let screen = try Screen(showing: player.displayLayer)

        player.start()
        try await until { player.currentSnapshot() != nil && screen.hasPicture }

        camera.drop()
        try await until { camera.saw("OPTIONS", on: 2) }
        #expect(player.state == .connecting)
        #expect(player.currentSnapshot() == nil)
        // The layer clears itself a moment after it is told to.
        try await until { !screen.hasPicture }

        camera.release()
        try await until { player.currentSnapshot() != nil && screen.hasPicture }
        camera.drop()
        _ = try await failure(of: player)
        #expect(player.currentSnapshot() == nil)
        try await until { !screen.hasPicture }
    }

    @Test("A frame the old decoder delivers late is not kept")
    func lateFrame() async throws {
        let player = LiveVideoPlayer(
            url: try #require(URL(string: "rtsp://127.0.0.1/main")), username: "admin", password: "secret"
        )
        let assembler = H264SampleBufferAssembler(initialSPS: TestPicture.sps, initialPPS: TestPicture.pps)
        _ = try assembler.ingest(nalType: 5, bytes: TestPicture.keyframe, rtpTimestamp: 0)
        player.enqueue(try #require(try assembler.flush()))
        // The frame is decoded and on its way to the main actor, which this
        // test holds until the first `await`.
        VTDecompressionSessionWaitForAsynchronousFrames(try #require(player.snapshotSession))

        player.stop()
        await Task { @MainActor in }.value

        #expect(player.latestPixelBuffer == nil)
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
            return request.method == "DESCRIBE" && !oldSessionPlayed ? .status("404 Not Found") : .ok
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

    /// The camera writes its address and credentials everywhere it can.
    @Test("The failure text holds nothing the camera wrote", arguments: [
        (
            FakeCamera.Reply.describe("v=0\r\ns=admin\r\nm=audio 0 RTP/AVP 0\r\nm=rtsp://admin:secret@127.0.0.1/ 0 RTP/AVP 1\r\n"),
            "Protocol error: No video track in SDP.\nlen=77 parsedMedia=[audio,other]"
        ),
        (
            .describe("v=0\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 admin:secret@127.0.0.1/90000\r\n"),
            "Error Domain=Reolens.LivePlayer Code=2 \"Unsupported codec\" UserInfo={NSLocalizedDescription=Unsupported codec}"
        ),
        (.status("404 rtsp://admin:secret@127.0.0.1/"), "RTSP 404")
    ])
    fileprivate func failureText(reply: FakeCamera.Reply, expected: String) async throws {
        let camera = try await FakeCamera.start { $0.method == "DESCRIBE" ? reply : .ok }
        defer { camera.stop() }
        let player = camera.player(["main"])

        player.start()
        #expect(try await failure(of: player) == "All streams failed:\nmain: \(expected)")
    }

    @Test("An address without a path is not shown")
    func failureTextHidesTheAddress() async throws {
        let camera = try await FakeCamera.start { $0.method == "DESCRIBE" ? .status("404 Not Found") : .ok }
        defer { camera.stop() }
        let player = LiveVideoPlayer(
            url: try #require(URL(string: "rtsp://admin:secret@127.0.0.1:\(camera.port)")),
            username: "admin", password: "secret"
        )

        player.start()
        #expect(try await failure(of: player) == "All streams failed:\n(no path): RTSP 404")
    }

    /// Waits for something the player or the camera is about to do. The
    /// suite's time limit ends the wait if it never happens.
    private func until(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(2)) }
    }

    /// Waits for the player to give up, and returns the text it shows.
    private func failure(of player: LiveVideoPlayer) async throws -> String {
        while true {
            if case .failed(let text) = player.state { return text }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

// MARK: - Screen

/// Draws a video layer off screen. The layer's own `isReadyForDisplay` can stay
/// true after its picture is gone.
@MainActor
private final class Screen {
    private let texture: any MTLTexture
    private let renderer: CARenderer

    init(showing layer: CALayer) throws {
        let size = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        size.usage = .renderTarget
        size.storageMode = .shared
        texture = try #require(MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: size))
        renderer = CARenderer(mtlTexture: texture)
        layer.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        renderer.layer = layer
        renderer.bounds = layer.frame
    }

    /// The test picture is gray, and the layer's background is black or clear.
    var hasPicture: Bool {
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        var center: [UInt8] = [0, 0, 0, 0]
        texture.getBytes(&center, bytesPerRow: 256, from: MTLRegionMake2D(32, 32, 1, 1), mipmapLevel: 0)
        return center[0] > 0
    }
}

// MARK: - Fake camera

/// One gray 64×64 picture, encoded as H.264.
private enum TestPicture {
    static let spsText = "J0IAC6sWGG8CDCKA"
    static let ppsText = "KM48gA=="
    static let sps = Data(base64Encoded: spsText) ?? Data()
    static let pps = Data(base64Encoded: ppsText) ?? Data()
    static let keyframe = Data(base64Encoded: "JbggHkxW+++4Mr7777776gzrrrqDKuuuuuuuoM6666gyrrrrrrrqDOuuuoMq6666666666666666666666666666668=") ?? Data()
}

/// Speaks enough RTSP to start a stream. The test's script picks the reply to
/// each request.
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
        case status(String)
        /// `ok`, then the same picture until the connection closes.
        case video
        /// `ok`, but only once the test calls `release()`.
        case wait
        case close
    }

    private static let description = """
        v=0\r
        m=video 0 RTP/AVP 96\r
        a=rtpmap:96 H264/90000\r
        a=fmtp:96 sprop-parameter-sets=\(TestPicture.spsText),\(TestPicture.ppsText)\r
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
        let urls = paths.compactMap { URL(string: "rtsp://admin:secret@127.0.0.1:\(port)/\($0)") }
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

    /// Closes every open connection, as a camera or hub does.
    func drop() {
        queue.sync { connections.forEach { $0.cancel() } }
    }

    func stop() {
        listener.cancel()
        drop()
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
        let ok = { send("200 OK", method == "DESCRIBE" ? Self.description : "") }
        switch script(request) {
        case .ok: ok()
        case .describe(let body): send("200 OK", body)
        case .status(let status): send(status, "")
        case .video:
            ok()
            sendPicture(on: connection, time: 0)
        case .wait: if released { ok() } else { waiting.append(ok) }
        case .close: connection.cancel()
        }
    }

    private func sendPicture(on connection: NWConnection, time: UInt32) {
        let clock = withUnsafeBytes(of: time.bigEndian) { Data($0) }
        let packet = Data([0x80, 96, 0, 0]) + clock + Data(count: 4) + TestPicture.keyframe
        let frame = Data([0x24, 0, 0, UInt8(packet.count)]) + packet
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return }
            queue.asyncAfter(deadline: .now() + .milliseconds(5)) {
                self.sendPicture(on: connection, time: time + 450)
            }
        })
    }
}
