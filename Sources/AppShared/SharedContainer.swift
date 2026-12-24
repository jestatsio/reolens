import CoreGraphics
import Foundation
import ImageIO
import OSLog
import Synchronization

private let log = Logger(subsystem: "com.reolens.app", category: "shared-container")

/// Device-local shared App-Group container, used by the main app to publish
/// the snapshot + recent-event metadata that the WidgetKit extension and the
/// in-flight motion-event Live Activity read.
///
/// All reads and writes go through this type — no widget or activity
/// extension ever opens a CloudKit container, talks to a camera, or touches
/// the Keychain. AGENTS.md §5 (no telemetry, no remote storage) and §16
/// (widgets + Live Activities) state the invariants this type enforces.
public enum SharedContainer {

    public static let groupIdentifier = "group.com.reolens.Reolens"

    // MARK: - Locations

    /// Root of the App-Group container, or `nil` if entitlements are missing
    /// (which happens on ad-hoc / dev builds without the App-Group entry —
    /// see [App/Reolens.dev.entitlements] for the carve-out).
    public static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)
    }

    /// Array of `LatestSnapshot` records.
    private static let snapshotsName = "LatestSnapshots.plist"

    /// Capped array of `RecentMotionEvent`s.
    private static let eventsName = "RecentMotionEvents.plist"

    /// Directory `digests/` — one `<yyyy-MM-dd>.json` per day.
    public static var digestsDirectory: URL? { containerURL?.appending(path: "digests") }

    /// Directory `snapshots/` — small jpegs keyed by camera UUID for widget reads.
    public static var snapshotImagesDirectory: URL? { containerURL?.appending(path: "snapshots") }

    /// Directory `activity-assets/` — per-Live-Activity trigger-frame jpegs,
    /// purged at 4 h or on activity dismiss. AGENTS.md §16: frames never
    /// leave the device.
    public static var activityAssetsDirectory: URL? { containerURL?.appending(path: "activity-assets") }

    // MARK: - Records

    public struct LatestSnapshot: Codable, Sendable, Hashable {
        public let cameraID: UUID
        public let channel: Int
        public let cameraName: String
        public let lastUpdated: Date
        public let imageRelativePath: String?   // relative to `snapshotImagesDirectory`
        public let lastMotionAt: Date?

        public init(
            cameraID: UUID,
            channel: Int,
            cameraName: String,
            lastUpdated: Date,
            imageRelativePath: String?,
            lastMotionAt: Date?
        ) {
            self.cameraID = cameraID
            self.channel = channel
            self.cameraName = cameraName
            self.lastUpdated = lastUpdated
            self.imageRelativePath = imageRelativePath
            self.lastMotionAt = lastMotionAt
        }
    }

    public struct RecentMotionEvent: Codable, Sendable, Hashable {
        public let id: UUID
        public let cameraID: UUID
        public let channel: Int
        public let cameraName: String
        public let timestamp: Date
        public let aiTags: [String]
        public let triggerFrameRelativePath: String?

        public init(
            id: UUID,
            cameraID: UUID,
            channel: Int,
            cameraName: String,
            timestamp: Date,
            aiTags: [String],
            triggerFrameRelativePath: String?
        ) {
            self.id = id
            self.cameraID = cameraID
            self.channel = channel
            self.cameraName = cameraName
            self.timestamp = timestamp
            self.aiTags = aiTags
            self.triggerFrameRelativePath = triggerFrameRelativePath
        }
    }

    public struct DailyDigestRecord: Codable, Sendable, Hashable {
        /// Local midnight of the *day being summarized*.
        public let day: Date
        public let totalEvents: Int
        public let perCameraCounts: [PerCameraCount]
        public let perTagCounts: [String: Int]
        public let peakHour: Int
        /// 24-entry hourly histogram (index 0 = 00:00 local hour).
        public let hourlyBuckets: [Int]

        public init(
            day: Date,
            totalEvents: Int,
            perCameraCounts: [PerCameraCount],
            perTagCounts: [String: Int],
            peakHour: Int,
            hourlyBuckets: [Int]
        ) {
            self.day = day
            self.totalEvents = totalEvents
            self.perCameraCounts = perCameraCounts
            self.perTagCounts = perTagCounts
            self.peakHour = peakHour
            self.hourlyBuckets = hourlyBuckets
        }

        public struct PerCameraCount: Codable, Sendable, Hashable {
            public let cameraName: String
            public let count: Int
            public init(cameraName: String, count: Int) {
                self.cameraName = cameraName
                self.count = count
            }
        }
    }

    // MARK: - Snapshot list

    /// Saves a camera's latest picture for the widgets, in place of its last one.
    /// False when the camera was removed here: a picture can take seconds to arrive.
    @discardableResult
    public static func saveSnapshot(
        _ jpegData: Data, cameraID: UUID, channel: Int, cameraName: String, in container: URL? = containerURL
    ) throws -> Bool {
        guard let container else { return false }
        return try removed.withLock { removed in
            guard !removed.contains(cameraID) else { return false }
            let list = container.appending(path: snapshotsName)
            var snapshots = try saved(LatestSnapshot.self, at: list)
            let old = snapshots.firstIndex { $0.cameraID == cameraID && $0.channel == channel }.map { snapshots.remove(at: $0) }
            try ensureContainerLayout(in: container)
            let filename = "\(cameraID.uuidString)_ch\(channel).jpg"
            try jpegData.write(to: container.appending(path: "snapshots/\(filename)"), options: .atomic)
            snapshots.append(LatestSnapshot(
                cameraID: cameraID, channel: channel, cameraName: cameraName,
                lastUpdated: .now, imageRelativePath: filename, lastMotionAt: old?.lastMotionAt))
            try write(snapshots, to: list)
            return true
        }
    }

    /// Notes when a camera last saw something. Does nothing for one without a picture.
    public static func saveLastMotion(
        _ date: Date, cameraID: UUID, channel: Int, in container: URL? = containerURL
    ) throws {
        guard let list = container?.appending(path: snapshotsName) else { return }
        try removed.withLock { _ in
            var snapshots = try saved(LatestSnapshot.self, at: list)
            guard let i = snapshots.firstIndex(where: { $0.cameraID == cameraID && $0.channel == channel }) else { return }
            let old = snapshots[i]
            snapshots[i] = LatestSnapshot(
                cameraID: cameraID, channel: channel, cameraName: old.cameraName,
                lastUpdated: old.lastUpdated, imageRelativePath: old.imageRelativePath, lastMotionAt: date)
            try write(snapshots, to: list)
        }
    }

    public static func readLatestSnapshots(in container: URL? = containerURL) -> [LatestSnapshot] {
        // safe: widget surface — empty fallback is the right UX. Bad
        // bytes get overwritten by the next successful main-app write.
        guard let url = container?.appending(path: snapshotsName) else { return [] }
        return (try? saved(LatestSnapshot.self, at: url)) ?? []
    }

    /// The picture at `url`, never larger than asked for: an extension has little
    /// memory, and a camera's picture can be 4K. Nil when it can't be read.
    static func picture(at url: URL, longestSide: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ] as CFDictionary)
    }

    // MARK: - Removed cameras

    /// The cameras the person removed on this device and that aren't back in the list.
    /// A picture or an alert of one can still be on its way. Only in memory, because
    /// none arrives after a restart.
    ///
    /// Its lock is held from reading a list until it is written back, so two parts of
    /// the app can't undo each other's change. Widgets only read, and every write
    /// replaces the whole file, so they need no lock.
    private static let removed = Mutex<Set<UUID>>([])

    /// From now on nothing is saved for this camera. `forgetCameras` deletes the rest.
    static func cameraWasRemoved(_ id: UUID) {
        removed.withLock { _ = $0.insert(id) }
    }

    /// These cameras are in the list, maybe again: another device can bring one back.
    static func camerasAreListed(_ ids: [UUID]) {
        removed.withLock { $0.subtract(ids) }
    }

    /// Deletes what the widgets have of cameras removed here, at once. Of others that
    /// aren't `listed`, deletes only what is older than 7 days: a list can be old or
    /// another one, so a missing camera may still be in use, but then it gets new
    /// pictures. True when something went.
    @discardableResult
    static func forgetCameras(
        except listed: Set<UUID>? = nil, now: Date = .now, in container: URL? = containerURL
    ) -> Bool {
        guard let container else { return false }
        return removed.withLock { removed in
            func isOver(_ id: UUID, _ date: Date) -> Bool {
                if removed.contains(id) { return true }
                guard let listed else { return false }
                return !listed.contains(id) && now.timeIntervalSince(date) > 7 * 24 * 60 * 60
            }
            var changed = false
            /// What stays, or nil when that can't be told or saved.
            func clean<Entry: Codable>(_ name: String, _ goes: (Entry) -> Bool) -> [Entry]? {
                let url = container.appending(path: name)
                guard let entries = try? saved(Entry.self, at: url) else { return nil }
                let rest = entries.filter { !goes($0) }
                guard rest.count < entries.count else { return entries }
                guard (try? write(rest, to: url)) != nil else { return nil }
                changed = true
                return rest
            }
            _ = clean(eventsName) { (event: RecentMotionEvent) in isOver(event.cameraID, event.timestamp) }
            guard let snapshots = clean(snapshotsName, { (entry: LatestSnapshot) in isOver(entry.cameraID, entry.lastUpdated) })
            else { return changed }

            // A picture without an entry is never shown, so its age doesn't matter.
            let folder = container.appending(path: "snapshots")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                guard let id = UUID(uuidString: String(name.prefix(36))), isOver(id, .distantPast),
                      !snapshots.contains(where: { $0.imageRelativePath == name }),
                      (try? FileManager.default.removeItem(at: folder.appending(path: name))) != nil else { continue }
                changed = true
            }
            return changed
        }
    }

    // MARK: - Recent motion events

    /// Append an event and rotate the file to keep at most `cap` entries
    /// (newest-first). Inside `EventNotifier` we call this on every motion
    /// fire so widgets stay fresh without re-querying.
    public static func appendMotionEvent(
        _ event: RecentMotionEvent, cap: Int = 50, in container: URL? = containerURL
    ) throws {
        guard let container else { return }
        try removed.withLock { removed in
            guard !removed.contains(event.cameraID) else { return }
            let list = container.appending(path: eventsName)
            let events = try [event] + saved(RecentMotionEvent.self, at: list)
            try ensureContainerLayout(in: container)
            try write(Array(events.prefix(cap)), to: list)
        }
    }

    public static func readRecentMotionEvents(in container: URL? = containerURL) -> [RecentMotionEvent] {
        // safe: widget surface — empty fallback is the right UX. Bad
        // bytes get overwritten by the next successful main-app write.
        guard let url = container?.appending(path: eventsName) else { return [] }
        return (try? saved(RecentMotionEvent.self, at: url)) ?? []
    }

    // MARK: - Daily digests

    public static func writeDailyDigest(_ digest: DailyDigestRecord) throws {
        guard let dir = digestsDirectory else { return }
        try ensureContainerLayout(in: containerURL)
        let filename = Self.digestFilename(for: digest.day)
        let url = dir.appending(path: filename)
        let data = try Self.jsonEncoder.encode(digest)
        try data.write(to: url, options: .atomic)
        // Cap to ~30 days. Iterate, sort by name (yyyy-MM-dd sorts
        // lexicographically), delete excess.
        try pruneDigests(keeping: 30)
    }

    public static func readMostRecentDigest() -> DailyDigestRecord? {
        guard let dir = digestsDirectory else { return nil }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let sorted = names.sorted().reversed()
        for name in sorted {
            let url = dir.appending(path: name)
            if let data = try? Data(contentsOf: url),
               let digest = try? Self.jsonDecoder.decode(DailyDigestRecord.self, from: data) {
                return digest
            }
        }
        return nil
    }

    static func digestFilename(for day: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day) + ".json"
    }

    private static func pruneDigests(keeping max: Int) throws {
        guard let dir = digestsDirectory else { return }
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let sorted = names.sorted()  // ascending — oldest first
        if sorted.count <= max { return }
        let excess = sorted.prefix(sorted.count - max)
        for name in excess {
            try? fm.removeItem(at: dir.appending(path: name))
        }
    }

    // MARK: - Live-Activity assets

    /// Write a JPEG to `activity-assets/<eventID>.jpg` and return the file URL.
    /// Frames are purged by `purgeStaleActivityAssets` at the activity's
    /// auto-dismiss boundary so a flood of motion events doesn't grow the
    /// container unbounded.
    public static func writeActivityFrame(eventID: UUID, jpegData: Data) throws -> URL? {
        guard let dir = activityAssetsDirectory else { return nil }
        try ensureContainerLayout(in: containerURL)
        let url = dir.appending(path: "\(eventID.uuidString).jpg")
        try jpegData.write(to: url, options: .atomic)
        return url
    }

    public static func purgeStaleActivityAssets(olderThan ttlSeconds: TimeInterval = 4 * 60 * 60) {
        guard let dir = activityAssetsDirectory else { return }
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-ttlSeconds)
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in urls {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantFuture
            if modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    // MARK: - Internals

    private static let plistEncoder: PropertyListEncoder = {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        return e
    }()

    private static let plistDecoder = PropertyListDecoder()

    private static let jsonEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let jsonDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// The entries at `url`: none without a file, and none when its bytes are bad,
    /// because the next write replaces those. Throws when it can't be read right
    /// now, so nobody saves a shorter list over it.
    private static func saved<Entry: Decodable>(_ type: Entry.Type, at url: URL) throws -> [Entry] {
        guard let data = try Data.saved(at: url) else { return [] }
        return (try? plistDecoder.decode([Entry].self, from: data)) ?? []
    }

    private static func write<Entry: Encodable>(_ entries: [Entry], to url: URL) throws {
        try plistEncoder.encode(entries).write(to: url, options: .atomic)
    }

    private static func ensureContainerLayout(in container: URL?) throws {
        for name in ["snapshots", "activity-assets", "digests"] {
            guard let dir = container?.appending(path: name) else { continue }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

// MARK: - Cameras widget

extension SharedContainer.LatestSnapshot {
    /// Names one camera, also inside a hub. Widgets on people's Home Screens hold it, so it can't change.
    public var widgetID: String { "\(cameraID.uuidString)_ch\(channel)" }

    /// The system refuses a picture of about 1.07 million pixels, and the widget then
    /// keeps its old one. With 1,000 on the longest side every shape fits.
    public func picture(longestSide: Int = 1000) -> CGImage? {
        guard let imageRelativePath, let folder = SharedContainer.snapshotImagesDirectory else { return nil }
        return SharedContainer.picture(at: folder.appending(path: imageRelativePath), longestSide: longestSide)
    }
}

extension [SharedContainer.LatestSnapshot] {
    /// By name, like Finder. Cameras with the same name keep their order.
    public var sortedByName: Self {
        sorted {
            let order = $0.cameraName.localizedStandardCompare($1.cameraName)
            return order == .orderedSame ? $0.widgetID < $1.widgetID : order == .orderedAscending
        }
    }

    /// The camera with this id, nil when it is gone. Without an id, the first by name.
    /// Up to 0.10 the id was the hub's, for each of its cameras: then its lowest channel.
    public func camera(_ id: String?) -> Element? {
        guard let id else { return sortedByName.first }
        return first { $0.widgetID == id } ?? filter { $0.cameraID.uuidString == id }.min { $0.channel < $1.channel }
    }

    /// The cameras with these ids, in that order, each once and without the ones that
    /// are gone. Without any ids, the first ones by name.
    public func chosen(_ ids: [String], limit: Int = 6) -> Self {
        let list = ids.isEmpty ? sortedByName : ids.enumerated().compactMap { i, id in
            ids.firstIndex(of: id) == i ? first { $0.widgetID == id } : nil
        }
        return Array(list.prefix(limit))
    }

    /// Columns that give up to six cameras the most room.
    public func widgetColumns(isTall: Bool) -> Int {
        isTall ? (count > 3 ? 2 : 1) : (count > 4 ? 3 : Swift.min(Swift.max(count, 1), 2))
    }
}
