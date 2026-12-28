import Foundation
import ReolinkAPI

/// What Activity lists and what a tap opens, apart from the view so that tests reach it.
enum ActivityFeed {
    struct Day: Identifiable, Equatable {
        let day: Date
        let records: [NotificationRecord]
        var id: Date { day }
    }

    /// The camera behind an alert. Without `clipAt` it opens on live video.
    struct Target: Hashable, Identifiable {
        let selection: SidebarSelection
        let clipAt: Date?
        var id: Self { self }

        /// The same for the whole app, as after a tap on a notification.
        var focus: AppIntentFocus.Target {
            let device = selection.deviceID, channel = selection.channel ?? 0
            if let clipAt { return .recording(deviceID: device, channelID: channel, at: clipAt) }
            return .liveChannel(deviceID: device, channelID: channel)
        }
    }

    /// The latest alerts from cameras, for the menu bar. One thing often alerts several
    /// times in a row, so each camera and kind counts once a minute.
    static func recent(_ records: [NotificationRecord], limit: Int = 20) -> [NotificationRecord] {
        struct Key: Hashable { let camera: Camera.ID; let kind: DetectionType }
        var shown: [NotificationRecord] = [], last: [Key: Date] = [:]
        // The log is in the order the alerts were sent, which a description can delay.
        for record in records.sorted(by: { $0.timestamp > $1.timestamp }) {
            guard shown.count < limit else { break }
            guard let kind = record.kind else { continue }
            let key = Key(camera: record.channelKey, kind: kind)
            if let newer = last[key], newer.timeIntervalSince(record.timestamp) < 60 { continue }
            last[key] = record.timestamp
            shown.append(record)
        }
        return shown
    }

    struct Camera: Identifiable, Equatable {
        /// Not the camera's ID alone: all cameras on a hub share that.
        let id: CameraNotificationPreferences.ChannelKey
        let name: String
    }

    struct Filter: Hashable {
        var camera: Camera.ID?
        /// What was seen.
        var kind: DetectionType?
        var status: NotificationRecord.DeliveryStatus?
        var source: NotificationRecord.Source?

        var isOn: Bool { self != Filter() }

        func matches(_ record: NotificationRecord) -> Bool {
            (camera == nil || camera == record.channelKey)
                && (kind == nil || kind == record.kind)
                && (status == nil || status == record.deliveryStatus)
                && (source == nil || source == record.source)
        }
    }

    /// Newest day first, and the newest alert first in each day.
    static func days(_ records: [NotificationRecord], calendar: Calendar = .current) -> [Day] {
        Dictionary(grouping: records) { calendar.startOfDay(for: $0.timestamp) }
            .map { Day(day: $0.key, records: $0.value.sorted { $0.timestamp > $1.timestamp }) }
            .sorted { $0.day > $1.day }
    }

    /// The cameras that `records`, newest first, came from. After a rename the newest name counts.
    static func cameras(in records: [NotificationRecord]) -> [Camera] {
        Dictionary(records.map { ($0.channelKey, $0.cameraName) }, uniquingKeysWith: { newest, _ in newest })
            .map { Camera(id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// What a tap opens, by the same one-minute rule as a tap on the notification.
    /// Nil for a camera that was removed, for a digest and for a test, also one
    /// that another device relayed.
    static func target(for record: NotificationRecord, cameras: [CameraEntry], now: Date = Date()) -> Target? {
        guard record.source == .local || record.source == .cloudKitSilentPush, record.detectionTag != "test",
              cameras.contains(where: { $0.id == record.cameraID }) else { return nil }
        let isNew = now.timeIntervalSince(record.timestamp) < EventNotifier.liveTapThreshold
        return Target(
            selection: .channel(deviceID: record.cameraID, channel: record.channel),
            clipAt: isNew ? nil : record.timestamp
        )
    }

    /// "now" until the clock moves on, then the time of day. The day is in the list's header.
    static func time(of record: NotificationRecord, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(record.timestamp, equalTo: now, toGranularity: .minute)
            ? "now" : record.timestamp.formatted(date: .omitted, time: .shortened)
    }

    /// A whole row for VoiceOver, icons included.
    static func spoken(_ record: NotificationRecord, description: String? = nil, time: String) -> String {
        var parts = [record.title, record.cameraName]
        if let description { parts += ["AI description", description] }
        parts += [time, record.deliveryStatus.userLabel]
        if record.source != .local { parts.append(record.source.shortLabel) }
        if record.tappedAt != nil { parts.append("Opened from notification") }
        return parts.joined(separator: ", ")
    }
}

extension NotificationRecord {
    fileprivate var channelKey: CameraNotificationPreferences.ChannelKey { .init(deviceID: cameraID, channel: channel) }

    /// What the camera saw. Nil for a test and for the daily summary.
    var kind: DetectionType? {
        guard source == .local || source == .cloudKitSilentPush, detectionTag != "test" else { return nil }
        // Plain motion has no tag. One that this version doesn't know is still something.
        return detectionTag.map { DetectionType.fromReolinkString($0) ?? .other } ?? .motion
    }
}
