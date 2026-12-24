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
}
