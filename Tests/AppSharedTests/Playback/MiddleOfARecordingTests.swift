import AVFoundation
import Foundation
import Observation
import os
import Testing
@testable import AppShared

/// Addresses that AVPlayer plays from have no `source` here, so their clips have no
/// name in the clip cache. AVFoundation asks for video outside the test's task, where
/// `.ownRecordingFolder` doesn't reach, and a complete clip would end up in the real cache.
@MainActor
@Suite("Starting in the middle of a recording", .serialized, .ownRecordingFolder, .timeLimit(.minutes(1)))
struct MiddleOfARecordingTests {

    private nonisolated static let shortClip = DemoFootageTests.folder.appending(path: "demo-front-door.mp4")

    /// The 12-second clip 50 times in a row, 59 MB.
    static let tenMinutes = Task { try await makeTenMinutes(hasSound: true) }
    private static let tenSilentMinutes = Task { try await makeTenMinutes(hasSound: false) }

    private static func makeTenMinutes(hasSound: Bool) async throws -> Data {
        let asset = AVURLAsset(url: shortClip), clips = AVMutableComposition()
        let length = try await asset.load(.duration)
        for _ in 0..<50 { try await clips.insertTimeRange(.init(start: .zero, duration: length), of: asset, at: clips.duration) }
        if !hasSound { for track in clips.tracks(withMediaType: .audio) { clips.removeTrack(track) } }
        let file = FileManager.default.temporaryDirectory.appending(path: "ten-minutes-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try await #require(AVAssetExportSession(asset: clips, presetName: AVAssetExportPresetPassthrough)).export(to: file, as: .mp4)
        return try Data(contentsOf: file)
    }

    /// Where the video at 5:00 is in the ten minutes.
    private func middle(of clip: Data) -> Range<Int> { clip.count * 45 / 100..<clip.count * 55 / 100 }

    private func recording(_ low: URL, high: URL? = nil, camera: UUID = UUID()) -> PlayableRecording {
        PlayableRecording(id: "clip", displayName: "clip", cameraID: camera, cameraName: "Test", channel: 0, startDate: nil, endDate: nil,
                          highQuality: high.map { .init(url: $0, file: nil) }, lowQuality: .init(url: low, file: nil), initialQuality: .low)
    }

    /// Starts the engine with something to show the picture on, as on screen. Without it the player doesn't wait for the picture.
    private func start(_ engine: RecordingPlaybackEngine) throws -> AVPlayer {
        engine.start()
        let player = try #require(engine.player)
        player.currentItem?.add(AVPlayerItemVideoOutput(outputSettings: nil))
        return player
    }

    private func loader(of player: AVPlayer?) throws -> StreamingEngine {
        try #require((player?.currentItem?.asset as? AVURLAsset)?.resourceLoader.delegate as? ChunkedResourceLoader).engine
    }

    /// What `value` is at the moment `status` changes.
    private func atNextStatus<Value: Sendable>(of engine: RecordingPlaybackEngine, _ value: @escaping @MainActor () -> Value) async throws -> Value {
        var result: Value?
        withObservationTracking { _ = engine.status } onChange: { MainActor.assumeIsolated { result = value() } }
        while result == nil { try await Task.sleep(for: .milliseconds(1)) }
        return try #require(result)
    }

    /// 299.5 is right before a key frame, where the picture could come too late.
    /// How much it loads from the start before the jump is up to AVPlayer, and on a busy Mac
    /// it's a lot. That the loader only asks for what AVPlayer wants is tested further down.
    @Test("waits on the picture it was asked for", arguments: [300, 299.5])
    func middle(startsAt: TimeInterval) async throws {
        let clip = try await Self.tenMinutes.value, (camera, asked) = try LoopbackCamera.serve(clip)
        defer { camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())), startsAt: startsAt, playsAtOnce: false, keepsClip: false)
        let player = try start(engine)
        // Ready a moment too early would show the start of the clip.
        let (position, parts) = try await atNextStatus(of: engine) { (player.currentTime().seconds, asked.withLock { $0 }) }
        #expect(engine.status == .ready)
        engine.stop()
        #expect((startsAt - 3...startsAt + 0.1).contains(position))
        #expect(parts.contains { middle(of: clip).contains($0.lowerBound) })
        // No single answer for all the rest.
        #expect(parts.allSatisfy { $0.count <= 1 << 20 })
    }

    /// After about 9 seconds AVPlayer ends the jump without its picture, and still shows the start of the clip.
    @Test("isn't ready before the picture is there, however slow the camera is", arguments: [true, false])
    func slowPicture(playsAtOnce: Bool) async throws {
        let clip = try await Self.tenMinutes.value, middle = middle(of: clip)
        let (camera, _) = try LoopbackCamera.serve(clip) { start in
            if middle.contains(start) { Thread.sleep(forTimeInterval: 12) }
            return nil
        }
        defer { camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())), startsAt: 300, playsAtOnce: playsAtOnce, keepsClip: false)
        engine.start()
        let item = try #require(engine.player?.currentItem), output = AVPlayerItemVideoOutput(outputSettings: nil)
        item.add(output)
        let picture = try await atNextStatus(of: engine) {
            var shown = CMTime.invalid
            return output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &shown) == nil ? nil : shown.seconds
        }
        #expect(engine.status == .ready)
        #expect((297...301).contains(try #require(picture)))
        engine.stop()
    }

    @Test("plays at once only if asked to", arguments: ["on this device", "in the cache", "on the camera"], [true, false])
    func playsAtOnce(place: String, playsAtOnce: Bool) async throws {
        let id = UUID(), url = URL(string: "http://127.0.0.1:9/clip.mp4?source=a.mp4")!
        if place == "in the cache" { try FileManager.default.copyItem(at: Self.shortClip, to: storedClip(url, camera: id)) }
        let recording = recording(place == "on this device" ? Self.shortClip : url, camera: id)
        let engine = playsAtOnce ? RecordingPlaybackEngine(recording: recording) : RecordingPlaybackEngine(recording: recording, playsAtOnce: false)
        engine.start()
        #expect(engine.player?.rate == (playsAtOnce ? 1 : 0))
        if place == "on the camera" { #expect(try await loader(of: engine.player).keepsClip) }
        engine.stop()
    }

    @Test("a jump that is still loading doesn't make the other quality ready")
    func switchDuringJump() async throws {
        let clip = try await Self.tenMinutes.value, held = DispatchSemaphore(value: 0), middle = middle(of: clip)
        let (low, asked) = try LoopbackCamera.serve(clip) { start in
            if middle.contains(start) { held.wait(); held.signal() }
            return nil
        }
        let (high, _) = try LoopbackCamera.serve(clip) { _ in Thread.sleep(forTimeInterval: 0.2); return nil }
        defer { held.signal(); low.listener.cancel(); high.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await low.start()), high: await high.start()), startsAt: 300, playsAtOnce: false, keepsClip: false)
        _ = try start(engine)
        while !asked.withLock({ $0.contains { middle.contains($0.lowerBound) } }) { try await Task.sleep(for: .milliseconds(1)) }
        #expect(engine.status == .loading)
        engine.switchQuality(to: .high)
        #expect(try await atNextStatus(of: engine) { engine.player?.currentItem?.status } == .readyToPlay)
        engine.stop()
    }

    /// The player itself reports nothing. It waits, and may ask again twice a second.
    @Test("a recording that stops loading ends in an error, not in endless waiting", arguments: ["login ran out", "camera gone"], [true, false])
    func stopsLoading(why: String, hasSound: Bool) async throws {
        let clip = try await (hasSound ? Self.tenMinutes : Self.tenSilentMinutes).value, middle = middle(of: clip)
        let (camera, _) = try LoopbackCamera.serve(clip) { middle.contains($0) ? Data(#"[{"cmd":"Download","code":1}]"#.utf8) : nil }
        defer { camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())))
        let player = try start(engine), loader = try loader(of: player)
        while engine.status == .loading { try await Task.sleep(for: .milliseconds(1)) }
        #expect(engine.status == .ready)
        if why == "camera gone" { camera.listener.cancel() }
        let elapsed = try await ContinuousClock().measure {
            await player.seek(to: CMTime(seconds: 300, preferredTimescale: 600))
            while engine.status == .ready { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(engine.status == .failed("This recording stopped loading. Close it and open it again."))
        // One lost piece alone isn't the end, because the player may get it the next time.
        #expect(elapsed > .seconds(1.5))
        while await loader.scratchURL != nil { try await Task.sleep(for: .milliseconds(1)) }
        engine.stop()
    }

    @Test("one lost request while it waits paused doesn't keep the recording from playing")
    func lostRequest() async throws {
        let clip = try await Self.tenMinutes.value, middle = middle(of: clip), lost = OSAllocatedUnfairLock(initialState: 0)
        let (camera, _) = try LoopbackCamera.serve(clip) { start in
            guard middle.contains(start), lost.withLock({ $0 += 1; return $0 }) == 1 else { return nil }
            return Data(#"[{"cmd":"Download","code":1}]"#.utf8)
        }
        defer { camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())), startsAt: 300, playsAtOnce: false, keepsClip: false)
        let player = try start(engine)
        while engine.status == .loading { try await Task.sleep(for: .milliseconds(1)) }
        #expect(lost.withLock { $0 } > 1)
        player.play()
        while engine.status == .ready, player.currentTime().seconds < 301 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.status == .ready)
        engine.stop()
    }

    @Test("a recording that never gets its first picture ends in an error, paused or not", arguments: [true, false])
    func neverStarts(playsAtOnce: Bool) async throws {
        let clip = try await Self.tenMinutes.value, middle = middle(of: clip)
        let (camera, _) = try LoopbackCamera.serve(clip) { middle.contains($0) ? Data(#"[{"cmd":"Download","code":1}]"#.utf8) : nil }
        defer { camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())), startsAt: 300, playsAtOnce: playsAtOnce, keepsClip: false)
        _ = try start(engine)
        while engine.status == .loading || engine.status == .ready { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.status == .failed("This recording stopped loading. Close it and open it again."))
        engine.stop()
    }

    @Test("an error that the player reports itself keeps its text")
    func failsToOpen() async throws {
        let (camera, _) = try LoopbackCamera.serve(Data(contentsOf: Self.shortClip)) { $0 > 0 ? Data(#"[{"cmd":"Download","code":1}]"#.utf8) : nil }
        defer { camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())))
        _ = try start(engine)
        while engine.status == .loading { try await Task.sleep(for: .milliseconds(1)) }
        let status = engine.status
        try await Task.sleep(for: .seconds(2.5))
        #expect(engine.status == status)
        #expect(status == .failed(ConnectFailureMessage.text(for: .generic)))
        engine.stop()
    }

    @Test("a slow camera isn't an error, not even after a failed jump")
    func slow() async throws {
        let clip = try await Self.tenMinutes.value, middle = middle(of: clip)
        let (camera, _) = try LoopbackCamera.serve(clip) { start in
            if middle.contains(start) { return Data(#"[{"cmd":"Download","code":1}]"#.utf8) }
            if start > middle.upperBound, start < clip.count * 9 / 10 { Thread.sleep(forTimeInterval: 3) }
            return nil
        }
        defer { camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())), startsAt: 300)
        let player = try start(engine), loader = try loader(of: player)
        while await !loader.hasFailed { try await Task.sleep(for: .milliseconds(1)) }
        await player.seek(to: CMTime(seconds: 480, preferredTimescale: 600))
        while engine.status == .loading || engine.status == .ready, player.currentTime().seconds < 480.1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.status == .ready)
        engine.stop()
    }

    @Test("a jump away from a part that is still loading lands, and isn't an error")
    func jumpAway() async throws {
        let clip = try await Self.tenMinutes.value, held = DispatchSemaphore(value: 0), middle = middle(of: clip)
        let end = middle.upperBound..<clip.count * 9 / 10
        let (camera, asked) = try LoopbackCamera.serve(clip) { start in
            if middle.contains(start) || end.contains(start) { held.wait(); held.signal() }
            return nil
        }
        defer { held.signal(); camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())), startsAt: 300, playsAtOnce: false, keepsClip: false)
        let player = try start(engine), loader = try loader(of: player)
        while !asked.withLock({ $0.contains { middle.contains($0.lowerBound) } }) { try await Task.sleep(for: .milliseconds(1)) }
        async let landed = player.seek(to: CMTime(seconds: 480, preferredTimescale: 600))
        while !asked.withLock({ $0.contains { end.contains($0.lowerBound) } }) { try await Task.sleep(for: .milliseconds(1)) }
        // The request for 5:00 ends a moment later.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await !loader.hasFailed)
        held.signal()
        #expect(await landed && engine.status == .ready && abs(player.currentTime().seconds - 480) < 3)
        engine.stop()
    }

    // MARK: - Files

    private func storedClip(_ url: URL, camera: UUID) throws -> URL {
        try #require(RecordingDownloader.cacheDirectory()).appending(path: #require(RecordingDownloader.cacheFilename(for: url, camera: camera)))
    }

    @Test("a clip that is only passed through leaves no file, a clip that was opened stays", arguments: [false, true])
    func leavesNothing(keepsClip: Bool) async throws {
        let (camera, _) = try LoopbackCamera.serve(LoopbackCamera.clip), id = UUID()
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "a.mp4")])
        let engine = StreamingEngine(upstreamURL: url, camera: id, keepsClip: keepsClip)
        #expect(try await engine.bytes(in: 0..<engine.awaitTotalSize()) == LoopbackCamera.clip)
        let file = try #require(await engine.scratchURL)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect((RecordingDownloader.cachedFile(for: url, camera: id) != nil) == keepsClip)
        await engine.cancelAll()
        #expect(FileManager.default.fileExists(atPath: file.path) == keepsClip)
        #expect((RecordingDownloader.cachedFile(for: url, camera: id) != nil) == keepsClip)
    }

    @Test("stopping deletes a clip that was loaded completely and isn't kept")
    func stopDeletes() async throws {
        let clip = try Data(contentsOf: Self.shortClip), (camera, _) = try LoopbackCamera.serve(clip)
        defer { camera.listener.cancel() }
        let engine = RecordingPlaybackEngine(recording: recording(try #require(await camera.start())), playsAtOnce: false, keepsClip: false)
        let loader = try loader(of: start(engine))
        while await !loader.missingRanges(within: 0..<Int64(clip.count)).isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        let file = try #require(await loader.scratchURL)
        #expect(try Data(contentsOf: file) == clip)
        engine.stop()
        while FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(1)) }
    }

    @Test("a clip that was stored meanwhile is played from there and stays as it is", arguments: [false, true])
    func storedMeanwhile(keepsClip: Bool) async throws {
        let clip = LoopbackCamera.clip, held = DispatchSemaphore(value: 0), id = UUID()
        let (camera, asked) = try LoopbackCamera.serve(Data(repeating: 9, count: clip.count)) { start in
            if start > 0 { held.wait() }
            return nil
        }
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "a.mp4")])
        let engine = StreamingEngine(upstreamURL: url, camera: id, keepsClip: keepsClip)
        let size = try await engine.awaitTotalSize(), scratch = try #require(await engine.scratchURL)
        async let late = engine.bytes(in: size - 1000..<size)
        while asked.withLock(\.count) < 2 { try await Task.sleep(for: .milliseconds(1)) }
        let stored = try storedClip(url, camera: id)
        try clip.write(to: stored)
        await engine.useStoredClip()
        held.signal()
        #expect(try await late == clip.suffix(1000))
        #expect(try await engine.bytes(in: 0..<size) == clip)
        #expect(asked.withLock(\.count) == 2)
        await engine.cancelAll()
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
        #expect(try Data(contentsOf: stored) == clip)
    }

    @Test("a stored clip of another length is left alone, and loading goes on")
    func storedShorter() async throws {
        let clip = LoopbackCamera.clip, id = UUID(), (camera, _) = try LoopbackCamera.serve(clip)
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "a.mp4")])
        let engine = StreamingEngine(upstreamURL: url, camera: id, keepsClip: false)
        let size = try await engine.awaitTotalSize()
        try clip.prefix(1000).write(to: storedClip(url, camera: id))
        await engine.useStoredClip()
        #expect(await !engine.isComplete)
        #expect(try await engine.bytes(in: 0..<size) == clip)
        await engine.cancelAll()
    }

    @Test("closing stops the first request, and nothing is loaded or written afterwards")
    func closing() async throws {
        let silent = try LoopbackCamera()
        defer { silent.listener.cancel() }
        let waiting = StreamingEngine(upstreamURL: try #require(await silent.start()), camera: UUID(), keepsClip: false)
        let size = Task { try await waiting.awaitTotalSize() }
        for await _ in silent.requested.stream { break }
        // Without the cancellation, the request itself gives up after 30 seconds.
        let elapsed = await ContinuousClock().measure {
            await waiting.cancelAll()
            for await _ in silent.hungUp.stream { break }
        }
        #expect(elapsed < .seconds(10))
        await #expect(throws: CancellationError.self) { try await size.value }
        await #expect(throws: CancellationError.self) { try await waiting.awaitTotalSize() }

        let (camera, asked) = try LoopbackCamera.serve(LoopbackCamera.clip)
        defer { camera.listener.cancel() }
        let engine = StreamingEngine(upstreamURL: try #require(await camera.start()), camera: UUID(), keepsClip: false)
        _ = try await engine.awaitTotalSize()
        await engine.cancelAll()
        await #expect(throws: CancellationError.self) { try await engine.bytes(in: 0..<1000) }
        #expect(await engine.scratchURL == nil)
        #expect(asked.withLock(\.count) == 1)
    }
}
