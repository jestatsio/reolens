import Foundation
import ReolinkAPI

/// 0.5.1 — Produces a short "what happened today" summary across the
/// hub's recordings from the clip and detection counts, and from the
/// saved AI descriptions. Apple's on-device model used to write it,
/// but it invented details the counts didn't support.
///
/// Inputs are the day's `SearchFile`s grouped by camera and the user's
/// per-camera labels; output is a one-line headline + up to 3 bullet
/// points.
public actor EventSummarizer {
    public static let shared = EventSummarizer()

    public struct CameraSummary: Sendable, Hashable {
        public let cameraID: UUID
        public let channel: Int
        public let cameraName: String
        public let totalClips: Int
        public let triggers: [DetectionType: Int]

        public init(
            cameraID: UUID,
            channel: Int,
            cameraName: String,
            totalClips: Int,
            triggers: [DetectionType: Int]
        ) {
            self.cameraID = cameraID
            self.channel = channel
            self.cameraName = cameraName
            self.totalClips = totalClips
            self.triggers = triggers
        }
    }

    public struct DailyDigest: Sendable, Hashable {
        public let headline: String
        public let bulletPoints: [String]
        public let source: Source

        public enum Source: String, Sendable, Hashable {
            /// With descriptions that Apple's on-device model wrote.
            case foundationModels
            /// Written from the counts.
            case fallback
        }

        public init(headline: String, bulletPoints: [String], source: Source) {
            self.headline = headline
            self.bulletPoints = bulletPoints
            self.source = source
        }
    }

    public init() {}

    /// Produce a digest for the given day's recordings, grouped by
    /// camera. A camera with descriptions of that day shows them
    /// instead of its count.
    public func summarize(
        day: Date,
        perCamera: [CameraSummary],
        descriptions: [EventDescription] = [],
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) async -> DailyDigest {
        let when = Self.name(of: day, now: now, calendar: calendar)
        let totalClips = perCamera.reduce(0) { $0 + $1.totalClips }
        guard totalClips > 0 else {
            return DailyDigest(headline: "No activity \(when).", bulletPoints: [], source: .fallback)
        }
        let ofDay = descriptions.onDay(day, calendar: calendar)
        var isDescribed = false
        let busiest = perCamera
            .filter { $0.totalClips > 0 }
            .sorted { $0.totalClips > $1.totalClips }
            .prefix(3)
            .map { camera in
                let own = ofDay.filter { $0.cameraID == camera.cameraID && $0.channel == camera.channel }
                if own.isEmpty { return "\(camera.cameraName): \(camera.totalClips)" }
                isDescribed = true
                return "\(camera.cameraName): \(Self.sentences(own))"
            }
        let clips = "\(totalClips) clip\(totalClips == 1 ? "" : "s") \(when)"
        let detections = isDescribed ? "" : Self.detections(perCamera)
        return DailyDigest(
            headline: detections.isEmpty ? "\(clips)." : "\(clips): \(detections).",
            bulletPoints: busiest,
            source: isDescribed ? .foundationModels : .fallback
        )
    }

    // MARK: - Descriptions

    /// Up to three different ones, newest first.
    nonisolated static func sentences(_ descriptions: [EventDescription]) -> String {
        var seen: Set<String> = []
        return descriptions
            .sorted { $0.time > $1.time }
            .map(\.text)
            .filter { seen.insert($0.lowercased()).inserted }
            .prefix(3)
            .joined(separator: ". ")
    }

    /// One line per camera. The one with the most descriptions comes first.
    nonisolated static func lines(_ descriptions: [EventDescription]) -> [String] {
        struct Camera: Hashable {
            let id: UUID
            let channel: Int
        }
        return Dictionary(grouping: descriptions) { Camera(id: $0.cameraID, channel: $0.channel) }.values
            .map { own in
                // Its newest name.
                let name = own.max { $0.time < $1.time }?.cameraName ?? ""
                return (count: own.count, line: "\(name): \(sentences(own))")
            }
            .sorted { ($0.count, $1.line) > ($1.count, $0.line) }
            .map(\.line)
    }

    // MARK: - Counts

    /// "2 vehicles, 1 person", the most frequent first.
    private static func detections(_ perCamera: [CameraSummary]) -> String {
        var totals: [DetectionType: Int] = [:]
        for camera in perCamera { totals.merge(camera.triggers, uniquingKeysWith: +) }
        return totals
            .filter { $0.value > 0 }
            // Equal counts always in the same order.
            .sorted { ($0.value, $1.key.label) > ($1.value, $0.key.label) }
            .prefix(3)
            .map { "\($0.value) \(noun(for: $0.key, isOne: $0.value == 1))" }
            .joined(separator: ", ")
    }

    private static func noun(for detection: DetectionType, isOne: Bool) -> String {
        switch detection {
        case .motion: isOne ? "motion event" : "motion events"
        case .person: isOne ? "person" : "people"
        case .vehicle: isOne ? "vehicle" : "vehicles"
        case .pet: isOne ? "animal" : "animals"
        case .face: isOne ? "face" : "faces"
        case .packageDelivery: isOne ? "package" : "packages"
        case .visitor: isOne ? "visitor" : "visitors"
        case .other: isOne ? "other event" : "other events"
        }
    }

    /// "today", "yesterday" or "on December 3".
    private static func name(of day: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "yesterday"
        }
        return "on \(day.formatted(.dateTime.month(.wide).day()))"
    }
}
