import AVFoundation
import Foundation
import Testing
import VideoToolbox
@testable import ReolinkStreaming

/// Six gray 320×180 frames at 15 a second, as an H.264 file. The first one is
/// the only keyframe. Encoding them here would tie the tests to the machine.
private let clipData = Data(base64Encoded: """
    AAAAHGZ0eXBtcDQyAAAAAWlzb21tcDQxbXA0MgAAAu1tb292AAAAbG12aGQAAAAA51KjL+dSoy8AAAJYAAAA8AABAAABAAAAAAAAAAAAAAAAAQAAAAAA
    AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACeXRyYWsAAABcdGtoZAAAAAHnUqMv51KjLwAA
    AAEAAAAAAAAA8AAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAABQAAAALQAAAAAACRlZHRzAAAAHGVsc3QA
    AAAAAAAAAQAAAPAAAAAAAAEAAAAAAfFtZGlhAAAAIG1kaGQAAAAA51KjL+dSoy8AAAJYAAAA8FXEAAAAAAAxaGRscgAAAAAAAAAAdmlkZQAAAAAAAAAA
    AAAAAENvcmUgTWVkaWEgVmlkZW8AAAABmG1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAA
    AVhzdGJsAAAAtnN0c2QAAAAAAAAAAQAAAKZhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAUAAtABIAAAASAAAAAAAAAABAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAGP//AAAALGF2Y0MBZAAN/+EAFSdkAA2sUjBQZ+fAWoEBARhWve+AgAEABCj+CYsAAAAKZmllbAEAAAAACmNocm0AAAAA
    ABBwYXNwAAAAAQAAAAEAAAAYc3R0cwAAAAAAAAABAAAABgAAACgAAAAUc3RzcwAAAAAAAAABAAAAAQAAABJzZHRwAAAAACAQEBAQEAAAABxzdHNjAAAA
    AAAAAAEAAAABAAAABgAAAAEAAAAsc3RzegAAAAAAAAAAAAAABgAAAKgAAAAyAAAANAAAADcAAAA3AAAANwAAABRzdGNvAAAAAAAAAAEAAAMZAAAAAW1k
    YXQAAAAAAAABwwAAAAwGAAeCYloAAAMAQIAAAAAVBgURA4f0Ts0KS9yhlDrD1JsXHwCAAAAAKyW4ICC/hFXaZvinXKAyu/AnVFpkAfVAAENPIygkkYPj
    lMYA9wAAZIggtDAAAABMJQPLggILhFXaZvinXKAyu/AnVFpkAfVAAENPIygkkYPjlMYA9wAAZIglTxuo8Aes9hnXfcMntX8NmUEZ1RW6GFF9kYP9Xk1r
    UuSfwAAAABUGBREDh/ROzQpL3KGUOsPUmxcfAIAAAAAIIeEFE/8AAeEAAAAJIQPOEFE/AAHhAAAAFQYFEQOH9E7NCkvcoZQ6w9SbFx8AgAAAAAkh4gkR
    /4cAEbAAAAAKIQPOIJEfhwARsAAAABUGBREDh/ROzQpL3KGUOsPUmxcfAIAAAAAKIeMNEL/6WACdgAAAAAwhA84w0Qv/+lgAnYAAAAAVBgURA4f0Ts0K
    S9yhlDrD1JsXHwCAAAAACiHkERD//jhABUwAAAAMIQPOQREP//44QAVMAAAAFQYFEQOH9E7NCkvcoZQ6w9SbFx8AgAAAAAoh5RUQQ/6MsAFfAAAADCED
    zlFRBD/+jLABXw==
    """, options: .ignoreUnknownCharacters) ?? Data()

/// Writes the clip to the temp folder. The caller deletes it.
private func makeClip() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "loop-\(UUID().uuidString).mp4")
    try clipData.write(to: url)
    return url
}

