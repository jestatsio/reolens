import CoreGraphics
import Foundation
import FoundationModels
import ImageIO

public enum DescriptionAvailability: Sendable, Equatable {
    case available, appleIntelligenceOff, gettingReady, notSupported
}

/// Apple's on-device model. Never use the Private Cloud Compute model here: it sends the picture to Apple.
public struct OnDeviceModel: PictureReader {
    public init() {}

    @Generable enum Subject: String { case person, people, car, truck, bus, motorcycle, bicycle, dog, cat, bird, package, none }

    @Generable struct Reading {
        @Guide(description: "The main thing actually visible in the picture. Use none if there is no person, vehicle, animal or package.")
        var subject: Subject
        @Guide(description: "What it is visibly doing, 2 to 6 words, such as 'standing by a door' or 'parked'. Do not repeat the subject.")
        var action: String
    }

    static let instructions = """
        You report what a home security camera picture shows, for a short alert.
        The camera's detection label is often wrong. Trust only the picture.
        Never use words about age, sex or ethnicity. Do not guess.
        """

    public static var availability: DescriptionAvailability {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available: return model.capabilities.contains(.vision) ? .available : .notSupported
        case .unavailable(.appleIntelligenceNotEnabled): return .appleIntelligenceOff
        case .unavailable(.modelNotReady): return .gettingReady
        case .unavailable: return .notSupported
        }
    }

    public func read(_ picture: CGImage, tag: String) async throws -> PictureReading {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: Self.instructions)
        session.prewarm()   // Not only for speed: without it the model answers differently than measured.
        let reading = try await session.respond(generating: Reading.self, options: GenerationOptions(samplingMode: .greedy)) {
            "The camera detected: \(tag)."
            Attachment(picture)
        }.content
        return PictureReading(subject: DescriptionSubject(rawValue: reading.subject.rawValue) ?? .none, action: reading.action)
    }

    /// The picture as measured: 640 pixels wide.
    public static func picture(from jpeg: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = size[kCGImagePropertyPixelWidth] as? Double, let height = size[kCGImagePropertyPixelHeight] as? Double,
              width > 0 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640 * max(1, height / width),
        ] as CFDictionary)
    }
}
