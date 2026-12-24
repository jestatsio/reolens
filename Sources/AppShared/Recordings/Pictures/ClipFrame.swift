import AVFoundation
import Foundation
import ImageIO
import OSLog
import ReolinkAPI
import UniformTypeIdentifiers

private let log = Logger(subsystem: "com.reolens.app", category: "clip-pictures")

/// One picture from a clip, and what it cost to get.
struct ClipFrame: Sendable {
    let jpeg: Data
    /// From the camera. 0 for a clip on this device. Parts that were still loading when
    /// the picture was done count in full, so this can be too high, but not too low.
    let bytesLoaded: Int64
    /// How long it took.
    let seconds: TimeInterval

    /// Sharp in the widest column at 2x.
    static let longestSide = 640

    /// The clip's address holds the login token, and AVFoundation's and
    /// URLSession's own errors can quote it. This one says nothing about the clip.
    struct NoPicture: LocalizedError {
        var errorDescription: String? { "No picture could be read from this clip" }
    }

    /// The moment the picture shows: a fifth into the clip, at most 10 seconds.
    static func time(in duration: TimeInterval) -> TimeInterval {
        duration.isFinite ? min(duration / 5, 10) : 0
    }

    /// Reads a clip on this device from its file. Of any other clip, only the parts
    /// that the picture needs are loaded, and nothing of it stays here.
    /// Throws `NoPicture`, or `CancellationError` when the task is canceled.
    static func extract(from url: URL, camera: UUID) async throws -> ClipFrame {
        let start = ContinuousClock.now
        let loader: ChunkedResourceLoader?, asset: AVURLAsset
        if let file = url.isFileURL ? url : RecordingDownloader.cachedFile(for: url, camera: camera) {
            loader = nil
            asset = AVURLAsset(url: file)
        } else {
            let streaming = ChunkedResourceLoader(upstreamURL: url, camera: camera, keepsClip: false)
            loader = streaming
            asset = AVURLAsset(url: streaming.placeholderURL)
            asset.resourceLoader.setDelegate(streaming, queue: DispatchQueue(label: "com.reolens.clip-pictures"))
        }
        // The asset itself holds its delegate only weakly.
        defer { withExtendedLifetime(loader) {} }

        // Not Sendable, but `cancelAllCGImageGeneration()` is meant to be called while it works.
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longestSide, height: longestSide)
        // The nearest key frame will do. An exact moment needs all the frames before it too.
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        do {
            let image = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                // First, so that a camera that refuses is asked only once.
                _ = try await loader?.engine.awaitTotalSize()
                let duration = try await asset.load(.duration).seconds
                try Task.checkCancellation()
                return try await generator.image(at: CMTime(seconds: time(in: duration), preferredTimescale: 600)).image
            } onCancel: {
                generator.cancelAllCGImageGeneration()
                asset.cancelLoading()
                loader?.cancel()
            }
            guard let jpeg = Self.jpegData(image) else { throw NoPicture() }
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            await loader?.engine.cancelAll()
            // Read last: until `cancelAll()`, another part could still begin.
            let bytes = await loader?.engine.bytesRequested ?? 0
            return ClipFrame(jpeg: jpeg, bytesLoaded: bytes, seconds: seconds)
        } catch {
            // Waits for it, so that the scratch file is gone when this returns.
            await loader?.engine.cancelAll()
            if Task.isCancelled { throw CancellationError() }
            log.info("No picture from a clip: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            throw NoPicture()
        }
    }

    private static func jpegData(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
