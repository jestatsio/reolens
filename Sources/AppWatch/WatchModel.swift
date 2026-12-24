import Foundation
import Observation
import ReolinkAPI

/// What the iPhone sent last. Kept in memory only: the system holds the
/// latest package and delivers it again when the Watch app next runs.
@MainActor @Observable
final class WatchModel {
    private(set) var payload: WatchPayload?      // nil until something arrives

    func apply(_ data: Data?) {
        guard let data, let received = try? WatchPayload(encoded: data) else { return }
        payload = received
    }

    /// The last 24 hours, newest first.
    func recentEvents(now: Date = Date()) -> [WatchPayload.Event] {
        let cutoff = now.addingTimeInterval(-24 * 60 * 60)
        return (payload?.events ?? [])
            .filter { $0.date >= cutoff }
            .sorted { $0.date > $1.date }
    }
}
