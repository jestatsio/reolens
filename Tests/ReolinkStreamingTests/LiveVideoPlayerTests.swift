import Testing
import Foundation
import Metal
import Network
import QuartzCore
import ReolinkAPI
import Synchronization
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
        #expect(try await failure(of: player) == "The connection to the camera broke off.")
        #expect(camera.saw("PLAY", on: paths.count))
    }

    @Test("A camera that closes instead of answering PLAY has ended the stream itself")
    func closeInsteadOfPlayAnswer() async throws {
        let camera = try await FakeCamera.start { $0.method == "PLAY" ? .close : .ok }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        #expect(try await failure(of: player) == "The connection to the camera broke off.")
        #expect(camera.saw("PLAY", on: 2))
    }

    @Test("A PLAY answer that arrives along with the close is a failure")
    func closeWithPlayAnswer() async throws {
        let camera = try await FakeCamera.start { $0.method == "PLAY" ? .wait : .ok }
        defer { camera.stop() }
        let client = camera.client()
        _ = try await client.connect()
        try await client.setupVideo()
        let play = Task { try await client.play() }
        try await until { camera.saw("PLAY", on: 1) }

        // Over loopback the two arrive apart, so hand them over as one read.
        await client.handleReceived(data: Data("RTSP/1.0 200 OK\r\n\r\n".utf8), isComplete: true, error: nil)

        let error = await #expect(throws: RTSPError.self) { try await play.value }
        #expect(error?.description == "The connection to the camera broke off.")
    }

    @Test("A close before the wait for the answer ends that wait, and keeps an answer that came first")
    func closeBeforeWaiting() async throws {
        for answer in [nil, "RTSP/1.0 404 Not Found\r\n\r\n"] {
            let client = RTSPClient(configuration: .init(
                url: try #require(URL(string: "rtsp://127.0.0.1:1/main")), username: "admin", password: "secret"
            ))
            await client.handleReceived(data: answer.map { Data($0.utf8) }, isComplete: true, error: nil)
            let result = await Task { try await client.awaitResponse() }.result

            switch result {
            case .success(let response): #expect(answer != nil && response.statusCode == 404)
            // The code of a close, not the one of a timeout.
            case .failure(let error): #expect(answer == nil && ConnectErrorDetail.codes(for: error) == "RTSP 1 caused by Network.NWError 54")
            }
        }
    }

    /// Both can arrive before the client waits for the answer.
    @Test("A picture that arrives along with the PLAY answer is kept", arguments: [false, true])
    func pictureWithPlayAnswer(early: Bool) async throws {
        let camera = try await FakeCamera.start { request in
            request.method == "PLAY" && !early ? .okWithFrame(TestPicture.keyframe) : request.isPlaying ? .wait : .ok
        }
        defer { camera.stop() }
        let client = camera.client()
        _ = try await client.connect()
        try await client.setupVideo()
        if early {
            let answer = Data("RTSP/1.0 200 OK\r\n\r\n".utf8) + FakeCamera.packet(TestPicture.keyframe, time: 0)
            await client.handleReceived(data: answer, isComplete: false, error: nil)
        }

        let stream = try await client.play()
        await client.close()

        var packets = 0
        for await case .rtp in stream { packets += 1 }
        #expect(packets == 1)
    }

    @Test("A session time no camera would set doesn't end the app", arguments: ["inf", "nan", "1e300", "-1", "0"])
    func strangeSessionTime(time: String) async throws {
        let camera = try await FakeCamera.start {
            $0.method == "SETUP" ? .status("200 OK\r\nSession: 1;timeout=\(time)") : .ok
        }
        defer { camera.stop() }
        let client = camera.client()
        _ = try await client.connect()
        try await client.setupVideo()
        #expect(await (3...3600).contains(client.sessionTimeoutSeconds))
        _ = try await client.play()
        await client.close()
    }

    @Test("An answer without an end closes the connection")
    func endlessAnswer() async throws {
        let client = RTSPClient(configuration: .init(
            url: try #require(URL(string: "rtsp://127.0.0.1:1/main")), username: "admin", password: "secret"
        ))
        await client.handleReceived(data: Data(count: 2 * RTSPMessageParser.maxBody + 1), isComplete: false, error: nil)
        let error = try #require(await #expect(throws: RTSPError.self) { try await client.awaitResponse() })
        #expect(ConnectErrorDetail.codes(for: error) == "RTSP 1 caused by Network.NWError 40")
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
            if request.isPlaying { return request.connection == 2 ? .video : .close }
            return request.connection == 2 ? .wait : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { camera.saw("OPTIONS", on: 2) || player.state == .stopped }
        try #require(camera.saw("PLAY", on: 1))
        try #require(player.state == .connecting)

        camera.release()
        try await until { player.enqueuedSampleCount > 0 }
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
        try await until { player.state == .playing }

        camera.drop()
        try await until { camera.saw("OPTIONS", on: 2) }
        #expect(player.state == .connecting)
        #expect(player.currentSnapshot() == nil)
        // The layer clears itself a moment after it is told to.
        try await until { !screen.hasPicture }

        camera.release()
        try await until { player.currentSnapshot() != nil && screen.hasPicture }
        player.stop()
        #expect(player.currentSnapshot() == nil)
        try await until { !screen.hasPicture }
    }

    /// The camera refuses twice more while it starts. The second address would
    /// answer, but this camera has shown that it knows the first.
    @Test(
        "A camera that has played gets time to come back, at the address that worked",
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs a GPU to show a picture"),
        arguments: [["1"], ["1", "2"]]
    )
    func shortBreak(paths: [String]) async throws {
        let camera = try await FakeCamera.start { request in
            [2, 3].contains(request.connection) ? .close : request.isPlaying ? .video : .ok
        }
        defer { camera.stop() }
        let player = camera.player(paths)
        let pauses = skipPauses(of: player)
        let turns = Mutex(0)
        player.waitForTurn = { turns.withLock { $0 += 1 } }

        player.start()
        try await until { player.state == .playing }
        #expect(turns.withLock { $0 } == 0)
        camera.drop()
        try await until {
            player.state == .playing ? camera.connectionCount == 4 : player.state != .connecting
        }
        #expect(player.state == .playing)
        #expect(camera.paths == ["1"])
        #expect(turns.withLock { $0 } == 3)
        // At once, then after 5 and 10 seconds. The time that a try took is
        // part of its pause.
        let waited = pauses.all.withLock { $0 }
        #expect(waited.count == 2)
        #expect(zip(waited, [5, 10]).allSatisfy { (.seconds($1 - 3) ..< .seconds($1)).contains($0) })
        player.stop()
    }

    /// The other address is tried only if the camera is there and lacks a stream.
    @Test(
        "A camera that doesn't come back gets five tries",
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs a GPU to show a picture"),
        arguments: [
            ("OPTIONS", 5, ["1"], "The camera didn't answer. It may be off, or RTSP may be off in its port settings."),
            ("PLAY", 6, ["1", "2"], "The connection to the camera broke off.")
        ]
    )
    func longBreak(closesAt method: String, tries: Int, paths: [String], text: String) async throws {
        let camera = try await FakeCamera.start { request in
            if request.connection > 1 { return request.method == method ? .close : .ok }
            return request.isPlaying ? .video : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2"])
        let pauses = skipPauses(of: player)

        player.start()
        try await until { player.state == .playing }
        camera.drop()
        #expect(try await failure(of: player) == text)
        #expect(pauses.all.withLock { $0.count } == 4)
        #expect(camera.connectionCount == 1 + tries)
        #expect(camera.paths == paths)
    }

    @Test(
        "stop() during a pause ends the session, and leaves a new one alone",
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs a GPU to show a picture")
    )
    func stopDuringPause() async throws {
        let camera = try await FakeCamera.start { request in
            request.connection == 2 ? .close : request.isPlaying ? .video : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["1"])
        let isPausing = Mutex(false)
        player.sleep = { duration in
            if duration != .seconds(1) { isPausing.withLock { $0 = true } }
            // Longer than the suite may take, unless it is canceled.
            try await Task.sleep(for: duration == .seconds(1) ? duration : .seconds(600))
        }

        player.start()
        try await until { player.state == .playing }
        camera.drop()
        try await until { isPausing.withLock { $0 } }
        let old = player.task
        player.stop()
        player.start()
        await old?.value
        try await until { player.state == .playing }
        #expect(camera.connectionCount == 3)
        player.stop()
    }

    /// A full hub can drop each new stream after a moment.
    @Test(
        "Only a connection that lasted earns new tries",
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs a GPU to show a picture"),
        arguments: [true, false]
    )
    func manyBreaks(lasts: Bool) async throws {
        let camera = try await FakeCamera.start { $0.isPlaying ? .video : .ok }
        defer { camera.stop() }
        let player = camera.player(["1"])
        _ = skipPauses(of: player)
        player.goodAfter = lasts ? .zero : .seconds(3600)

        player.start()
        // The first picture and five tries.
        for connection in 1...6 {
            try await until { player.state == .playing && camera.connectionCount == connection }
            camera.drop()
        }
        if lasts {
            try await until { player.state == .playing && camera.connectionCount == 7 }
            player.stop()
        } else {
            #expect(try await failure(of: player) == "The connection to the camera broke off.")
            #expect(camera.connectionCount == 6)
        }
    }

    /// The camera accepted the old password a moment ago, so one close or
    /// silence can have another cause. The silent camera takes the client's
    /// eight seconds twice.
    @Test(
        "A password that changes while the video plays is sent at most twice more",
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs a GPU to show a picture"),
        arguments: [
            (FakeCamera.Reply.status(FakeCamera.challenge(nonce: "2")), 1, "Authentication failed"),
            (.status("403 Forbidden"), 1, "Authentication failed"),
            (.close, 2, "The camera closed the connection while signing in."),
            (.wait, 2, "The camera didn't answer while signing in.")
        ]
    )
    fileprivate func passwordChanges(refusal: FakeCamera.Reply, logins: Int, text: String) async throws {
        let camera = try await FakeCamera.start { request in
            if request.isPlaying { return .video }
            if request.method == "OPTIONS" { return .ok }
            if request.login == nil { return .status(FakeCamera.challenge()) }
            return request.connection == 1 ? .ok : refusal
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2", "3", "4", "5", "6"])
        _ = skipPauses(of: player)

        player.start()
        try await until { player.state == .playing }
        let before = camera.logins.count
        camera.drop()
        #expect(try await failure(of: player) == text)
        await player.task?.value
        #expect(camera.logins.dropFirst(before) == Array(repeating: "DESCRIBE", count: logins)[...])
    }

    @Test(
        "After a picture, the text is about what came later",
        .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs a GPU to show a picture")
    )
    func reasonAfterPicture() async throws {
        let camera = try await FakeCamera.start { request in
            switch request.connection {
            case 1: .status("453 Busy")
            case 2: request.isPlaying ? .video : .ok
            default: request.method == "PLAY" ? .close : .ok
            }
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2"])
        _ = skipPauses(of: player)

        player.start()
        try await until { player.state == .playing }
        camera.drop()
        #expect(try await failure(of: player) == "The connection to the camera broke off.")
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

    @Test("Without snapshots, no frame is decoded for one")
    func noSnapshots() throws {
        let player = LiveVideoPlayer(
            url: try #require(URL(string: "rtsp://127.0.0.1/main")), username: "admin", password: "secret"
        )
        player.keepsSnapshots = false
        let assembler = H264SampleBufferAssembler(initialSPS: TestPicture.sps, initialPPS: TestPicture.pps)
        _ = try assembler.ingest(nalType: 5, bytes: TestPicture.keyframe, rtpTimestamp: 0)
        player.enqueue(try #require(try assembler.flush()))

        #expect(player.enqueuedSampleCount == 1)
        #expect(player.snapshotSession == nil)
    }

    @Test("stop() during play stays stopped and tries no other address")
    func stopDuringPlay() async throws {
        let camera = try await FakeCamera.start { $0.isPlaying ? .video : .ok }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { player.enqueuedSampleCount > 0 }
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
            if request.connection == 1, request.method == "TEARDOWN" { return .wait }
            if request.isPlaying { return .video }
            guard request.connection == 1 else { return .ok }
            return request.method == "DESCRIBE" && !oldSessionPlayed ? .status("404 Not Found") : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { oldSessionPlayed ? player.enqueuedSampleCount > 0 : camera.saw("TEARDOWN", on: 1) }
        let oldSession = player.task
        player.stop()
        player.start()
        let newSession = player.task
        try await until { camera.saw("PLAY", on: 2) }

        camera.release()
        await oldSession?.value
        // Without a GPU there is no picture to go from one to the other.
        #expect([.connecting, .playing].contains(player.state))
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

    // MARK: Why it fails

    @Test("A refused password is tried once, at one of six addresses", arguments: [
        (FakeCamera.challenge(), ["DESCRIBE"]),
        // A new nonce comes with every refusal, so it means nothing.
        (FakeCamera.challenge(nonce: "2"), ["DESCRIBE"]),
        ("403 Forbidden", ["DESCRIBE"]),
        (FakeCamera.challenge(nonce: "2", stale: true), ["DESCRIBE", "DESCRIBE"]),
        (FakeCamera.challenge(realm: "new"), ["DESCRIBE", "DESCRIBE"])
    ])
    func refusedPassword(refusal: String, logins: [String]) async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            return .status(request.login == nil ? FakeCamera.challenge() : refusal)
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2", "3", "4", "5", "6"])

        player.start()
        #expect(try await failure(of: player) == "Authentication failed")
        #expect(player.state.isPasswordRefused)
        await player.task?.value
        #expect(camera.logins == logins)
        #expect(camera.connectionCount == 1)
    }

    /// What a camera may do with a wrong password instead of a 401.
    @Test("A camera that closes when it gets the login isn't asked again")
    func closeAtLogin() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            return request.login == nil ? .status(FakeCamera.challenge()) : .close
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2", "3", "4", "5", "6"])

        player.start()
        #expect(try await failure(of: player) == "The camera closed the connection while signing in.")
        #expect(player.state.isPasswordRefused)
        await player.task?.value
        #expect(camera.logins == ["DESCRIBE"])
        #expect(camera.connectionCount == 1)
    }

    /// Takes the client's eight seconds.
    @Test("A camera that is silent when it gets the login isn't asked again")
    func silentAtLogin() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            return request.login == nil ? .status(FakeCamera.challenge()) : .wait
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2", "3", "4", "5", "6"])

        let began = ContinuousClock.now
        player.start()
        #expect(try await failure(of: player) == "The camera didn't answer while signing in.")
        #expect(.now - began < .seconds(15))
        #expect(player.state.isLoginUnanswered)
        #expect(!player.state.isPasswordRefused)
        await player.task?.value
        #expect(camera.logins == ["DESCRIBE"])
        #expect(!camera.saw("TEARDOWN", on: 1))
        #expect(camera.connectionCount == 1)
    }

    /// Takes the client's eight seconds.
    @Test("Once the camera has accepted the password, its silence is an ordinary one")
    func silentAtLaterLogin() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            if request.login == nil { return .status(FakeCamera.challenge()) }
            if request.connection == 2 { return .wait }
            return request.method == "SETUP" ? .status("404 Not Found") : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2", "3"])

        player.start()
        #expect(try await failure(of: player) == Self.noAnswerText)
        #expect(!player.state.isLoginUnanswered)
        #expect(camera.connectionCount == 2)
    }

    @Test("A 403 after the camera has accepted the password is about this stream")
    func forbiddenStream() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            if request.login == nil { return .status(FakeCamera.challenge()) }
            return request.method == "SETUP" ? .status("403 Forbidden") : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2"])

        player.start()
        #expect(try await failure(of: player) == "The camera reported a problem (error 403).")
        #expect(!player.state.isPasswordRefused)
        #expect(camera.connectionCount == 2)
    }

    /// Closes at every login after the first connection. That one needs no
    /// login and lacks the stream, or accepts the login and drops the stream.
    @Test("Only this start's accepted login makes a later close an ordinary drop", arguments: [true, false])
    func closeAtLaterLogin(startsAgain: Bool) async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS", !request.isPlaying { return .ok }
            if request.connection == 1, !startsAgain { return request.method == "SETUP" ? .status("404 Not Found") : .ok }
            if request.login == nil { return .status(FakeCamera.challenge()) }
            return request.connection == 1 && !request.isPlaying ? .ok : .close
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2", "3"])

        player.start()
        if startsAgain {
            // One drop is excused, the next one isn't.
            #expect(try await failure(of: player) == "The camera closed the connection while signing in.")
            #expect(camera.connectionCount == 3)
            player.stop()
            player.start()
        }
        #expect(try await failure(of: player) == "The camera closed the connection while signing in.")
        #expect(camera.connectionCount == (startsAgain ? 4 : 2))
    }

    @Test("Once the camera has accepted the password, one close is an ordinary drop")
    func closeAfterLogin() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            if request.login == nil { return .status(FakeCamera.challenge()) }
            // The second connection already closes at the login.
            return request.method == "DESCRIBE" && request.connection == 1 ? .ok : .close
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2", "3", "4"])

        player.start()
        #expect(try await failure(of: player) == "The camera closed the connection while signing in.")
        #expect(player.state.isPasswordRefused)
        #expect(camera.logins == ["DESCRIBE", "SETUP", "DESCRIBE", "DESCRIBE"])
        #expect(camera.connectionCount == 3)
    }

    @Test("A login accepted for the first request counts for the next one")
    func closeAfterOptions() async throws {
        let camera = try await FakeCamera.start { request in
            if request.login == nil { return .status(FakeCamera.challenge()) }
            return request.method == "DESCRIBE" ? .close : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2"])

        player.start()
        #expect(try await failure(of: player) == "The connection to the camera broke off.")
        #expect(camera.logins == ["OPTIONS", "DESCRIBE", "OPTIONS", "DESCRIBE"])
        #expect(camera.connectionCount == 2)
    }

    @Test("A network that breaks during the login says nothing about the password", arguments: [
        (nil, "The camera closed the connection while signing in."),
        (.posix(.ECONNRESET), "The camera closed the connection while signing in."),
        (.posix(.ENETDOWN), "The connection to the camera broke off."),
        (.posix(.ECONNABORTED), "The connection to the camera broke off.")
    ] as [(NWError?, String)])
    func networkBreaksAtLogin(error: NWError?, text: String) async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            return request.login == nil ? .status(FakeCamera.challenge()) : .wait
        }
        defer { camera.stop() }
        let client = camera.client()
        let connect = Task { try await client.connect() }
        try await until { camera.logins == ["DESCRIBE"] }

        await client.handleReceived(data: nil, isComplete: error == nil, error: error)

        let thrown = await #expect(throws: RTSPError.self) { try await connect.value }
        #expect(thrown?.description == text)
    }

    @Test("A close before the login was sent isn't one at the login")
    func closeBeforeLogin() async throws {
        let camera = try await FakeCamera.start { $0.method == "DESCRIBE" ? .wait : .ok }
        defer { camera.stop() }
        let client = camera.client()
        let connect = Task { try await client.connect() }
        try await until { camera.saw("DESCRIBE", on: 1) }

        let answer = "RTSP/1.0 \(FakeCamera.challenge())\r\n\r\n"
        await client.handleReceived(data: Data(answer.utf8), isComplete: true, error: nil)

        let thrown = await #expect(throws: RTSPError.self) { try await connect.value }
        #expect(thrown?.description == "The connection to the camera broke off.")
        #expect(camera.logins.isEmpty)
    }

    @Test("A close along with the answer to a login counts as a refusal", arguments: [
        FakeCamera.challenge(nonce: "2", stale: true), FakeCamera.challenge(realm: "new")
    ])
    func closeBeforeNewTry(refusal: String) async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            return request.login == nil ? .status(FakeCamera.challenge()) : .wait
        }
        defer { camera.stop() }
        let client = camera.client()
        let connect = Task { try await client.connect() }
        try await until { camera.logins == ["DESCRIBE"] }

        await client.handleReceived(data: Data("RTSP/1.0 \(refusal)\r\n\r\n".utf8), isComplete: true, error: nil)

        let thrown = await #expect(throws: RTSPError.self) { try await connect.value }
        #expect(thrown?.description == "The camera closed the connection while signing in.")
        #expect(camera.logins == ["DESCRIBE"])
    }

    @Test("Of the kinds of login a camera offers, the app takes the one it can do", arguments: [
        FakeCamera.challenge() + FakeCamera.basic, "401 Unauthorized" + FakeCamera.basic + FakeCamera.digest,
        FakeCamera.challenge() + FakeCamera.digest + sha256, FakeCamera.challenge() + sha256 + FakeCamera.digest
    ])
    func twoKindsOfLogin(offer: String) async throws {
        let camera = try await FakeCamera.start { $0.isRightLogin(for: FakeCamera.challenge()) ? .ok : .status(offer) }
        defer { camera.stop() }
        let client = camera.client()

        _ = try await client.connect()
        #expect(camera.logins == ["OPTIONS", "DESCRIBE"])
        await client.close()
    }

    @Test("A right password is accepted at the first try")
    func rightPassword() async throws {
        let camera = try await FakeCamera.start { request in
            if request.isRightLogin(for: FakeCamera.challenge()) { return request.isPlaying ? .video : .ok }
            return request.method == "OPTIONS" ? .ok : .status(FakeCamera.challenge())
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { camera.logins.last == "OPTIONS" }
        #expect(!player.state.isPasswordRefused)
        player.stop()
        try await until { camera.saw("TEARDOWN", on: 1) }
        #expect(camera.logins == ["DESCRIBE", "SETUP", "PLAY", "OPTIONS", "TEARDOWN"])
        #expect(camera.connectionCount == 1)
    }

    /// Without `stale`, a new nonce only counts once the camera has accepted
    /// the password.
    @Test("A right password gets one new try when the camera asks anew", arguments: [
        ("DESCRIBE", FakeCamera.challenge(nonce: "2", stale: true), ["DESCRIBE", "DESCRIBE", "SETUP"]),
        ("DESCRIBE", FakeCamera.challenge(realm: "new"), ["DESCRIBE", "DESCRIBE", "SETUP"]),
        ("SETUP", FakeCamera.challenge(nonce: "2", stale: true), ["DESCRIBE", "SETUP", "SETUP"]),
        ("SETUP", FakeCamera.challenge(nonce: "2"), ["DESCRIBE", "SETUP", "SETUP"])
    ])
    func newChallenge(from method: String, second: String, logins: [String]) async throws {
        let camera = try await FakeCamera.start { request in
            if request.isRightLogin(for: second) { return request.isPlaying ? .video : .ok }
            if request.method == "OPTIONS", !request.isPlaying { return .ok }
            guard request.isRightLogin(for: FakeCamera.challenge()) else { return .status(FakeCamera.challenge()) }
            return request.method == "DESCRIBE" && method == "SETUP" ? .ok : .status(second)
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        try await until { camera.logins.last == "OPTIONS" }
        player.stop()
        try await until { camera.saw("TEARDOWN", on: 1) }
        #expect(camera.logins == logins + ["PLAY", "OPTIONS", "TEARDOWN"])
        #expect(camera.connectionCount == 1)
    }

    @Test("The count of a new nonce starts at one")
    func nonceCount() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            let second = FakeCamera.challenge(nonce: "2", stale: true) + ", qop=\"auth\""
            guard let login = request.login else { return .status(FakeCamera.challenge() + ", qop=\"auth\"") }
            guard login.contains("nonce=\"2\"") else { return .status(second) }
            return login.contains("nc=00000001") ? .ok : .status("400 Bad Request")
        }
        defer { camera.stop() }
        let client = camera.client()

        _ = try await client.connect()
        #expect(camera.logins == ["DESCRIBE", "DESCRIBE"])
        await client.close()
    }

    /// A 403 to a keepalive can't be about a stream.
    @Test("A connection whose login was refused sends no other", arguments: [FakeCamera.challenge(), "403 Forbidden"])
    func refusedKeepalive(refusal: String) async throws {
        let camera = try await FakeCamera.start { request in
            if request.login == nil { return .status(FakeCamera.challenge()) }
            return request.isPlaying ? .status(refusal) : .ok
        }
        defer { camera.stop() }
        let client = camera.client()
        _ = try await client.connect()
        try await client.setupVideo()
        _ = try await client.play()
        try await until { camera.logins.last == "OPTIONS" && camera.logins.count == 5 }

        // Requests take turns, so this one comes after the refusal.
        await client.teardown()
        #expect(camera.logins == ["OPTIONS", "DESCRIBE", "SETUP", "PLAY", "OPTIONS"])
    }

    /// The password changed while the video plays, and the camera says so at the
    /// keepalive. The other addresses would only repeat it.
    @Test("A password refused at a keepalive isn't tried at every other address", arguments: [
        (FakeCamera.Reply.status(FakeCamera.challenge(nonce: "2")), 2, 1, "Authentication failed"),
        (.close, 2, 1, "Authentication failed"),
        // Can be about keepalives only, so one more address may ask.
        (.status("403 Forbidden"), 1, 2, "The camera closed the connection while signing in.")
    ])
    fileprivate func passwordChangesWhilePlaying(
        refusal: FakeCamera.Reply, keepalives: Int, connections: Int, text: String
    ) async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS", !request.isPlaying { return .ok }
            guard let login = request.login else { return .status(FakeCamera.challenge()) }
            if request.connection > 1 { return .close }
            guard request.isPlaying else { return .ok }
            if case .close = refusal, !login.contains("nonce=\"2\"") { return .status(FakeCamera.challenge(nonce: "2")) }
            return refusal
        }
        defer { camera.stop() }
        let player = camera.player(["1", "2", "3", "4"])

        player.start()
        try await until { camera.logins.count == 3 + keepalives }
        // The player has to hear of it before the connection ends.
        while await player.client?.refusal == nil, player.state == .connecting || player.state == .playing {
            try await Task.sleep(for: .milliseconds(10))
        }
        camera.drop()
        #expect(try await failure(of: player) == text)
        #expect(player.state.isPasswordRefused)
        await player.task?.value
        #expect(camera.logins == ["DESCRIBE", "SETUP", "PLAY"] + Array(repeating: "OPTIONS", count: keepalives)
            + Array(repeating: "DESCRIBE", count: connections - 1))
        #expect(camera.connectionCount == connections)
    }

    /// The camera has just turned down a login, so silence at the new one is a
    /// refusal, too. Takes the client's eight seconds, and three to the next
    /// keepalive.
    @Test("After a new try that gets no answer, no more logins are sent")
    func silentNewTry() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "SETUP", request.login != nil { return .status("200 OK\r\nSession: 1;timeout=9") }
            if request.method == "OPTIONS", !request.isPlaying { return .ok }
            guard let login = request.login else { return .status(FakeCamera.challenge()) }
            guard request.isPlaying else { return .ok }
            return login.contains("nonce=\"2\"") ? .wait : .status(FakeCamera.challenge(nonce: "2"))
        }
        defer { camera.stop() }
        let client = camera.client()
        _ = try await client.connect()
        try await client.setupVideo()
        _ = try await client.play()
        while await client.refusal == nil { try await Task.sleep(for: .milliseconds(10)) }

        // What the next keepalive does, too.
        await client.teardown()
        #expect(camera.logins == ["DESCRIBE", "SETUP", "PLAY", "OPTIONS", "OPTIONS"])
        #expect(await client.refusal == .certain)
    }

    /// Some hubs send a new nonce with every request, and a full one closes.
    @Test("A close at PLAY's new try isn't taken for a wrong password")
    func closeAtNewTryOfPlay() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "OPTIONS" { return .ok }
            guard let login = request.login else { return .status(FakeCamera.challenge()) }
            guard request.method == "PLAY" else { return .ok }
            return login.contains("nonce=\"2\"") ? .close : .status(FakeCamera.challenge(nonce: "2"))
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        #expect(try await failure(of: player) == "The connection to the camera broke off.")
        #expect(!player.state.isPasswordRefused)
        #expect(camera.saw("PLAY", on: 2))
    }

    /// Takes the client's eight seconds twice, and three to the next keepalive.
    @Test("After two keepalives without an answer, no more logins are sent")
    func silentKeepalives() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "SETUP" { return .status("200 OK\r\nSession: 1;timeout=9") }
            if request.isPlaying { return request.login == nil ? .ok : .wait }
            return request.login == nil && request.method != "OPTIONS" ? .status(FakeCamera.challenge()) : .ok
        }
        defer { camera.stop() }
        let client = camera.client()
        _ = try await client.connect()
        try await client.setupVideo()
        _ = try await client.play()
        try await until { camera.keepalivesWithoutLogin > 0 }

        await client.teardown()
        #expect(camera.logins == ["DESCRIBE", "SETUP", "PLAY", "OPTIONS", "OPTIONS"])
        #expect(await client.refusal == .likely)
    }

    @Test("A 401 the app can't answer ends the search, and doesn't blame the password", arguments: [
        ("401 Unauthorized", 1, "The camera asks for a kind of sign-in that this app doesn't support."),
        ("401 Unauthorized" + FakeCamera.basic, 1, "The camera asks for a kind of sign-in that this app doesn't support."),
        (FakeCamera.challenge() + sha256, 1, "The camera asks for a kind of sign-in that this app doesn't support."),
        (FakeCamera.challenge() + ", algorithm=MD5-sess", 1, "The camera asks for a kind of sign-in that this app doesn't support."),
        ("403 Forbidden", 2, "The camera reported a problem (error 403).")
    ])
    func refusedWithoutLogin(status: String, connections: Int, text: String) async throws {
        let camera = try await FakeCamera.start { $0.method == "DESCRIBE" ? .status(status) : .ok }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        #expect(try await failure(of: player) == text)
        #expect(!player.state.isPasswordRefused)
        #expect(camera.connectionCount == connections)
        #expect(camera.logins.isEmpty)
    }

    private nonisolated static let sha256 = ", algorithm=SHA-256"

    /// The silent camera takes the client's eight seconds.
    @Test("Without an answer, no other address is tried", arguments: [FakeCamera.Reply.close, .wait])
    fileprivate func noAnswer(reply: FakeCamera.Reply) async throws {
        let camera = try await FakeCamera.start { _ in reply }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        player.start()
        #expect(try await failure(of: player) == Self.noAnswerText)
        camera.release()
        await player.task?.value
        #expect(camera.connectionCount == 1)
    }

    @Test("A closed port is a camera without an answer")
    func closedPort() async throws {
        // Nothing listens on port 1.
        let player = LiveVideoPlayer(
            url: try #require(URL(string: "rtsp://127.0.0.1:1/main")), username: "admin", password: "secret"
        )
        player.start()
        #expect(try await failure(of: player) == Self.noAnswerText)

        // The code of a refused connection, not the one of a timeout.
        let client = RTSPClient(configuration: .init(
            url: try #require(URL(string: "rtsp://127.0.0.1:1/main")), username: "admin", password: "secret"
        ))
        let error = await #expect(throws: RTSPError.self) { try await client.connect() }
        #expect(error.map(ConnectErrorDetail.codes) == "RTSP 1 caused by Network.NWError 61")
    }

    private static let noAnswerText = "The camera didn't answer. It may be off, or RTSP may be off in its port settings."

    /// The first check starts the count, then six more may pass. A first frame
    /// before the sixth one starts it again.
    @Test("A stream without a picture never plays, and ends with a message", arguments: [
        (FakeCamera.Reply.ok, 7, "No video is arriving from the camera."),
        (.framesOnRelease(TestPicture.broken), 12, "This device can't show the camera's video format.")
    ])
    fileprivate func noPicture(reply: FakeCamera.Reply, limit: Int, text: String) async throws {
        let camera = try await FakeCamera.start { $0.isPlaying ? reply : .ok }
        defer { camera.stop() }
        let player = camera.player(["main"])
        let seconds = Mutex(0)
        player.sleep = { [weak player] _ in
            guard seconds.withLock({ $0 += 1; return $0 }) == 6, case .framesOnRelease = reply else { return }
            camera.release()
            while await player?.enqueuedSampleCount == 0 { try await Task.sleep(for: .milliseconds(2)) }
        }

        player.start()
        var states: [LivePlayerState] = []
        try await until {
            if player.state != states.last { states.append(player.state) }
            return states.count == 2
        }
        #expect(states == [.connecting, .failed(text)])
        #expect(seconds.withLock { $0 } == limit)
    }

    @Test("Every start begins at the first address")
    func startsAtTheFirstAddress() async throws {
        let camera = try await FakeCamera.start { request in
            if request.method == "DESCRIBE", request.uri.hasSuffix("main") { return .status("404 Not Found") }
            return request.isPlaying ? .video : .ok
        }
        defer { camera.stop() }
        let player = camera.player(["main", "sub"])

        for start in 1...2 {
            player.start()
            try await until { camera.saw("PLAY", on: 2 * start) }
            player.stop()
            #expect(camera.connectionCount == 2 * start)
        }
    }

    /// The camera writes its address and credentials everywhere it can.
    @Test("The failure text is one of the app's own sentences", arguments: [
        (
            [FakeCamera.Reply.describe("v=0\r\ns=admin\r\nm=audio 0 RTP/AVP 0\r\nm=rtsp://admin:secret@127.0.0.1/ 0 RTP/AVP 1\r\n")],
            "The camera's stream has no video in it."
        ),
        (
            [.describe("v=0\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 admin:secret@127.0.0.1/90000\r\n")],
            "This device can't show the camera's video format."
        ),
        ([.status("404 rtsp://admin:secret@127.0.0.1/")], "The camera doesn't offer this video stream."),
        ([.status("453 rtsp://admin:secret@127.0.0.1/")], "The camera reported a problem (error 453)."),
        // A camera knows only some of the addresses, so that says the least.
        ([.status("404 Not Found"), .status("453 Busy"), .status("404 Not Found")], "The camera reported a problem (error 453).")
    ])
    fileprivate func failureText(replies: [FakeCamera.Reply], expected: String) async throws {
        let camera = try await FakeCamera.start { $0.method == "DESCRIBE" ? replies[$0.connection - 1] : .ok }
        defer { camera.stop() }
        let player = camera.player(replies.indices.map { "\($0)" })

        player.start()
        #expect(try await failure(of: player) == expected)
        #expect(camera.connectionCount == replies.count)
    }

    @Test("A log line gets the error's codes, and nothing the camera wrote", arguments: [
        (RTSPError.status(404), "RTSP 404"),
        (.connectionFailed(NWError.posix(.ECONNREFUSED)), "RTSP 1 caused by Network.NWError 61"),
        (.interrupted(POSIXError(.ETIMEDOUT)), "RTSP 2 caused by NSPOSIXErrorDomain 60")
    ])
    func logCodes(error: RTSPError, codes: String) {
        #expect(ConnectErrorDetail.codes(for: error) == codes)
    }

    /// Waits for something the player or the camera is about to do. The
    /// suite's time limit ends the wait if it never happens.
    private func until(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(2)) }
    }

    /// Notes the pauses between two tries, and skips them.
    private func skipPauses(of player: LiveVideoPlayer) -> Pauses {
        let pauses = Pauses()
        player.sleep = { duration in
            // The stall watchdog's.
            if duration == .seconds(1) { return try await Task.sleep(for: duration) }
            pauses.all.withLock { $0.append(duration) }
        }
        return pauses
    }

    /// Waits for the player to give up, and returns the text it shows.
    private func failure(of player: LiveVideoPlayer) async throws -> String {
        while true {
            if case .failed(let text) = player.state { return text }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

/// The pauses between two tries.
private final class Pauses: Sendable {
    let all = Mutex<[Duration]>([])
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
    /// Starts like a keyframe, and no decoder can read it.
    static let broken = Data([0x25] + Array(repeating: 0x55, count: 60))
    static let keyframe = Data(base64Encoded: "JbggHkxW+++4Mr7777776gzrrrqDKuuuuuuuoM6666gyrrrrrrrqDOuuuoMq6666666666666666666666666666668=") ?? Data()
}

/// Speaks enough RTSP to start a stream. The test's script picks the reply to
/// each request.
private final class FakeCamera: @unchecked Sendable {

    struct Request {
        let connection: Int
        let method: String
        let uri: String
        /// The `Authorization` header.
        let login: String?
        /// PLAY was already answered. The client sends its first keepalive as
        /// soon as its packet stream is open, so that is when to close it.
        let isPlaying: Bool

        func isRightLogin(for challenge: String) -> Bool {
            guard let asked = challenge.firstRange(of: "Digest "),
                  let challenge = DigestChallenge(headerValue: String(challenge[asked.lowerBound...]))
            else { return false }
            return login == DigestAuth.response(
                username: "admin", password: "secret", method: method, uri: uri, challenge: challenge
            )
        }
    }

    enum Reply {
        case ok
        case describe(String)
        case status(String)
        /// `ok`, then the same frame until the connection closes.
        case frames(Data)
        static let video = Reply.frames(TestPicture.keyframe)
        /// `ok`, and the frames only once the test calls `release()`.
        case framesOnRelease(Data)
        /// Both in one write.
        case okWithFrame(Data)
        /// `ok`, but only once the test calls `release()`.
        case wait
        case close
    }

    static func challenge(realm: String = "camera", nonce: String = "1", stale: Bool = false) -> String {
        "401 Unauthorized\r\nWWW-Authenticate: Digest realm=\"\(realm)\", nonce=\"\(nonce)\"" + (stale ? ", stale=true" : "")
    }

    static let digest = "\r\nWWW-Authenticate: Digest realm=\"camera\", nonce=\"1\""
    static let basic = "\r\nWWW-Authenticate: Basic realm=\"camera\""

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
    /// Every address that was asked for, once each.
    var paths: [String] { queue.sync { Set(requests.compactMap { URL(string: $0.uri)?.pathComponents.dropFirst().first }).sorted() } }
    /// The method of every request that came with a login.
    var logins: [String] { queue.sync { requests.filter { $0.login != nil }.map(\.method) } }

    var keepalivesWithoutLogin: Int {
        queue.sync { requests.count { $0.method == "OPTIONS" && $0.isPlaying && $0.login == nil } }
    }

    @MainActor
    func player(_ paths: [String]) -> LiveVideoPlayer {
        let urls = paths.compactMap { URL(string: "rtsp://admin:secret@127.0.0.1:\(port)/\($0)") }
        return LiveVideoPlayer(urls: urls, username: "admin", password: "secret")
    }

    func client() -> RTSPClient {
        RTSPClient(configuration: .init(
            url: URL(string: "rtsp://127.0.0.1:\(port)/main")!, username: "admin", password: "secret"
        ))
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
        let lines = text.components(separatedBy: "\r\n")
        let start = lines[0].components(separatedBy: " ")
        let method = start[0]
        let sequence = lines.first { $0.hasPrefix("CSeq:") } ?? ""
        let login = "Authorization: "
        let request = Request(
            connection: number, method: method, uri: start[1],
            login: lines.first { $0.hasPrefix(login) }.map { String($0.dropFirst(login.count)) },
            isPlaying: requests.contains { $0.method == "PLAY" && $0.connection == number }
        )
        requests.append(request)

        let reply = { (status: String, body: String) in
            Data("RTSP/1.0 \(status)\r\n\(sequence)\r\n\(status.contains("Session:") ? "" : "Session: 1\r\n")Content-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        }
        let send = { (status: String, body: String) in
            connection.send(content: reply(status, body), completion: .contentProcessed { _ in })
        }
        let ok = { send("200 OK", method == "DESCRIBE" ? Self.description : "") }
        switch script(request) {
        case .ok: ok()
        case .describe(let body): send("200 OK", body)
        case .status(let status): send(status, "")
        case .frames(let frame):
            ok()
            stream(frame, on: connection, time: 0)
        case .framesOnRelease(let frame):
            ok()
            let start = { self.stream(frame, on: connection, time: 0) }
            if released { start() } else { waiting.append(start) }
        case .okWithFrame(let frame):
            connection.send(content: reply("200 OK", "") + Self.packet(frame, time: 0), completion: .contentProcessed { _ in })
        case .wait: if released { ok() } else { waiting.append(ok) }
        case .close: connection.cancel()
        }
    }

    static func packet(_ picture: Data, time: UInt32) -> Data {
        let clock = withUnsafeBytes(of: time.bigEndian) { Data($0) }
        let packet = Data([0x80, 96, 0, 0]) + clock + Data(count: 4) + picture
        return Data([0x24, 0, 0, UInt8(packet.count)]) + packet
    }

    private func stream(_ picture: Data, on connection: NWConnection, time: UInt32) {
        connection.send(content: Self.packet(picture, time: time), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return }
            queue.asyncAfter(deadline: .now() + .milliseconds(5)) {
                self.stream(picture, on: connection, time: time + 450)
            }
        })
    }
}
