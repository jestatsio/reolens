import Foundation
import Network
import Testing
@testable import AppShared

/// Tests the pure-function pieces of `StreamingEngine` — the
/// coverage tracker (used to know which byte ranges of a streaming
/// clip are already on disk) and the Content-Range header parser.
/// We don't exercise the URL session here; that would require a
/// stub server and the loader's correctness against real Reolink
/// firmware is regression-tested through manual verification.
@Suite("StreamingEngine — byte-range coverage tracker")
struct StreamingEngineCoverageTests {

    private func makeEngine() -> StreamingEngine {
        // The upstream URL doesn't matter for these tests — we only
        // exercise the in-memory coverage math.
        StreamingEngine(upstreamURL: URL(string: "https://hub.test/clip.mp4")!, camera: UUID())
    }

    @Test("Adding a fresh range covers exactly its bytes")
    func freshRange() async {
        let engine = makeEngine()
        let added = await engine.addCoverage(0..<100)
        #expect(added == 100)
        let bytes = await engine.bytesReceived
        // bytesReceived doesn't change because addCoverage's caller
        // is responsible for incrementing — but the coverage list
        // should now show the range.
        #expect(bytes == 0) // Not bumped automatically in the test seam.
        let missing = await engine.missingRanges(within: 0..<100)
        #expect(missing.isEmpty)
    }

    @Test("Overlapping range only credits new bytes")
    func overlappingRangeCredit() async {
        let engine = makeEngine()
        _ = await engine.addCoverage(0..<100)
        let added = await engine.addCoverage(50..<150)
        // [0, 100) and [50, 150) overlap on [50, 100). New bytes: 50.
        #expect(added == 50)
    }

    @Test("Disjoint adds merge into a sorted list")
    func disjointMerge() async {
        let engine = makeEngine()
        _ = await engine.addCoverage(200..<300)
        _ = await engine.addCoverage(0..<100)
        let missing = await engine.missingRanges(within: 0..<300)
        // Holes: [100, 200).
        #expect(missing == [100..<200])
    }

    @Test("Adjacent ranges merge into one block")
    func adjacentMerge() async {
        let engine = makeEngine()
        _ = await engine.addCoverage(0..<100)
        _ = await engine.addCoverage(100..<200)
        let missing = await engine.missingRanges(within: 0..<200)
        #expect(missing.isEmpty)
    }

    @Test("missingRanges within a fully-covered span returns empty")
    func fullyCovered() async {
        let engine = makeEngine()
        _ = await engine.addCoverage(0..<1000)
        let missing = await engine.missingRanges(within: 100..<500)
        #expect(missing.isEmpty)
    }

    @Test("missingRanges within a partly-covered span returns holes only")
    func partlyCovered() async {
        let engine = makeEngine()
        _ = await engine.addCoverage(0..<100)
        _ = await engine.addCoverage(300..<400)
        let missing = await engine.missingRanges(within: 0..<500)
        // Holes: [100, 300) and [400, 500).
        #expect(missing == [100..<300, 400..<500])
    }
}

@Suite("StreamingEngine — Content-Range parsing")
struct StreamingEngineHeaderTests {

    @Test("Parses canonical Content-Range header")
    func canonical() {
        let total = StreamingEngine.parseContentRangeTotal(header: "bytes 0-1023/45678")
        #expect(total == 45678)
    }

    @Test("Returns nil for missing header")
    func nilHeader() {
        #expect(StreamingEngine.parseContentRangeTotal(header: nil) == nil)
    }

    @Test("Returns nil when total is unknown (asterisk)")
    func unknownTotal() {
        let total = StreamingEngine.parseContentRangeTotal(header: "bytes 0-1023/*")
        #expect(total == nil)
    }

    @Test("Returns nil for malformed header")
    func malformed() {
        #expect(StreamingEngine.parseContentRangeTotal(header: "bytes 0-1023") == nil)
        #expect(StreamingEngine.parseContentRangeTotal(header: "completely wrong") == nil)
    }
}

