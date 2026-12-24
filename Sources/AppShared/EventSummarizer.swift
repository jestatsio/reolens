import Foundation
import ReolinkAPI

/// 0.5.1 — Produces a short "what happened today" summary across the
/// hub's recordings from the clip and detection counts. Apple's
/// on-device model used to write it, but it invented details the
/// counts didn't support.
///
/// Inputs are the day's `SearchFile`s grouped by camera and the user's
/// per-camera labels; output is a one-line headline + up to 3 bullet
/// points.
public actor EventSummarizer {
    public static let shared = EventSummarizer()

    public struct CameraSummary: Sendable, Hashable {
        public let cameraID: UUID
        public let cameraName: String
        public let totalClips: Int
        public let triggers: [DetectionType: Int]

        public init(
            cameraID: UUID,
            cameraName: String,
            totalClips: Int,
            triggers: [DetectionType: Int]
        ) {
            self.cameraID = cameraID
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
            /// Written by Apple's on-device model. Nothing produces
            /// this now.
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

    /// Cache key — a digest is stable as long as the inputs are stable.
    private struct CacheKey: Hashable {
        let day: Date
        let cameraIDs: [UUID]
        let totalClips: Int
    }

    private var cache: [CacheKey: DailyDigest] = [:]

    public init() {}

    /// Produce a digest for the given day's recordings, grouped by
    /// camera. Re-uses a cached result when the same set of inputs has
    /// been summarized before.
    public func summarize(
        day: Date,
        perCamera: [CameraSummary]
    ) async -> DailyDigest {
        let key = CacheKey(
            day: Calendar.current.startOfDay(for: day),
            cameraIDs: perCamera.map(\.cameraID).sorted(),
            totalClips: perCamera.reduce(0) { $0 + $1.totalClips }
        )
        if let hit = cache[key] { return hit }

        let digest = fallbackDigest(perCamera: perCamera)
        cache[key] = digest
        return digest
    }

    public func clearCache() { cache.removeAll() }

    // MARK: - Counts

    /// `internal` + `nonisolated` so tests can call it directly.
    nonisolated func fallbackDigest(perCamera: [CameraSummary]) -> DailyDigest {
        let totalClips = perCamera.reduce(0) { $0 + $1.totalClips }
        guard totalClips > 0 else {
            return DailyDigest(
                headline: "No activity today.",
                bulletPoints: [],
                source: .fallback
            )
        }
        var triggerTotals: [DetectionType: Int] = [:]
        for cam in perCamera {
            for (k, v) in cam.triggers {
                triggerTotals[k, default: 0] += v
            }
        }
        let topTriggers = triggerTotals
            .sorted { $0.value > $1.value }
            .prefix(3)
            .map { "\($0.value) \($0.key.label.lowercased())" }
        let headline: String = {
            if topTriggers.isEmpty {
                return "\(totalClips) clip\(totalClips == 1 ? "" : "s") today."
            }
            return "\(totalClips) clip\(totalClips == 1 ? "" : "s") today: " + topTriggers.joined(separator: ", ") + "."
        }()
        let busiest = perCamera
            .filter { $0.totalClips > 0 }
            .sorted { $0.totalClips > $1.totalClips }
            .prefix(3)
            .map { "\($0.cameraName): \($0.totalClips)" }
        return DailyDigest(
            headline: headline,
            bulletPoints: busiest,
            source: .fallback
        )
    }
}
