import Testing
import Foundation
@testable import AppShared

@Suite("Saved clip pictures")
struct ThumbnailCacheTests {

    private let folder = FileManager.default.temporaryDirectory.appending(path: "thumbs-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let door = UUID()
    private let yard = UUID()

    @Test("The same file name on two cameras, or on two channels, is a different picture")
    func twoCameras() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = ThumbnailCache(directory: folder)
        await cache.write(Data("door".utf8), camera: door, channel: 0, clip: "a.mp4")
        #expect(await cache.read(camera: door, channel: 0, clip: "a.mp4") == Data("door".utf8))
        #expect(await cache.read(camera: yard, channel: 0, clip: "a.mp4") == nil)
        #expect(await cache.read(camera: door, channel: 1, clip: "a.mp4") == nil)

        await cache.write(Data("yard".utf8), camera: yard, channel: 0, clip: "a.mp4")
        await cache.write(Data("lens".utf8), camera: door, channel: 1, clip: "a.mp4")
        #expect(await cache.read(camera: door, channel: 0, clip: "a.mp4") == Data("door".utf8))
        #expect(await cache.read(camera: yard, channel: 0, clip: "a.mp4") == Data("yard".utf8))
        #expect(await cache.read(camera: door, channel: 1, clip: "a.mp4") == Data("lens".utf8))
    }

    @Test("Removing a camera removes its pictures and no others")
    func removingACamera() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = ThumbnailCache(directory: folder)
        await cache.write(Data("door".utf8), camera: door, channel: 0, clip: "a.mp4")
        await cache.write(Data("lens".utf8), camera: door, channel: 1, clip: "b.mp4")
        await cache.write(Data("yard".utf8), camera: yard, channel: 0, clip: "a.mp4")

        await cache.purge(camera: door)

