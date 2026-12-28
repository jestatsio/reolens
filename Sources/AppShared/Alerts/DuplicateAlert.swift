import Foundation
import UserNotifications

/// A Mac can get one event twice: its own cameras tell it, and so does the
/// iCloud push of the always-on Mac. The alert that is there first stays.
///
/// The Mac's notification extension compiles this file too, so it uses
/// nothing else from AppShared.
enum DuplicateAlert {
    /// `AlertCooldown.interval`: a Mac shows no second alert of a kind sooner.
    static let window: TimeInterval = 30

    /// The extension's title for a record that sums up many events.
    static let burstTitle = "Activity burst detected"

    struct Alert: Sendable {
        let identifier: String
        let title: String
        let thread: String
        let time: TimeInterval?

        init(identifier: String, content: UNNotificationContent) {
            self.identifier = identifier
            title = content.title
            thread = content.threadIdentifier
            // `EventNotifier.userInfoEventTimeKey`
            time = content.userInfo["eventTime"] as? TimeInterval
        }

        /// Whether this alert says nothing that `other` doesn't. A summary of
        /// many events adds nothing to one of them, but not the other way around.
        func repeats(_ other: Alert) -> Bool {
            guard identifier != other.identifier, !thread.isEmpty, thread == other.thread,
                  let time, let otherTime = other.time, abs(time - otherTime) < window else { return false }
            return title == other.title || title == burstTitle
        }
    }

    /// Puts an alert in Notification Center without a banner or a sound.
    static func quiet(_ content: UNMutableNotificationContent) {
        content.sound = nil
        content.interruptionLevel = .passive
    }

    /// The app's alerts in Notification Center, also when the extension asks.
    static func delivered() async -> [Alert] {
        await withCheckedContinuation { continuation in
            delivered { continuation.resume(returning: $0) }
        }
    }

    static func delivered(_ done: @escaping @Sendable ([Alert]) -> Void) {
        UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
            done(notifications.map { Alert(identifier: $0.request.identifier, content: $0.request.content) })
        }
    }
}
