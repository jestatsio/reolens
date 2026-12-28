import Foundation
import UserNotifications

/// A Mac can get one event twice: its own cameras tell it, and so does the
/// iCloud push of the always-on Mac. The first one to show it notes that in
/// the App Group, and the other one stays quiet. Notification Center can't
/// tell: it doesn't list an alert the person dismissed, or one that came
/// while Reolens was in front.
///
/// The Mac's notification extension compiles this file too, so it uses
/// nothing else from AppShared.
enum DuplicateAlert {
    /// `AlertCooldown.interval`: a Mac shows no second alert of a kind sooner.
    static let window: TimeInterval = 30

    /// How long after the app's own alert a push may come without a camera
    /// and still count as shown. The app is running then, so it most likely
    /// alerted about the same event.
    static let unnamedWindow: TimeInterval = 60

    static let key = "alerts.shown"
    private static let limit = 50
    private static let lock = NSLock()

    struct Shown: Codable, Equatable {
        let title: String
        let thread: String
        let time: TimeInterval
        let byApp: Bool
    }

    static var appGroup: UserDefaults? { UserDefaults(suiteName: "group.com.reolens.Reolens") }

    /// Notes that this alert is about to show, or returns false if its event
    /// was shown already.
    /// shortcut: the lock covers one process, so if the app and the extension
    /// ask in the same instant, both alerts show.
    static func claim(
        _ content: UNNotificationContent, byApp: Bool, now: Date = .now, in defaults: UserDefaults? = appGroup
    ) -> Bool {
        guard let defaults else { return true }
        return lock.withLock {
            let shown = read(defaults)
            guard let alert = note(content, byApp: byApp) else {
                return !shown.contains { $0.byApp && abs(now.timeIntervalSince1970 - $0.time) < unnamedWindow }
            }
            // Alerts from the same side are spaced by its own cooldown.
            let isKnown = shown.contains {
                $0.byApp != byApp && $0.thread == alert.thread && $0.title == alert.title && abs($0.time - alert.time) < window
            }
            if !isKnown { write(shown + [alert], defaults) }
            return !isKnown
        }
    }

    /// Takes a claim back when the alert couldn't be shown after all.
    static func forget(_ content: UNNotificationContent, byApp: Bool, in defaults: UserDefaults? = appGroup) {
        guard let defaults else { return }
        lock.withLock { write(read(defaults).filter { $0 != note(content, byApp: byApp) }, defaults) }
    }

    /// Puts an alert in Notification Center without a banner or a sound. The
    /// extension can't drop one, so the app removes it later.
    static func quiet(_ content: UNMutableNotificationContent) {
        content.sound = nil
        content.interruptionLevel = .passive
    }

    /// Nil for an alert that doesn't say which camera it is about.
    private static func note(_ content: UNNotificationContent, byApp: Bool) -> Shown? {
        // `EventNotifier.userInfoEventTimeKey`
        guard !content.threadIdentifier.isEmpty, let time = content.userInfo["eventTime"] as? TimeInterval else { return nil }
        return Shown(title: content.title, thread: content.threadIdentifier, time: time, byApp: byApp)
    }

    private static func read(_ defaults: UserDefaults) -> [Shown] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Shown].self, from: $0) } ?? []
    }

    private static func write(_ shown: [Shown], _ defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(shown.suffix(limit)), forKey: key)
    }
}
