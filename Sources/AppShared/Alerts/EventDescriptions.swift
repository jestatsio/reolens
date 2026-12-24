import Foundation
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.Reolens", category: "EventDescriptions")

/// One sentence about one alert's picture.
public struct EventDescription: Codable, Sendable, Hashable {
    public let cameraID: UUID
    public let channel: Int
    public let cameraName: String
    public let detection: DetectionType
    public let time: Date
    public let text: String

    public init(cameraID: UUID, channel: Int, cameraName: String, detection: DetectionType, time: Date, text: String) {
        self.cameraID = cameraID
        self.channel = channel
        self.cameraName = cameraName
        self.detection = detection
        self.time = time
        self.text = text
    }

    fileprivate struct Identity: Hashable {
        let cameraID: UUID
        let channel: Int
        let detection: DetectionType
        let second: Int
    }

    fileprivate var identity: Identity {
        Identity(cameraID: cameraID, channel: channel, detection: detection,
                 second: Int(time.timeIntervalSince1970.rounded(.down)))
    }
}

/// The only place a device keeps description text: one file in the App Group
/// container, kept 30 days. Device-local, and never logged.
public actor EventDescriptions {
    /// Kept in memory only when the App Group container is unavailable.
    public static let shared = EventDescriptions(
        file: SharedContainer.containerURL?.appending(path: "event-descriptions.v1.json"),
        isOn: { DescriptionSwitch.isOnNow }
    )

    public static let didChange = Notification.Name("com.reolens.eventDescriptionsDidChange")

    static let kept: TimeInterval = 30 * 86_400

    private let file: URL?
    private let isOn: @Sendable () -> Bool
    private var cache: [EventDescription]?

    init(file: URL?, isOn: @escaping @Sendable () -> Bool) {
        self.file = file
        self.isOn = isOn
    }

    /// Newest first. Empty while the switch is off.
    public func all(now: Date = Date()) -> [EventDescription] {
        guard isOn() else { return [] }
        return load().filter { now.timeIntervalSince($0.time) <= Self.kept }
    }

    public func add(_ new: [EventDescription], now: Date = Date()) {
        guard isOn(), !new.isEmpty else { return }
        var byIdentity: [EventDescription.Identity: EventDescription] = [:]
        for item in load() + new { byIdentity[item.identity] = item }
        let items = byIdentity.values
            .filter { now.timeIntervalSince($0.time) <= Self.kept }
            .sorted { $0.time > $1.time }
        cache = items
        save(items)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    public func deleteAll() {
        cache = []
        if let file, FileManager.default.fileExists(atPath: file.path) {
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                log.error("Failed to delete saved descriptions: \(error.localizedDescription, privacy: .public)")
            }
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func load() -> [EventDescription] {
        if let cache { return cache }
        var items: [EventDescription] = []
        if let file, FileManager.default.fileExists(atPath: file.path) {
            do {
                items = try JSONDecoder().decode([EventDescription].self, from: Data(contentsOf: file))
            } catch {
                // No error detail: a decoding error can quote the file.
                log.error("Failed to read saved descriptions; starting fresh")
            }
        }
        cache = items
        return items
    }

    private func save(_ items: [EventDescription]) {
        guard let file else { return }
        do {
            // shortcut: rewrites the whole file on each save, move to SQLite if a setup passes about 10,000 descriptions a month
            try JSONEncoder().encode(items).write(to: file, options: .atomic)
        } catch {
            log.error("Failed to save descriptions: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension [EventDescription] {
    /// The nearest one within 10 seconds of an alert.
    public func text(cameraID: UUID, channel: Int, detection: DetectionType, near time: Date) -> String? {
        func distance(_ item: EventDescription) -> TimeInterval { abs(item.time.timeIntervalSince(time)) }
        return filter {
            $0.cameraID == cameraID && $0.channel == channel && $0.detection == detection && distance($0) <= 10
        }
        .min { distance($0) < distance($1) }?.text
    }

    public func text(for alert: NotificationRecord) -> String? {
        guard let tag = alert.detectionTag,
              let detection = DetectionType(rawValue: tag) ?? DetectionType.fromReolinkString(tag)
        else { return nil }
        return text(cameraID: alert.cameraID, channel: alert.channel, detection: detection, near: alert.timestamp)
    }

    /// The earliest one inside a clip's time range.
    public func text(cameraID: UUID, channel: Int, from start: Date, to end: Date) -> String? {
        filter { $0.cameraID == cameraID && $0.channel == channel && $0.time >= start && $0.time <= end }
            .min { $0.time < $1.time }?.text
    }

    public func onDay(_ day: Date, calendar: Calendar) -> [EventDescription] {
        filter { calendar.isDate($0.time, inSameDayAs: day) }
    }
}
