import Foundation
import Observation
import OSLog
import ReolinkAPI

let log = Logger(subsystem: "com.reolens.Reolens", category: "Watch")

/// What the iPhone sent last. Kept in memory only: the system holds the
/// latest package and delivers it again when the Watch app next runs.
@MainActor @Observable
final class WatchModel {
    private(set) var payload: WatchPayload?      // nil until something arrives

    func apply(_ data: Data?) {
        guard let data else { return }
        do {
            payload = try WatchPayload(encoded: data)
        } catch {
            log.error("Couldn't read what the iPhone sent: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The last 24 hours, newest first.
    func recentEvents(now: Date = Date()) -> [WatchPayload.Event] {
        let cutoff = now.addingTimeInterval(-24 * 60 * 60)
        return (payload?.events ?? [])
            .filter { $0.date >= cutoff }
            .sorted { $0.date > $1.date }
    }

    /// What the camera saw last and when, as in "Person, 2 min ago". Nil if it saw nothing.
    func lastSeen(by camera: WatchPayload.Camera, now: Date = Date()) -> String? {
        let event = recentEvents(now: now).first { $0.camera == camera.id }
        // The last motion can be from before the last 24 hours, or not have made an alert.
        guard let date = [event?.date, camera.lastMotionAt].compactMap(\.self).max() else { return nil }
        // The iPhone notes the motion a moment before or after the alert.
        let what = event.flatMap { date.timeIntervalSince($0.date) < 60 ? $0.title : nil } ?? DetectionType.motion.label
        if now.timeIntervalSince(date) < 60 { return "\(what), now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "\(what), \(formatter.localizedString(for: date, relativeTo: now))"
    }
}

extension WatchPayload.Event {
    /// "Person, Animal", or "Motion" when nothing says more.
    var title: String {
        let motion = DetectionType.motion.label
        let telling = labels.filter { $0 != motion }
        return telling.isEmpty ? motion : telling.joined(separator: ", ")
    }

    var systemImage: String {
        let kinds = labels.compactMap { label in DetectionType.allCases.first { $0.label == label } }
        return (kinds.first { $0 != .motion } ?? .motion).systemImage
    }
}
