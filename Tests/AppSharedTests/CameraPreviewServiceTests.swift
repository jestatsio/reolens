import Testing
import Foundation
@testable import AppShared

/// CameraPreviewService caches snapshots on disk and is consumed
/// synchronously from SwiftUI view bodies. Pin its atomicity +
/// purge-on-remove contracts.
@Suite("CameraPreviewService")
final class CameraPreviewServiceTests {

    private let folder = FileManager.default.temporaryDirectory.appending(path: "previews-\(UUID().uuidString)", directoryHint: .isDirectory)

    deinit { try? FileManager.default.removeItem(at: folder) }

    @Test("storeFromLive writes the bytes to disk")
    func storeFromLiveWrites() async {
        let svc = CameraPreviewService(directory: folder)
        let id = UUID()
        let channel = 0
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0] + Array("payload".utf8)) // JPEG SOI + junk
        await svc.storeFromLive(data: data, cameraID: id, channel: channel)
        let read = svc.cachedData(cameraID: id, channel: channel)
        #expect(read == data)
        await svc.purge(cameraID: id)
    }

    @Test("cachedAt reflects the write timestamp")
    func cachedAtReturnsRecentDate() async {
        let svc = CameraPreviewService(directory: folder)
        let id = UUID()
        let channel = 1
        let before = Date()
        await svc.storeFromLive(data: Data([0x01, 0x02]), cameraID: id, channel: channel)
        let mod = svc.cachedAt(cameraID: id, channel: channel)
        let after = Date()
        let modDate = try? #require(mod)
        if let modDate {
            #expect(modDate >= before.addingTimeInterval(-1))
            #expect(modDate <= after.addingTimeInterval(1))
        }
        await svc.purge(cameraID: id)
    }

    @Test("a saved picture is announced to the tiles of its own camera only")
    func announces() async {
        let camera = UUID()
        let service = CameraPreviewService(directory: folder)
        await confirmation { announced in
            let observer = NotificationCenter.default.addObserver(
                forName: CameraPreviewService.didSave, object: nil, queue: nil
            ) { note in
                // Other tests save pictures at the same time.
                guard CameraPreviewService.isAbout(note, cameraID: camera, channel: 3) else { return }
                #expect(!CameraPreviewService.isAbout(note, cameraID: camera, channel: 2))
                announced()
            }
            await service.storeFromLive(data: Data([1]), cameraID: camera, channel: 3)
            NotificationCenter.default.removeObserver(observer)
        }
    }

    @Test("purge removes the cached file")
    func purgeRemoves() async {
        let svc = CameraPreviewService(directory: folder)
        let id = UUID()
        let channel = 2
        await svc.storeFromLive(data: Data([0xAA]), cameraID: id, channel: channel)
        #expect(svc.cachedData(cameraID: id, channel: channel) != nil)
        await svc.purge(cameraID: id)
        #expect(svc.cachedData(cameraID: id, channel: channel) == nil)
    }

    @Test("purge is per-camera (other cameras' caches survive)")
    func purgeIsScopedToCamera() async {
        let svc = CameraPreviewService(directory: folder)
        let purgedID = UUID()
        let survivorID = UUID()
        await svc.storeFromLive(data: Data([0x01]), cameraID: purgedID, channel: 0)
        await svc.storeFromLive(data: Data([0x02]), cameraID: survivorID, channel: 0)
        await svc.purge(cameraID: purgedID)
        #expect(svc.cachedData(cameraID: purgedID, channel: 0) == nil)
        #expect(svc.cachedData(cameraID: survivorID, channel: 0) != nil)
        await svc.purge(cameraID: survivorID)
    }

    @Test("purge(keeping:) removes the pictures of cameras that left the list, and nothing else")
    func purgeKeeping() async throws {
        let svc = CameraPreviewService(directory: folder)
        let gone = UUID(), kept = UUID()
        for channel in [0, 12] {
            await svc.storeFromLive(data: Data([1]), cameraID: gone, channel: channel)
            await svc.storeFromLive(data: Data([2]), cameraID: kept, channel: channel)
        }
        let other = folder.appending(path: "notes.jpg")
        try Data([3]).write(to: other)

        await svc.purge(keeping: [kept])

        for channel in [0, 12] {
            #expect(svc.cachedData(cameraID: gone, channel: channel) == nil)
            #expect(svc.cachedData(cameraID: kept, channel: channel) == Data([2]))
        }
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
