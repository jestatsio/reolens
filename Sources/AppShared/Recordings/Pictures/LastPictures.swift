import CoreGraphics
import Foundation
import ImageIO

/// Each camera's last live picture, small enough for the grid. Many clips of one camera
/// show it at the same time, so it is read and kept once for all of them.
@MainActor
final class LastPictures {
    /// A decoded picture never changes, so any thread may read it.
    struct Picture: @unchecked Sendable {
        let image: CGImage
    }

    private struct Key: Hashable {
        let camera: UUID, channel: Int
    }

    private struct Saved: Sendable {
        let picture: Picture
        /// When the file was written. The live view replaces it now and then.
        let written: Date?
    }

    /// About 1 MB each.
    private let limit: Int
    private let read: @Sendable (UUID, Int) -> Data?
    private let written: @Sendable (UUID, Int) -> Date?
    private var saved: [Key: Saved] = [:]
    /// The last used one is at the end.
    private var used: [Key] = []
    private var loading: [Key: Task<Picture?, Never>] = [:]

    init(
        limit: Int = 24,
        read: @escaping @Sendable (UUID, Int) -> Data? = { CameraPreviewService.shared.cachedData(cameraID: $0, channel: $1) },
        written: @escaping @Sendable (UUID, Int) -> Date? = { CameraPreviewService.shared.cachedAt(cameraID: $0, channel: $1) }
    ) {
        self.limit = limit
        self.read = read
        self.written = written
    }

    /// Only what this device already has. Nothing asks the camera for it.
    func picture(of camera: UUID, channel: Int) async -> Picture? {
        let key = Key(camera: camera, channel: channel)
        if let running = loading[key] { return await running.value }
        let task = Task { () -> Picture? in
            let found = await Self.load(key, known: saved[key], read: read, written: written)
            // Forgotten in the meantime. Another load can be running for it by now.
            if Task.isCancelled { return nil }
            loading[key] = nil
            keep(found, for: key)
            return found?.picture
        }
        loading[key] = task
        return await task.value
    }

    func forget(_ isRemoved: (UUID) -> Bool) {
        for key in Array(loading.keys) where isRemoved(key.camera) { loading.removeValue(forKey: key)?.cancel() }
        for key in Array(saved.keys) where isRemoved(key.camera) { keep(nil, for: key) }
    }

    private func keep(_ picture: Saved?, for key: Key) {
        used.removeAll { $0 == key }
        saved[key] = picture
        guard picture != nil else { return }
        used.append(key)
        if used.count > limit { saved[used.removeFirst()] = nil }
    }

    /// Off the main actor, so that reading and decoding don't hold up scrolling.
    @concurrent
    nonisolated private static func load(
        _ key: Key, known: Saved?, read: @Sendable (UUID, Int) -> Data?, written: @Sendable (UUID, Int) -> Date?
    ) async -> Saved? {
        let date = written(key.camera, key.channel)
        if let known, date != nil, known.written == date { return known }
        guard let jpeg = read(key.camera, key.channel), let image = small(jpeg) else { return nil }
        return Saved(picture: Picture(image: image), written: date)
    }

    /// As large as a clip's picture. A camera's own can have 8 megapixels.
    nonisolated static func small(_ jpeg: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: ClipFrame.longestSide,
        ] as CFDictionary)
    }
}