        #expect(await cache.read(camera: door, channel: 0, clip: "a.mp4") == nil)
        #expect(await cache.read(camera: door, channel: 1, clip: "b.mp4") == nil)
        #expect(await cache.read(camera: yard, channel: 0, clip: "a.mp4") == Data("yard".utf8))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: door.uuidString).path))
    }

    @Test("Over the limit, the picture not looked at for the longest goes first, across cameras")
    func overTheLimit() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Room for two of the ten-byte pictures.
        let cache = ThumbnailCache(directory: folder, capacityBytes: 25)
        let first = Data("first-----".utf8)
        let second = Data("second----".utf8)
        let third = Data("third-----".utf8)
        await cache.write(first, camera: door, channel: 0, clip: "first.mp4")
        await cache.write(second, camera: yard, channel: 0, clip: "second.mp4")
        try setDate(Date(timeIntervalSinceNow: -300), ofPictureHolding: first)
        try setDate(Date(timeIntervalSinceNow: -200), ofPictureHolding: second)

        // Looked at again, so the newer "second" is now the one to go.
        _ = await cache.read(camera: door, channel: 0, clip: "first.mp4")
        await cache.write(third, camera: door, channel: 0, clip: "third.mp4")

        #expect(await cache.read(camera: yard, channel: 0, clip: "second.mp4") == nil)
        #expect(await cache.read(camera: door, channel: 0, clip: "first.mp4") == first)
        #expect(await cache.read(camera: door, channel: 0, clip: "third.mp4") == third)
    }

    @Test("Once over the limit, a tenth of the room is made free, so the next writes needn't look again")
    func makesRoomToSpare() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Room for ten of the ten-byte pictures.
        let cache = ThumbnailCache(directory: folder, capacityBytes: 100)
        func picture(_ number: Int) -> Data { Data("picture-\(number)-".utf8) }
        for number in 0..<10 {
            await cache.write(picture(number), camera: door, channel: 0, clip: "\(number)")
            try setDate(Date(timeIntervalSinceNow: Double(number - 100)), ofPictureHolding: picture(number))
        }
        await cache.write(Data("one more--".utf8), camera: yard, channel: 0, clip: "more")

        // Down to 90 bytes, not just to 100.
        #expect(await cache.read(camera: door, channel: 0, clip: "0") == nil)
        #expect(await cache.read(camera: door, channel: 0, clip: "1") == nil)
        for number in 2..<10 { #expect(await cache.read(camera: door, channel: 0, clip: "\(number)") == picture(number)) }
        #expect(await cache.read(camera: yard, channel: 0, clip: "more") != nil)
    }

    @Test("The first write counts the pictures that are already there")
    func countsWhatIsThere() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = Data("first-----".utf8)
        let earlier = ThumbnailCache(directory: folder)
        await earlier.write(first, camera: door, channel: 0, clip: "first.mp4")
        await earlier.write(Data("second----".utf8), camera: yard, channel: 0, clip: "second.mp4")
        try setDate(Date(timeIntervalSinceNow: -300), ofPictureHolding: first)

        let cache = ThumbnailCache(directory: folder, capacityBytes: 25)
        await cache.write(Data("third-----".utf8), camera: door, channel: 0, clip: "third.mp4")

        #expect(await cache.read(camera: door, channel: 0, clip: "first.mp4") == nil)
        #expect(await cache.read(camera: yard, channel: 0, clip: "second.mp4") != nil)
    }

    @Test("A picture that can't be removed doesn't count as room made")
    func removalRefused() async throws {
        let locked = folder.appending(path: yard.uuidString)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let cache = ThumbnailCache(directory: folder, capacityBytes: 25)
        let first = Data("first-----".utf8)
        let second = Data("second----".utf8)
        await cache.write(first, camera: yard, channel: 0, clip: "first.mp4")
        await cache.write(second, camera: door, channel: 0, clip: "second.mp4")
        try setDate(Date(timeIntervalSinceNow: -300), ofPictureHolding: first)
        try setDate(Date(timeIntervalSinceNow: -200), ofPictureHolding: second)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)

        await cache.write(Data("third-----".utf8), camera: door, channel: 0, clip: "third.mp4")

        #expect(await cache.read(camera: yard, channel: 0, clip: "first.mp4") == first)
        #expect(await cache.read(camera: door, channel: 0, clip: "second.mp4") == nil)
    }

    @Test("Keeping some cameras removes only the folders of other camera IDs")
    func keepingCameras() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = ThumbnailCache(directory: folder)
        await cache.write(Data("door".utf8), camera: door, channel: 0, clip: "a.mp4")
        await cache.write(Data("yard".utf8), camera: yard, channel: 0, clip: "a.mp4")
        let other = folder.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let file = folder.appending(path: UUID().uuidString)
        try Data("file".utf8).write(to: file)

        await cache.purge(keeping: [door])

        #expect(await cache.read(camera: door, channel: 0, clip: "a.mp4") == Data("door".utf8))
        #expect(await cache.read(camera: yard, channel: 0, clip: "a.mp4") == nil)
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("No file or folder name contains the clip's name")
    func noClipNames() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = ThumbnailCache(directory: folder)
        await cache.write(Data("door".utf8), camera: door, channel: 2, clip: "Mp4Record/2026-12-24/RecS02_front-door.mp4")

        // The first 32 characters of the SHA-256 of "2|Mp4Record/2026-12-24/RecS02_front-door.mp4".
        let names = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
        #expect(names == [door.uuidString, "\(door.uuidString)/71d8920174805e675f6939238b21a877"])
    }

    @Test("The first write deletes the loose files of the old layout, and no folders")
    func oldLooseFiles() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = folder.appending(path: yard.uuidString)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: kept.appending(path: "picture"))
        let loose = folder.appending(path: "0123456789abcdef.jpg")
        try Data("old".utf8).write(to: loose)
        let cache = ThumbnailCache(directory: folder)

        await cache.write(Data("door".utf8), camera: door, channel: 0, clip: "a.mp4")

        #expect(!FileManager.default.fileExists(atPath: loose.path))
        #expect(FileManager.default.fileExists(atPath: kept.appending(path: "picture").path))

        // Only the first write looks for them.
        try Data("later".utf8).write(to: loose)
        await cache.write(Data("lens".utf8), camera: door, channel: 1, clip: "a.mp4")
        #expect(FileManager.default.fileExists(atPath: loose.path))
    }

    /// Sets when a saved picture was last looked at, so no test has to wait.
    private func setDate(_ date: Date, ofPictureHolding data: Data) throws {
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
            .map { folder.appending(path: $0) }
            .filter { (try? Data(contentsOf: $0)) == data }
        let file = try #require(files.first)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
}