@MainActor
@Suite("Saving a clip that isn't on this device yet", .ownRecordingFolder)
struct FullDownloadTests {
    /// A missing local file goes through the same download code as a camera, with no network.
    @Test("a failed download ends with an error instead of waiting forever", .timeLimit(.minutes(1)))
    func failureEnds() async {
        let recording = PlayableRecording(
            id: "missing", displayName: "missing", cameraID: UUID(), cameraName: "Test", channel: 0,
            startDate: nil, endDate: nil,
            highQuality: .init(url: URL(filePath: "/nonexistent/reolens-missing.mp4"), file: nil),
            lowQuality: nil, initialQuality: .high
        )
        await #expect(throws: (any Error).self) {
            try await RecordingPlaybackEngine(recording: recording).prepareFullDownload(quality: .high)
        }
    }

    @Test("a finished download hands over the whole clip", .timeLimit(.minutes(1)))
    func finishes() async throws {
        let camera = try LoopbackCamera(clip: "\0\0\0 ftyp whole clip")
        defer { camera.listener.cancel() }
        let file = try await PlayableRecordingTransferable.fullDownload(from: try #require(await camera.start()), camera: UUID())
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "\0\0\0 ftyp whole clip")
    }

    @Test("two cameras with a clip of the same name each get their own", .timeLimit(.minutes(1)))
    func sameNameTwoCameras() async throws {
        func save(_ clip: String, from cameraID: UUID) async throws -> String {
            let camera = try LoopbackCamera(clip: clip)
            defer { camera.listener.cancel() }
            let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "Mp4Record/RecM01.mp4")])
            let recording = PlayableRecording(
                id: "clip", displayName: "clip", cameraID: cameraID, cameraName: "Test", channel: 0, startDate: nil, endDate: nil,
                highQuality: .init(url: url, file: nil), lowQuality: nil, initialQuality: .high
            )
            let file = try await RecordingPlaybackEngine(recording: recording).prepareFullDownload(quality: .high)
            return try String(contentsOf: file, encoding: .utf8)
        }
        let porch = UUID(), driveway = UUID()
        #expect(try await save("\0\0\0 ftyp porch", from: porch) == "\0\0\0 ftyp porch")
        #expect(try await save("\0\0\0 ftyp driveway", from: driveway) == "\0\0\0 ftyp driveway")
        // Found again, without asking the camera.
        #expect(try await save("\0\0\0 ftyp asked again", from: porch) == "\0\0\0 ftyp porch")
    }

    /// The camera answers with an error text and HTTP 200: at once, or when asked for a later piece of the clip.
    @Test("an error text is never stored as a clip", .timeLimit(.minutes(1)), arguments: [nil, 600_000])
    func errorTextIsNoClip(clipSize: Int?) async throws {
        let camera = try LoopbackCamera(clip: clipSize == nil ? LoopbackCamera.errorText : "\0\0\0 ftyp", size: clipSize)
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "RecM01.mp4")])
        let id = UUID()

        let error = await #expect(throws: URLError.self) { try await PlayableRecordingTransferable.fullDownload(from: url, camera: id) }
        if clipSize == nil { #expect(error?.localizedDescription == RecordingDownloader.notAVideo) }
        #expect(RecordingDownloader.cachedFile(for: url, camera: id) == nil)

        let engine = StreamingEngine(upstreamURL: url, camera: id)
        let size = try await engine.awaitTotalSize()
        if clipSize != nil { await #expect(throws: URLError.self) { try await engine.bytes(in: 300_000..<size) } }
        #expect(await !engine.isComplete)
        #expect(RecordingDownloader.cachedFile(for: url, camera: id) == nil)
        await engine.cancelAll()
    }

    @Test("clips stored under the old names are deleted, and nothing else")
    func removeOldCache() throws {
        let caches = FileManager.default.temporaryDirectory.appending(path: "caches-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: caches) }
        for folder in ["recordings", "thumbs"] {
            let folder = caches.appending(path: "Reolens/\(folder)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("clip".utf8).write(to: folder.appending(path: "file"))
        }
        RecordingDownloader.removeOldCache(in: caches)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: caches.path).sorted() == ["Reolens", "Reolens/thumbs", "Reolens/thumbs/file"])
    }

    /// What Cancel, or closing the screen, relies on. The camera never answers,
    /// so only the cancellation can end this before the 30 s request timeout.
    @Test("a canceled wait ends at once with a cancellation error, and the download stops", .timeLimit(.minutes(1)))
    func cancelEnds() async throws {
        let camera = try LoopbackCamera()
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start())
        let wait = Task { try await PlayableRecordingTransferable.fullDownload(from: url, camera: UUID()) }
        for await _ in camera.requested.stream { break }
        let elapsed = await ContinuousClock().measure {
            wait.cancel()
            await #expect(throws: CancellationError.self) { try await wait.value }
            for await _ in camera.hungUp.stream { break }
        }
        #expect(elapsed < .seconds(10))
    }
}

/// Takes one request on this Mac's loopback address. Without a clip it never answers.
private struct LoopbackCamera {
    let listener: NWListener
    let requested = AsyncStream.makeStream(of: Void.self)
    let hungUp = AsyncStream.makeStream(of: Void.self)
    static let errorText = #"[{"cmd":"Download","code":1,"error":{"rspCode":-6}}]"#
    private let clip: String?
    private let size: Int?

    /// With a `size`, `clip` is only the first piece, and an error text follows.
    init(clip: String? = nil, size: Int? = nil) throws {
        self.clip = clip
        self.size = size
        let local = NWParameters.tcp
        local.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: local)
    }

    func start() async -> URL? {
        listener.newConnectionHandler = { [clip, size, requested, hungUp] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { request, _, _, _ in
                requested.continuation.yield()
                if let clip {
                    var (status, body) = ("200 OK", clip)
                    if let size {
                        let isFirst = String(decoding: request ?? Data(), as: UTF8.self).contains("bytes=0-")
                        (status, body) = isFirst
                            ? ("206 Partial Content\r\nContent-Range: bytes 0-\(clip.utf8.count - 1)/\(size)", clip) : (status, Self.errorText)
                    }
                    let reply = "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
                }
                // The request is in, so the next thing to arrive is the caller hanging up.
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
                    hungUp.continuation.yield()
                    connection.cancel()
                }
            }
        }
        let states = AsyncStream.makeStream(of: NWListener.State.self)
        listener.stateUpdateHandler = { states.continuation.yield($0) }
        listener.start(queue: .global())
        for await state in states.stream {
            switch state {
            case .ready: return listener.port.flatMap { URL(string: "http://127.0.0.1:\($0.rawValue)/clip.mp4") }
            case .failed, .cancelled: return nil
            default: continue
            }
        }
        return nil
    }
}
