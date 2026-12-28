import Combine
import Testing
import Foundation
import ImageIO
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
        await svc.storeFromLive(data: data, cameraID: id, channel: channel, turn: 0)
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
        await svc.storeFromLive(data: Data([0x01, 0x02]), cameraID: id, channel: channel, turn: 0)
        let mod = svc.cachedAt(cameraID: id, channel: channel)
        let after = Date()
        let modDate = try? #require(mod)
        if let modDate {
            #expect(modDate >= before.addingTimeInterval(-1))
            #expect(modDate <= after.addingTimeInterval(1))
        }
        await svc.purge(cameraID: id)
    }

    @Test("a saved picture is announced on the main thread, to the tiles of its own camera only")
    @MainActor
    func announces() async {
        let camera = UUID()
        let service = CameraPreviewService(directory: folder)
        var heard = 0
        // As in a view, this closure stops the app on any other thread.
        let tile = CameraPreviewService.saves(cameraID: camera, channel: 3).sink { heard += 1 }
        for channel in [3, 2] {
            await service.storeFromLive(data: Data([1]), cameraID: camera, channel: channel, turn: 0)
        }
        // What was announced is ahead of this in the main queue.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(heard == 1)
        tile.cancel()
    }

    @Test("a turned picture lies the other way and keeps its age")
    func turn() async throws {
        let service = CameraPreviewService(directory: folder), camera = UUID()
        // Red on the left, blue on the right.
        let context = try #require(CGContext(
            data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill([CGRect(x: 0, y: 0, width: 32, height: 32)])
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill([CGRect(x: 32, y: 0, width: 32, height: 32)])
        await service.storeFromLive(cgImage: try #require(context.makeImage()), cameraID: camera, channel: 0, turn: 0)
        let file = folder.appending(path: "\(camera.uuidString)-ch0.jpg")
        let taken = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: taken], ofItemAtPath: file.path)

        await service.follow(cameraID: camera, turns: [0: 90], from: nil)
        let data = try #require(service.cachedData(cameraID: camera, channel: 0))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(try size(data) == [32, 64])
        #expect(service.cachedAt(cameraID: camera, channel: 0) == taken)
        // Clockwise, the left side is now on top.
        let top = try #require(image.cropping(to: CGRect(x: 16, y: 8, width: 1, height: 1)))
        let spot = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        spot.draw(top, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(spot.data).assumingMemoryBound(to: UInt8.self)
        #expect(pixel[0] > 200 && pixel[2] < 60)
    }

    @Test("a picture follows what changed while the app was closed, also back to upright")
    func turnedWhileClosed() async throws {
        let camera = UUID(), context = try #require(CGContext(
            data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // Turned already, as live video is.
        await CameraPreviewService(directory: folder)
            .storeFromLive(cgImage: try #require(context.makeImage()), cameraID: camera, channel: 3, turn: 90)
        let service = CameraPreviewService(directory: folder)
        #expect(service.savedTurn(cameraID: camera, channel: 3) == 90)

        await service.follow(cameraID: camera, turns: [:], from: nil)
        #expect(service.savedTurn(cameraID: camera, channel: 3) == 0)
        #expect(try size(service.cachedData(cameraID: camera, channel: 3)) == [32, 64])
        // The user turned the camera while this one was on its way.
        await service.storeFromLive(cgImage: try #require(context.makeImage()), cameraID: camera, channel: 3, turn: 90)
        #expect(service.savedTurn(cameraID: camera, channel: 3) == 0)
        #expect(try size(service.cachedData(cameraID: camera, channel: 3)) == [32, 64])
        await service.purge(cameraID: camera)
        #expect(service.savedTurn(cameraID: camera, channel: 3) == nil)
    }

    private func size(_ jpeg: Data?) throws -> [Int] {
        let data = try #require(jpeg)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return [image.width, image.height]
    }

    @Test("a picture of an older version stays as it is, because nobody knows how it lies")
    func unknownTurn() async throws {
        let service = CameraPreviewService(directory: folder), camera = UUID()
        try Data([1, 2]).write(to: folder.appending(path: "\(camera.uuidString)-ch0.jpg"))
        await service.follow(cameraID: camera, turns: [0: 90], from: nil)
        #expect(service.cachedData(cameraID: camera, channel: 0) == Data([1, 2]))
        #expect(service.savedTurn(cameraID: camera, channel: 0) == nil)
    }

    @Test("a turned picture of an older version still doesn't count as known")
    func guessedTurn() async throws {
        let camera = UUID(), service = CameraPreviewService(directory: folder)
        let context = try #require(CGContext(
            data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        await service.storeFromLive(cgImage: try #require(context.makeImage()), cameraID: camera, channel: 0, turn: 90)
        try FileManager.default.removeItem(at: folder.appending(path: "PreviewTurns.json"))
        await service.follow(cameraID: camera, turns: [:], from: [0: 90])
        #expect(try size(service.cachedData(cameraID: camera, channel: 0)) == [32, 64])
        #expect(service.savedTurn(cameraID: camera, channel: 0) == nil)
    }

    @Test("a saved picture that can't be turned goes")
    func turnUnreadable() async {
        let service = CameraPreviewService(directory: folder), camera = UUID()
        await service.storeFromLive(data: Data([1, 2]), cameraID: camera, channel: 0, turn: 0)
        await service.follow(cameraID: camera, turns: [0: 90], from: nil)
        #expect(service.cachedData(cameraID: camera, channel: 0) == nil)
    }

    @Test("purge removes the cached file")
    func purgeRemoves() async {
        let svc = CameraPreviewService(directory: folder)
        let id = UUID()
        let channel = 2
        await svc.storeFromLive(data: Data([0xAA]), cameraID: id, channel: channel, turn: 0)
        #expect(svc.cachedData(cameraID: id, channel: channel) != nil)
        await svc.purge(cameraID: id)
        #expect(svc.cachedData(cameraID: id, channel: channel) == nil)
    }

    @Test("purge is per-camera (other cameras' caches survive)")
    func purgeIsScopedToCamera() async {
        let svc = CameraPreviewService(directory: folder)
        let purgedID = UUID()
        let survivorID = UUID()
        await svc.storeFromLive(data: Data([0x01]), cameraID: purgedID, channel: 0, turn: 0)
        await svc.storeFromLive(data: Data([0x02]), cameraID: survivorID, channel: 0, turn: 0)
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
            await svc.storeFromLive(data: Data([1]), cameraID: gone, channel: channel, turn: 0)
            await svc.storeFromLive(data: Data([2]), cameraID: kept, channel: channel, turn: 0)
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
