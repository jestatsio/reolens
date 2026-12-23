import AVFoundation
import ReolensCore

/// Longest side of a still taken from a clip. Smaller than a snapshot because
/// several are sent at once.
let framePixels = 1280
let maxFrames = 8

/// `count` JPEG stills spread evenly over a clip, with their times in seconds.
func recordingFrames(in file: URL, count: Int) async throws -> (duration: Double, frames: [(seconds: Double, jpeg: Data)]) {
    let asset = AVURLAsset(url: file)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: framePixels, height: framePixels)
    // Exact, or a clip with few keyframes returns the same picture repeatedly.
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    var frames: [(Double, Data)] = []
    let duration = (try? await asset.load(.duration).seconds) ?? 0
    for index in 0..<count where duration > 0 {
        let seconds = duration * (Double(index) + 0.5) / Double(count)
        // One damaged spot shouldn't lose the rest of the clip.
        guard let image = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image,
              let jpeg = jpegData(image) else { continue }
        frames.append((seconds, jpeg))
    }
    guard !frames.isEmpty else {
        throw APIError(code: "unreadable_clip", message: "No pictures could be read from that clip", status: 502)
    }
    return (duration, frames)
}