/// Ends the whole run if a test outlives the suite's time limit. The limit
/// itself runs on Swift's shared threads, so it can't end a test that blocks
/// them all.
private struct HardStop: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        let ended = DispatchSemaphore(value: 0)
        defer { ended.signal() }
        Thread.detachNewThread {
            if ended.wait(timeout: .now() + 70) == .timedOut { fatalError("\(test.name) hangs") }
        }
        try await function()
    }
}

@MainActor
@Suite("A video file that plays over and over", .timeLimit(.minutes(1)), HardStop())
struct LoopingPlayerTests {

    @Test("It keeps playing after the end, and stops when told")
    func loops() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let player = LiveVideoPlayer(looping: clip)

        player.start()
        try await play(player, past: 13)
        #expect(player.state == .playing)
        #expect(player.naturalSize == CGSize(width: 320, height: 180))
        while player.currentSnapshot() == nil { try await Task.sleep(for: .milliseconds(20)) }

        let session = player.task
        player.stop()
        try await end(of: session)
        #expect(player.state == .stopped)
        #expect(player.currentSnapshot() == nil)
    }

    @Test("Each round goes on where the last one ended, and starts with a whole picture")
    func timesKeepGrowing() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }

        let file = try await LoopingFile.samples(of: clip)
        #expect(file.frames.count == 6)
        for index in 0..<20 {
            let frame = try file.frame(index)
            #expect(frame.presentationTimeStamp == CMTime(value: CMTimeValue(index), timescale: 15))
            #expect(frame.numSamples == 1)
            if index.isMultiple(of: 6) {
                #expect(frame.sampleAttachments.first?[.notSync] as? Bool != true)
            }
        }
    }

    /// The system needs a thread to read a file, however many wait for theirs.
    @Test("Many files can be read at once")
    func manyFiles() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<(2 * ProcessInfo.processInfo.activeProcessorCount) {
                group.addTask {
                    let file = try await LoopingFile.samples(of: clip)
                    #expect(file.frames.count == 6)
                }
            }
            try await group.waitForAll()
        }
    }

    @Test("A missing file is a failure, without its path in the message")
    func missing() async throws {
        let player = LiveVideoPlayer(looping: URL(filePath: "/nowhere/demo.mp4"))
        player.start()
        try await end(of: player.task)
        #expect(player.state == .failed("The video file can't be played."))
    }

    @Test("A file without a frame is a failure")
    func noFrames() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let bytes = try Data(contentsOf: clip)
        let frames = try #require(bytes.range(of: Data("mdat".utf8))).upperBound
        // The eight bytes after the name are the length of the frames.
        try bytes[..<(frames + 8)].write(to: clip)

        let player = LiveVideoPlayer(looping: clip)
        player.start()
        try await end(of: player.task)
        #expect(player.state == .failed("The video file can't be played."))
    }

    @Test("stop() wins over a file that was just read")
    func stopWhenTheFileIsRead() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let player = LiveVideoPlayer(looping: clip)

        // The session begins to read, and finishes while this test holds the
        // main actor. On a slow machine it can already play by then, so try
        // again.
        repeat {
            try Task.checkCancellation()
            player.stop()
            player.start()
            await Task { @MainActor in }.value
            holdMainActor(milliseconds: 300)
        } while player.state != .connecting
        let session = player.task
        player.stop()

        try await end(of: session)
        #expect(player.state == .stopped)
    }

    @Test("stop() wins over a frame that is already due")
    func stopWhenAFrameIsDue() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let player = LiveVideoPlayer(looping: clip)
        player.start()
        try await play(player, past: 1)

        // The wait for the next frame ends while this test holds the main
        // actor, so the player can only go on after `stop()`.
        holdMainActor(milliseconds: 300)
        let count = player.enqueuedSampleCount
        let session = player.task
        player.stop()

        try await end(of: session)
        #expect(player.state == .stopped)
        #expect(player.enqueuedSampleCount == count)
        #expect(player.snapshotSession == nil)
    }

    @Test("The end of an old session leaves the new one alone", arguments: [true, false])
    func stopThenStart(oldSessionPlayed: Bool) async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let player = LiveVideoPlayer(looping: clip)
        player.start()
        if oldSessionPlayed { try await play(player, past: 8) }

        let oldSession = player.task
        let oldLayerClock = player.displayLayer.controlTimebase
        player.stop()
        player.start()
        let newSession = player.task
        try await end(of: oldSession)
        #expect(player.state == .connecting || player.state == .playing)
        #expect(player.task == newSession)

        while player.state == .connecting { try await Task.sleep(for: .milliseconds(2)) }
        try await play(player, past: 8)
        #expect(player.state == .playing)
        #expect(player.displayLayer.controlTimebase !== oldLayerClock)
        player.stop()
        try await end(of: newSession)
        #expect(player.state == .stopped)
    }

    @Test("After the Mac or the app slept, it goes on at its own speed")
    func goesOnAfterSleep() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let player = LiveVideoPlayer(looping: clip)
        player.start()
        try await play(player, past: 1)
        let layerClock = player.displayLayer.controlTimebase

        // More than 20 frames are missed.
        holdMainActor(milliseconds: 1_500)
        let count = player.enqueuedSampleCount
        let awake = ContinuousClock.now
        try await play(player, past: count + 3)

        // A frame is never early, however slow this machine is. One was due
        // already, and one is for rounding.
        let most = (ContinuousClock.now - awake) / .seconds(1) * 15 + 2
        #expect(Double(player.enqueuedSampleCount - count) <= most)
        #expect(player.displayLayer.controlTimebase !== layerClock)
        player.stop()
    }

    /// iOS takes decoders away from an app in the background.
    @Test("Snapshots go on after the system took their decoder away")
    func lostSnapshotDecoder() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let player = LiveVideoPlayer(looping: clip)
        player.start()
        while player.latestPixelBuffer == nil { try await Task.sleep(for: .milliseconds(2)) }

        let lost = try #require(player.snapshotSession)
        let old = player.latestPixelBuffer
        VTDecompressionSessionInvalidate(lost)
        // Two rounds, so a keyframe came by.
        try await play(player, past: player.enqueuedSampleCount + 12)
        try #require(player.snapshotSession !== lost)
        while player.latestPixelBuffer == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(player.latestPixelBuffer !== old)
        player.stop()
    }

    @Test("A new snapshot decoder waits for a keyframe, and no old picture is saved until then")
    func snapshotDecoderNeedsAKeyframe() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let file = try await LoopingFile.samples(of: clip)
        let player = LiveVideoPlayer(looping: clip)
        player.enqueue(try file.frame(0))
        while player.latestPixelBuffer == nil { try await Task.sleep(for: .milliseconds(2)) }

        // The next frame is decoded and on its way to the main actor, which
        // this test holds until the next `await`.
        player.enqueue(try file.frame(1))
        let lost = try #require(player.snapshotSession)
        VTDecompressionSessionWaitForAsynchronousFrames(lost)
        VTDecompressionSessionInvalidate(lost)
        for index in 2..<6 {
            player.enqueue(try file.frame(index))
            #expect(player.snapshotSession == nil)
            #expect(player.latestPixelBuffer == nil)
        }
        await Task { @MainActor in }.value
        #expect(player.latestPixelBuffer == nil)

        player.enqueue(try file.frame(6))
        try #require(player.snapshotSession != nil)
        while player.latestPixelBuffer == nil { try await Task.sleep(for: .milliseconds(2)) }
        player.stop()
    }

    // The suite's time limit ends each of these waits if the player hangs.

    private func play(_ player: LiveVideoPlayer, past count: Int) async throws {
        while player.enqueuedSampleCount <= count {
            if case .failed(let why) = player.state { throw Failure(why: why) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private struct Failure: Error { let why: String }

    /// `value` alone can't be interrupted.
    private func end(of session: Task<Void, Never>?) async throws {
        var ended = false
        Task {
            await session?.value
            ended = true
        }
        while !ended { try await Task.sleep(for: .milliseconds(2)) }
    }

    private func holdMainActor(milliseconds: UInt32) {
        usleep(milliseconds * 1_000)
    }
}
