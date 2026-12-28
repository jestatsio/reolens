import Foundation
import UserNotifications
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.app", category: "digest-scheduler")

/// The daily summary: a reminder at the time the person chose, and the counts of yesterday.
/// Nothing is saved. The widget and `DigestDetailView` count the alerts in the App Group
/// when they show them, so they are always about yesterday.
///
/// `UNCalendarNotificationTrigger` sends the reminder, also when the app isn't running.
public actor DigestScheduler {

    public static let shared = DigestScheduler()

    /// Notification category — the system pairs the tap-handling
    /// routine in `NotificationTapDelegate` with this string.
    public static let notificationCategory = "reolens.digest"
    public static let scheduledRequestID = "com.reolens.overnightDigest.daily"

    private init() {}

    /// Schedules the reminder as set, or removes it. Call it at launch and after a change
    /// in Settings.
    public func reconcileSchedule() async {
        removeSavedSummaries()
        let settings = OvernightDigestSettings()
        if !settings.enabled {
            await cancelScheduledNotification()
            return
        }
        await scheduleDailyNotification(hour: settings.hourOfDay)
    }

    /// Before 0.11, summaries were files. Nothing reads them any more.
    private func removeSavedSummaries() {
        guard let folder = SharedContainer.containerURL?.appending(path: "digests") else { return }
        // Usually there is none.
        try? FileManager.default.removeItem(at: folder)
    }

    /// Yesterday's summary. Widgets call this, too.
    public static func yesterday(now: Date = .now) -> SharedContainer.DailyDigestRecord? {
        digest(of: SharedContainer.readRecentMotionEvents(), before: now)
    }

    /// The summary of the day before `now`.
    static func digest(
        of events: [SharedContainer.RecentMotionEvent], before now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> SharedContainer.DailyDigestRecord? {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) else { return nil }
        let inputs = events.map {
            DigestBuilder.InputEvent(
                cameraID: $0.cameraID, cameraName: $0.cameraName, detection: Self.kind($0.aiTags.first), timestamp: $0.timestamp)
        }
        return DigestBuilder.build(day: yesterday, events: inputs, calendar: calendar)
    }

    /// The same name for what was seen, whichever device noted the alert.
    private static func kind(_ tag: String?) -> String {
        guard let tag else { return DetectionType.motion.rawValue }
        return DetectionType.fromReolinkString(tag)?.rawValue ?? tag
    }

    // MARK: - Scheduling

    private func scheduleDailyNotification(hour: Int) async {
        let center = UNUserNotificationCenter.current()
        await cancelScheduledNotification()

        // Register the digest notification category once. Tap
        // handling routes through `NotificationTapDelegate` —
        // see `EventNotifier.swift`.
        let category = UNNotificationCategory(
            identifier: Self.notificationCategory,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        // Keep existing categories intact — fetch + union rather
        // than replace.
        let existing = await center.notificationCategories()
        center.setNotificationCategories(existing.union([category]))

        var components = DateComponents()
        components.hour = min(max(hour, 0), 23)
        components.minute = 0
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)

        let content = UNMutableNotificationContent()
        content.title = "Daily Summary"
        content.body = "\(Pointer.tap) to see what your cameras saw yesterday."
        content.sound = .default
        content.categoryIdentifier = Self.notificationCategory
        content.targetContentIdentifier = EventNotifier.mainWindowID

        let request = UNNotificationRequest(
            identifier: Self.scheduledRequestID,
            content: content,
            trigger: trigger
        )
        do {
            try await center.add(request)
            log.info("Digest scheduled daily at \(hour):00 local")
        } catch {
            log.warning("Couldn't schedule digest: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func cancelScheduledNotification() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.scheduledRequestID])
    }
}
