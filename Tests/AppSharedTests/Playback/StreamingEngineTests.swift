import Foundation
import Network
import os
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
        #expect(StreamingEngine.parseContentRangeTotal(header: "bytes 0-1023/-5") == nil)
        #expect(StreamingEngine.parseContentRangeTotal(header: "bytes 0-1023/0") == nil)
        #expect(StreamingEngine.parseContentRangeTotal(header: "bytes 0-1023/\(Int64.max)") == nil)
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
        let camera = try LoopbackCamera { _ in ("200 OK", Data("\0\0\0 ftyp whole clip".utf8)) }
        defer { camera.listener.cancel() }
        let file = try await PlayableRecordingTransferable.fullDownload(from: try #require(await camera.start()), camera: UUID())
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "\0\0\0 ftyp whole clip")
    }

    @Test("two cameras with a clip of the same name each get their own", .timeLimit(.minutes(1)))
    func sameNameTwoCameras() async throws {
        func save(_ clip: String, from cameraID: UUID) async throws -> String {
            let camera = try LoopbackCamera { _ in ("200 OK", Data(clip.utf8)) }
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
    @Test("an error text is never stored as a clip", .timeLimit(.minutes(1)), arguments: [false, true])
    func errorTextIsNoClip(later: Bool) async throws {
        let camera = try LoopbackCamera { range in
            later && range?.lowerBound == 0 ? LoopbackCamera.part(range) : ("200 OK", Data(#"[{"cmd":"Download","code":1}]"#.utf8))
        }
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "RecM01.mp4")])
        let id = UUID()

        let error = await #expect(throws: URLError.self) { try await PlayableRecordingTransferable.fullDownload(from: url, camera: id) }
        if !later { #expect(error?.localizedDescription == RecordingDownloader.notAVideo) }
        #expect(RecordingDownloader.cachedFile(for: url, camera: id) == nil)

        let engine = StreamingEngine(upstreamURL: url, camera: id)
        let size = try await engine.awaitTotalSize()
        if later { await #expect(throws: URLError.self) { try await engine.bytes(in: 0..<size) } }
        #expect(await !engine.isComplete)
        #expect(RecordingDownloader.cachedFile(for: url, camera: id) == nil)
        await engine.cancelAll()
    }

    /// How a camera can answer other than with exactly the piece it was asked for.
    enum Habit: CaseIterable {
        case ignoresRange, wholeClipAsPiece, alwaysFromStart, oneByteLate, shortPieces, shortLaterPieces, fewBytes, hidesSize, understatesSize
        var downloads: Bool { ![.alwaysFromStart, .shortLaterPieces].contains(self) }
        var streams: Bool { ![.alwaysFromStart, .oneByteLate, .fewBytes, .hidesSize, .understatesSize].contains(self) }
    }

    @Test("a stored clip is the whole clip, or there is none", .timeLimit(.minutes(1)), arguments: Habit.allCases)
    func wholeClipOrNone(habit: Habit) async throws {
        let camera = try LoopbackCamera { range in
            switch habit {
            case .ignoresRange: LoopbackCamera.part(nil)
            case .wholeClipAsPiece: LoopbackCamera.part(0...Int.max - 1)
            case .alwaysFromStart: LoopbackCamera.part(range.map { 0...$0.count - 1 })
            case .oneByteLate: LoopbackCamera.part(range.map { $0.lowerBound + 1...$0.upperBound + 1 })
            case .shortPieces: LoopbackCamera.part(range, limit: 1 << 20)
            case .shortLaterPieces: LoopbackCamera.part(range, limit: range?.lowerBound == 0 ? nil : 1 << 19)
            case .fewBytes: LoopbackCamera.part(range, limit: 1000)
            case .hidesSize: LoopbackCamera.part(range, size: "*")
            case .understatesSize: LoopbackCamera.part(0...Int.max - 1, size: "\(LoopbackCamera.clip.count - 1)")
            }
        }
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "RecM01.mp4")])

        let downloaded = UUID()
        if habit.downloads {
            let file = try await PlayableRecordingTransferable.fullDownload(from: url, camera: downloaded)
            #expect(try Data(contentsOf: file) == LoopbackCamera.clip)
            #expect(RecordingDownloader.cachedFile(for: url, camera: downloaded) == file)
        } else {
            let error = await #expect(throws: URLError.self) { try await PlayableRecordingTransferable.fullDownload(from: url, camera: downloaded) }
            #expect(error?.localizedDescription == "The camera sent only part of the clip")
            #expect(RecordingDownloader.cachedFile(for: url, camera: downloaded) == nil)
        }

        let streamed = UUID()
        let engine = StreamingEngine(upstreamURL: url, camera: streamed)
        let bytes = await Task { try await engine.bytes(in: 0..<engine.awaitTotalSize()) }.result
        let file = RecordingDownloader.cachedFile(for: url, camera: streamed)
        await engine.cancelAll()
        if habit.streams {
            #expect(try bytes.get() == LoopbackCamera.clip)
            #expect(try Data(contentsOf: #require(file)) == LoopbackCamera.clip)
        } else {
            #expect(throws: (any Error).self) { try bytes.get() }
            #expect(file == nil)
        }
    }

    @Test("a clip smaller than the smallest piece plays", .timeLimit(.minutes(1)))
    func tinyClip() async throws {
        let clip = Data("\0\0\0 ftyp tiny".utf8)
        let camera = try LoopbackCamera { _ in ("206 Partial Content\r\nContent-Range: bytes 0-\(clip.count - 1)/\(clip.count)", clip) }
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "RecM01.mp4")])
        let engine = StreamingEngine(upstreamURL: url, camera: UUID())
        let bytes = await Task { try await engine.bytes(in: 0..<engine.awaitTotalSize()) }.result
        await engine.cancelAll()
        #expect(try bytes.get() == clip)
    }

    @Test("closing ends the session once its last request is over, and asks for nothing more", .timeLimit(.minutes(1)))
    func closing() async throws {
        let held = DispatchSemaphore(value: 0)
        let (camera, asked) = try LoopbackCamera.serve(LoopbackCamera.clip) { start in
            if start > 0 { held.wait(); held.signal() }
            return nil
        }
        defer { held.signal(); camera.listener.cancel() }
        let url = try #require(await camera.start())
        let engine = StreamingEngine(upstreamURL: url, camera: UUID(), keepsClip: false)
        #expect(await engine.session == nil)
        _ = try await engine.awaitTotalSize()
        let part = Task { try await engine.bytes(in: 1 << 20..<2 << 20) }
        while asked.withLock(\.count) < 2 { try await Task.sleep(for: .milliseconds(1)) }

        await engine.cancelAll()
        // To invalidate it now could end the app: a request can be about to start on it.
        #expect(await engine.session != nil)
        held.signal()
        await #expect(throws: (any Error).self) { try await part.value }
        #expect(await engine.session == nil)

        await #expect(throws: CancellationError.self) { try await engine.bytes(in: 0..<100) }
        #expect(asked.withLock(\.count) == 2)
        #expect(await engine.session == nil)

        // Closed before its first request, it never makes one.
        let unused = StreamingEngine(upstreamURL: url, camera: UUID(), keepsClip: false)
        await unused.cancelAll()
        await #expect(throws: CancellationError.self) { try await unused.awaitTotalSize() }
        #expect(await unused.session == nil)
    }

    @Test("a clip that was loaded in full can still be read after closing", .timeLimit(.minutes(1)))
    func readableAfterClosing() async throws {
        let (camera, asked) = try LoopbackCamera.serve(LoopbackCamera.clip)
        defer { camera.listener.cancel() }
        let url = try #require(await camera.start()).appending(queryItems: [.init(name: "source", value: "RecM01.mp4")])
        let engine = StreamingEngine(upstreamURL: url, camera: UUID())
        let size = try await engine.awaitTotalSize()
        _ = try await engine.bytes(in: 0..<size)
        let file = try #require(await engine.completedFileURL)
        defer { try? FileManager.default.removeItem(at: file) }
        await engine.cancelAll()
        let count = asked.withLock(\.count)
        #expect(await engine.session == nil)
        #expect(try await engine.bytes(in: 0..<size) == LoopbackCamera.clip)
        #expect(asked.withLock(\.count) == count)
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

/// Answers requests on this Mac's loopback address. Without an answer it never does.
struct LoopbackCamera {
    /// Gets the range that was asked for. A status can bring a header line along.
    typealias Answer = @Sendable (_ range: ClosedRange<Int>?) -> (status: String, body: Data)

    let listener: NWListener
    let requested = AsyncStream.makeStream(of: Void.self)
    let hungUp = AsyncStream.makeStream(of: Void.self)
    private let answer: Answer?

    /// Longer than the first piece of a download (4 MiB), and different in every MiB.
    static let clip = (1...5).reduce(Data("\0\0\0 ftyp".utf8)) { $0 + Data(repeating: $1, count: 1 << 20) }

    /// The part of `clip` that was asked for, at most `limit` bytes of it.
    static func part(_ range: ClosedRange<Int>?, limit: Int? = nil, size: String = "\(clip.count)") -> (status: String, body: Data) {
        guard let range else { return ("200 OK", clip) }
        let body = clip[range.clamped(to: 0...clip.count - 1)].prefix(limit ?? clip.count)
        return ("206 Partial Content\r\nContent-Range: bytes \(body.startIndex)-\(body.endIndex - 1)/\(size)", body)
    }

    /// A camera with one clip, and the parts of it that were asked for. `instead` can give
    /// another answer than the part that starts there.
    static func serve(_ clip: Data, instead: @escaping @Sendable (_ start: Int) -> Data? = { _ in nil }) throws
        -> (camera: LoopbackCamera, asked: OSAllocatedUnfairLock<[ClosedRange<Int>]>) {
        let asked = OSAllocatedUnfairLock(initialState: [ClosedRange<Int>]())
        let camera = try LoopbackCamera { range in
            guard let range = range?.clamped(to: 0...clip.count - 1) else { return ("200 OK", clip) }
            asked.withLock { $0.append(range) }
            if let other = instead(range.lowerBound) { return ("200 OK", other) }
            return ("206 Partial Content\r\nContent-Range: bytes \(range.lowerBound)-\(range.upperBound)/\(clip.count)", clip[range])
        }
        return (camera, asked)
    }

    init(answer: Answer? = nil) throws {
        self.answer = answer
        let local = NWParameters.tcp
        local.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: local)
    }

    func start() async -> URL? {
        listener.newConnectionHandler = { [answer, requested, hungUp] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { request, _, _, _ in
                requested.continuation.yield()
                if let answer {
                    let asked = String(decoding: request ?? Data(), as: UTF8.self).firstMatch(of: /bytes=(\d+)-(\d+)/)
                    let (status, body) = answer(asked.flatMap { match in Int(match.1).flatMap { from in Int(match.2).map { from...$0 } } })
                    let head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in })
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
