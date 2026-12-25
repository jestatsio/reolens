import CoreGraphics
import Foundation
import ReolinkAPI

/// Describes a clip that the person has opened. Lists never do.
enum ClipDescription {
    /// Where the pictures are taken, as a part of the clip's length.
    static let positions = [0.2, 0.5, 0.8]

    /// Which detection counts when a clip has several.
    private static let order: [DetectionType] = [.person, .visitor, .face, .vehicle, .pet]

    /// The first sentence that may be shown, and what it is about.
    /// - Parameter picture: Asked for one position at a time, and no more after a sentence.
    @MainActor
    static func sentence(
        detections: [DetectionType], describer: EventDescriber = .shared,
        picture: @MainActor (_ position: Double) async -> CGImage?
    ) async -> (text: String, detection: DetectionType)? {
        guard let detection = order.first(where: detections.contains) else { return nil }
        for position in positions {
            if Task.isCancelled { return nil }
            guard let image = await picture(position), !Task.isCancelled else { continue }
            if let text = await describer.sentence(for: image, detection: detection) { return (text, detection) }
        }
        return nil
    }
}
