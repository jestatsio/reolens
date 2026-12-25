import AVFoundation
import Foundation
import ImageIO
import os
import ReolinkAPI
import Testing
@testable import AppShared

/// AVFoundation asks for video outside the test's task, where `.ownRecordingFolder`
/// doesn't reach. That is safe here: every clip has a camera ID of its own, and a
/// clip that is only passed through is never stored.
@Suite("A picture from a clip", .ownRecordingFolder, .timeLimit(.minutes(1)))
struct ClipFrameTests {

    private static let shortClip = DemoFootageTests.folder.appending(path: "demo-front-door.mp4")

    /// The 12-second clip, made longer by an empty box at its end. No other test's file has
    /// that length, so a file of that length can only come from this clip.
    private func clip(paddedBy padding: UInt8) throws -> Data {
        var clip = try Data(contentsOf: Self.shortClip)
        clip.append(contentsOf: [0, 0, 0, padding])
        clip.append(Data("free".utf8))
        clip.append(Data(count: Int(padding) - 8))
        return clip
    }

    private static func temporaryFiles(ofSize size: Int) -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)
        return (files ?? []).filter { (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int) == size }
    }

    /// In this test's folder, or in the real one, where AVFoundation's callbacks would put it.
    private func isStored(_ url: URL, camera: UUID) -> Bool {
        RecordingDownloader.cachedFile(for: url, camera: camera) != nil
            || RecordingFiles.$testFolder.withValue(nil) { RecordingDownloader.cachedFile(for: url, camera: camera) != nil }
    }

    /// With the parts of an address that must not show up anywhere.
    private func address(of camera: LoopbackCamera) async throws -> URL {
        try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "a.mp4"), .init(name: "token", value: "secret")])
    }

    /// The names of the boxes that an MP4 file is made of.
    private func boxes(of file: Data) -> [String] {
        func number(at start: Int, bytes: Int) -> Int { file[start..<start + bytes].reduce(0) { $0 << 8 | Int($1) } }
        var names: [String] = [], start = 0
        while start + 16 <= file.count {
            names.append(String(decoding: file[start + 4..<start + 8], as: UTF8.self))
            // 1 means that the length comes after the name, in 8 bytes.
            let short = number(at: start, bytes: 4), length = short == 1 ? number(at: start + 8, bytes: 8) : short
            if length < 8 { break }
            start += length
        }
        return names
    }

    @Test("the moment is a fifth into the clip, at most 10 seconds in")
    func moment() {
        #expect(ClipFrame.time(in: 30) == 6)
        #expect(ClipFrame.time(in: 3_600) == 10)
        #expect(ClipFrame.time(in: 0) == 0)
        #expect(ClipFrame.time(in: .nan) == 0)
    }

    @Test("a picture is a JPEG of at most 640 a side that keeps its shape")
    func size() async throws {
        let (camera, _) = try LoopbackCamera.serve(Data(contentsOf: Self.shortClip))
        defer { camera.listener.cancel() }
        let frame = try await ClipFrame.extract(from: address(of: camera), camera: UUID())
        #expect(frame.jpeg.starts(with: [0xFF, 0xD8]))
        let source = try #require(CGImageSourceCreateWithData(frame.jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let size = CGSize(width: image.width, height: image.height)
        #expect(max(size.width, size.height) == 640)
        #expect(abs(size.width / size.height - 16.0 / 9) < 0.02)
        #expect(frame.bytesLoaded > 0)
        #expect(frame.seconds > 0)
    }

    @Test("a ten-minute clip with its index at the end costs under 3 MB")
    func indexAtTheEnd() async throws {
        let clip = try await MiddleOfARecordingTests.tenMinutes.value
        // Without these two, the test would prove nothing.
        let boxes = boxes(of: clip), index = try #require(boxes.firstIndex(of: "moov")), video = try #require(boxes.firstIndex(of: "mdat"))
        try #require(index > video)
        try #require(clip.count > 30 << 20)
        // The picture needs the index, and the video up to 1.1 MB. AVFoundation asks for more and
        // cancels it. A busy Mac can be late with that, so such parts take 3 seconds: long enough
        // that hardly another one begins, and if one is needed after all, it still comes.
        let askedForIndex = OSAllocatedUnfairLock(initialState: false)
        let (camera, asked) = try LoopbackCamera.serve(clip) { start in
            if start > clip.count / 2 {
                askedForIndex.withLock { $0 = true }
            } else if start >= (askedForIndex.withLock { $0 } ? 5 << 18 : 1 << 19) {
                Thread.sleep(forTimeInterval: 3)
            }
            return nil
        }
        defer { camera.listener.cancel() }
        let frame = try await ClipFrame.extract(from: address(of: camera), camera: UUID())
        let sent = asked.withLock { $0 }.reduce(0) { $0 + $1.count }
        #expect(askedForIndex.withLock { $0 })
        #expect(sent < 3 << 20)
        #expect(frame.bytesLoaded < 3 << 20)
        // What was still loading counts too.
        #expect(frame.bytesLoaded >= sent)
    }

    @Test("nothing of the clip stays on this device, also when the camera sends all of it at once", arguments: [false, true])
    func leavesNothing(allAtOnce: Bool) async throws {
        let clip = try clip(paddedBy: allAtOnce ? 101 : 102), id = UUID()
        let wasThere = OSAllocatedUnfairLock(initialState: false)
        let camera: LoopbackCamera
        if allAtOnce {
            camera = try LoopbackCamera { _ in ("200 OK", clip) }
        } else {
            camera = try LoopbackCamera.serve(clip) { start in
                if start > 0, !Self.temporaryFiles(ofSize: clip.count).isEmpty { wasThere.withLock { $0 = true } }
                return nil
            }.camera
        }
        defer { camera.listener.cancel() }
        let url = try await address(of: camera)
        let frame = try await ClipFrame.extract(from: url, camera: id)
        // The search below looks for the right file.
        if allAtOnce { #expect(frame.bytesLoaded == clip.count) } else { #expect(wasThere.withLock { $0 }) }
        #expect(Self.temporaryFiles(ofSize: clip.count).isEmpty)
        #expect(!isStored(url, camera: id))
    }

    @Test("canceling ends it at once, and nothing of the clip stays on this device")
    func canceled() async throws {
        let clip = try clip(paddedBy: 103), id = UUID(), held = DispatchSemaphore(value: 0)
        let (camera, asked) = try LoopbackCamera.serve(clip) { start in
            if start > 0 { held.wait(); held.signal() }
            return nil
        }
        defer { held.signal(); camera.listener.cancel() }
        let url = try await address(of: camera)
        let extraction = Task { try await ClipFrame.extract(from: url, camera: id) }
        while !asked.withLock({ $0.contains { $0.lowerBound > 0 } }) { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!Self.temporaryFiles(ofSize: clip.count).isEmpty)
        // Without the cancellation, the request itself gives up after 30 seconds.
        let elapsed = await ContinuousClock().measure {
            extraction.cancel()
            await #expect(throws: CancellationError.self) { try await extraction.value }
        }
        #expect(elapsed < .seconds(10))
        #expect(Self.temporaryFiles(ofSize: clip.count).isEmpty)
        #expect(!isStored(url, camera: id))
    }

    @Test("a refusal is an error that says nothing about the clip", arguments: ["401 Unauthorized", "200 OK"])
    func refused(status: String) async throws {
        let camera = try LoopbackCamera { _ in (status, Data(#"[{"cmd":"Download","code":1}]"#.utf8)) }
        defer { camera.listener.cancel() }
        let url = try await address(of: camera)
        let thrown = await #expect(throws: ClipFrame.NoPicture.self) { try await ClipFrame.extract(from: url, camera: UUID()) }
        let error = try #require(thrown)
        let text = "\(String(describing: error)) \(error.localizedDescription) \((error as NSError).userInfo)"
        for secret in ["token", "secret", "127.0.0.1", "a.mp4"] { #expect(!text.contains(secret)) }
    }

    @Test("a clip on this device is read without a request")
    func stored() async throws {
        let (camera, asked) = try LoopbackCamera.serve(LoopbackCamera.clip), id = UUID()
        defer { camera.listener.cancel() }
        let url = try await address(of: camera)
        let file = try #require(RecordingDownloader.cacheDirectory()).appending(path: #require(RecordingDownloader.cacheFilename(for: url, camera: id)))
        try FileManager.default.copyItem(at: Self.shortClip, to: file)
        let frame = try await ClipFrame.extract(from: url, camera: id)
        #expect(!frame.jpeg.isEmpty)
        #expect(frame.bytesLoaded == 0)
        #expect(asked.withLock { $0 }.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("closing the loader answers AVFoundation, which would wait forever otherwise")
    func closingAnswers() async throws {
        let silent = try LoopbackCamera()
        defer { silent.listener.cancel() }
        let loader = ChunkedResourceLoader(upstreamURL: try await address(of: silent), camera: UUID(), keepsClip: false)
        let asset = AVURLAsset(url: loader.placeholderURL)
        asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "closing-answers"))
        // Whichever is first. Waiting for the load itself would hang this test instead of failing it.
        let failed = AsyncStream.makeStream(of: Bool.self)
        let load = Task {
            do { _ = try await asset.load(.duration); failed.continuation.yield(false) } catch { failed.continuation.yield(true) }
        }
        for await _ in silent.requested.stream { break }
        // Neither the load nor the asset is canceled.
        await loader.engine.cancelAll()
        let limit = Task { try await Task.sleep(for: .seconds(20)); failed.continuation.yield(false) }
        let answer = await failed.stream.first { _ in true }
        #expect(answer == true)
        limit.cancel()
        load.cancel()
        asset.cancelLoading()
        withExtendedLifetime(loader) {}
    }

    // MARK: - Measuring

    @Test("a part that is canceled while it loads counts in full, but not as progress")
    func countsCanceledParts() async throws {
        let held = DispatchSemaphore(value: 0)
        let (camera, asked) = try LoopbackCamera.serve(LoopbackCamera.clip) { start in
            if start > 0 { held.wait(); held.signal() }
            return nil
        }
        defer { held.signal(); camera.listener.cancel() }
        let engine = StreamingEngine(upstreamURL: try await address(of: camera), camera: UUID(), keepsClip: false)
        _ = try await engine.awaitTotalSize()
        #expect(await engine.bytesRequested == 256 << 10)
        let part = Task { try await engine.bytes(in: 1 << 20..<(1 << 20) + StreamingEngine.piece) }
        while asked.withLock(\.count) < 2 { try await Task.sleep(for: .milliseconds(1)) }
        part.cancel()
        await #expect(throws: (any Error).self) { try await part.value }
        #expect(await engine.bytesReceived == 256 << 10)
        await engine.cancelAll()
        #expect(await engine.bytesRequested == 256 << 10 + StreamingEngine.piece)
    }

    @Test("the report has the median and the most per quality, and counts failures")
    func report() {
        let rows: [ClipPictureCheck.Row] = [
            .init(isLow: true, bytes: 310_000, seconds: 0.8), .init(isLow: false, bytes: 1_300_000, seconds: 2.4),
            .init(isLow: true, bytes: 420_000, seconds: 0.6), .init(isLow: false, bytes: nil, seconds: 30),
            .init(isLow: true, bytes: 200_000, seconds: 1.1), .init(isLow: false, bytes: 1_500_000, seconds: 1.8)
        ]
        #expect(ClipPictureCheck.report(rows) ==
            "Low: 3 of 3, middle 0.8 s, 310 KB, most 1.1 s, 420 KB\nHigh: 2 of 3, middle 2.1 s, 1.4 MB, most 2.4 s, 1.5 MB")
        #expect(ClipPictureCheck.report([rows[3]]) == "Low: 0 of 0\nHigh: 0 of 1")
        #expect(ClipPictureCheck.report(Array(repeating: .init(isLow: true, bytes: nil, seconds: 30), count: 3)) == "Low: 0 of 3\nHigh: 0 of 0")
    }

    @MainActor
    @Test("measuring is off, with a reason, while clips are searched for and for a sleeping camera that isn't on a hub")
    func measuringWakesNoCamera() {
        let session = CameraSession(
            entry: CameraEntry(displayName: "Porch", host: "192.0.2.1", username: "admin"),
            credentials: CameraCredentials(host: "192.0.2.1", port: 80, username: "admin", password: "x", useHTTPS: false)
        )
        session.channels = [.init(channel: 0, name: "Porch", online: 1, typeInfo: "Argus 3"), .init(channel: 1, name: "Yard", online: 1, typeInfo: "RLC-810A"),
                            .init(channel: 2, name: "Shed", online: 1, typeInfo: nil, sleep: 1)]
        session.deviceInfo = DeviceInfo(name: "Porch", channelNum: 1)
        func whyOff(_ channel: Int, isLoading: Bool = false) -> String? { ClipPictureCheck.whyOff(on: session, channel: channel, isLoading: isLoading) }
        #expect(whyOff(0)?.contains("battery") == true)
        #expect(whyOff(2)?.contains("battery") == true)
        #expect(whyOff(1) == nil)
        #expect(whyOff(1, isLoading: true)?.contains("Low") == true)
        session.deviceInfo = DeviceInfo(name: "Hub", channelNum: 8)
        #expect(whyOff(0) == nil)
        #expect(whyOff(2) == nil)
    }
}
