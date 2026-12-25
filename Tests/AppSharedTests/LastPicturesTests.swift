import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import AppShared

@MainActor
@Suite("Each camera's last picture in the grid", .timeLimit(.minutes(1)))
struct LastPicturesTests {
    /// The saved live pictures, and how often each camera's was read.
    private final class Files: Sendable {
        struct State {
            var jpeg: Data?
            var written: Date? = Date(timeIntervalSince1970: 0)
            var reads: [UUID] = []
        }
        let state: Mutex<State>

        init(_ jpeg: Data?) { state = Mutex(State(jpeg: jpeg)) }

        var reads: [UUID] { state.withLock { $0.reads } }

        func read(_ camera: UUID) -> Data? {
            state.withLock {
                $0.reads.append(camera)
                return $0.jpeg
            }
        }
    }

    private let door = UUID(), yard = UUID(), garage = UUID()

    private func jpeg(width: Int = 1280, height: Int = 720) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let image = try #require(context.makeImage()), data = NSMutableData()
        let file = try #require(CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(file, image, nil)
        try #require(CGImageDestinationFinalize(file))
        return data as Data
    }

    private func pictures(_ files: Files, limit: Int = 24) -> LastPictures {
        LastPictures(limit: limit, read: { camera, _ in files.read(camera) }, written: { _, _ in files.state.withLock { $0.written } })
    }

    @Test("it is at most as large as a clip's picture, and isn't made larger")
    func size() async throws {
        #expect(LastPictures.small(try jpeg())?.width == 640)
        #expect(LastPictures.small(try jpeg(width: 720, height: 1280))?.height == 640)
        #expect(LastPictures.small(try jpeg(width: 320, height: 180))?.width == 320)
        #expect(LastPictures.small(Data("no picture".utf8)) == nil)
    }

    @Test("all clips of a camera share one, also when they ask at the same time")
    func shared() async throws {
        let files = Files(try jpeg()), pictures = pictures(files)
        async let first = pictures.picture(of: door, channel: 0)
        async let second = pictures.picture(of: door, channel: 0)
        let both = await [first, second]
        #expect(both[0] != nil)
        #expect(both[0]?.image === both[1]?.image)
        let later = await pictures.picture(of: door, channel: 0)
        #expect(later?.image === both[0]?.image)
        #expect(files.reads == [door])
        // Another camera of the same hub has its own.
        _ = await pictures.picture(of: door, channel: 1)
        #expect(files.reads.count == 2)
    }

    @Test("a newer live picture takes its place")
    func newer() async throws {
        let files = Files(try jpeg()), pictures = pictures(files)
        _ = await pictures.picture(of: door, channel: 0)
        files.state.withLock { $0.written = Date(timeIntervalSince1970: 60) }
        _ = await pictures.picture(of: door, channel: 0)
        #expect(files.reads.count == 2)
    }

    @Test("only the ones used last are kept")
    func limit() async throws {
        let files = Files(try jpeg()), pictures = pictures(files, limit: 2)
        for camera in [door, yard, door, garage] { _ = await pictures.picture(of: camera, channel: 0) }
        #expect(files.reads == [door, yard, garage])
        _ = await pictures.picture(of: door, channel: 0)
        #expect(files.reads.count == 3)
        _ = await pictures.picture(of: yard, channel: 0)
        #expect(files.reads.last == yard)
        #expect(files.reads.count == 4)
    }

    @Test("a removed camera's picture goes with its clips' pictures", arguments: [true, false])
    func removed(byID: Bool) async throws {
        let files = Files(try jpeg()), last = pictures(files)
        let folder = FileManager.default.temporaryDirectory.appending(path: "last-pictures-\(UUID().uuidString)", directoryHint: .isDirectory)
        // safe: a folder in the temporary directory, which may not even be there.
        defer { try? FileManager.default.removeItem(at: folder) }
        let clips = ClipPictures(
            cache: ThumbnailCache(directory: folder), mayLoad: { false }, extract: { _, _ in throw ClipFrame.NoPicture() },
            lastPictures: last
        )
        for camera in [door, yard] { _ = await last.picture(of: camera, channel: 0) }
        if byID { await clips.purge(camera: door) } else { await clips.purge(keeping: [yard]) }
        files.state.withLock {
            $0.jpeg = nil
            $0.written = nil
        }
        #expect(await last.picture(of: door, channel: 0) == nil)
    }

    @Test("one that is still being read when its camera is removed doesn't come back")
    func removedWhileReading() async throws {
        let files = Files(try jpeg()), pictures = pictures(files)
        let reading = Task { await pictures.picture(of: door, channel: 0) }
        await Task.yield()
        pictures.forget { $0 == door }
        _ = await reading.value
        let before = files.reads.count
        pictures.forget { $0 == door }
        _ = await pictures.picture(of: door, channel: 0)
        #expect(files.reads.count == before + 1)
    }
}
