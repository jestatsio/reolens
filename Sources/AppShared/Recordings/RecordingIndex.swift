import Foundation
import OSLog
import ReolinkAPI
import ReolinkBaichuan

private let log = Logger(subsystem: "com.reolens.app", category: "recording-index")

/// 0.6.0 — Cross-day index of recording metadata.
///
/// Indexes the last `retentionDays` days of recordings so the user can
/// run cross-day queries — "all packages this week", "vehicles between
/// these hours" — without hammering the hub with re-Searches. The
/// `RecordingsLoader` and `AllRecordingsLoader` feed this actor as a
/// side-effect of their normal work: no new network traffic is required
/// to populate the index; we just store what's already been fetched.
///
/// Schema deliberately small (`IndexedRecording`) so the file stays
/// tractable even with many channels × 30 days × dozens of recordings/day.
/// 30 cameras × 30 days × 200 recordings ≈ 180,000 rows × ~120 bytes ≈
/// ~22 MB — well within disk budget but enough that we keep an in-memory
/// `[DayKey: [IndexedRecording]]` cache to avoid linear scans.
///
/// Follows the same persistence shape as `NotificationHistory`:
/// versioned JSON file in the App Group container, lazy-load on first
/// access, atomic write via `.atomic` data-write.
public actor RecordingIndex {

    /// Default singleton wired to `recording-index.v1.json` in the App
    /// Group container.
    public static let shared = RecordingIndex()

    // MARK: - Public types

    /// One indexed recording row. Aggregates the CGI `Search` and the
    /// Baichuan `findAlarmVideo` views of the same underlying file —
    /// `detectionTags` is the union of both sources, so a query for
    /// `.person` matches whether the tag came from CGI or Baichuan.
    public struct IndexedRecording: Codable, Sendable, Hashable, Identifiable {
        public let cameraID: UUID
        public let cameraName: String
        public let channel: Int
        public let fileName: String
        public let start: Date
        public let end: Date
        public let detectionTags: Set<DetectionType>
        public let source: Source
        public var hasBookmark: Bool

        /// Composite id — `fileName` alone collides across channels.
        public var id: String {
            "\(cameraID.uuidString):\(channel):\(fileName)"
        }

        public enum Source: String, Codable, Sendable {
            case cgiSearch
            case findAlarmVideo
            case both
        }

        public init(
            cameraID: UUID,
            cameraName: String,
            channel: Int,
            fileName: String,
            start: Date,
            end: Date,
            detectionTags: Set<DetectionType>,
            source: Source,
            hasBookmark: Bool = false
        ) {
            self.cameraID = cameraID
            self.cameraName = cameraName
            self.channel = channel
            self.fileName = fileName
            self.start = start
            self.end = end
            self.detectionTags = detectionTags
            self.source = source
            self.hasBookmark = hasBookmark
        }
    }

    /// Query parameters. All optional + composable. An empty query
    /// returns every indexed recording (capped at `limit`).
    public struct Query: Sendable, Equatable {
        public var tagFilter: Set<DetectionType>
        public var dateRange: ClosedRange<Date>?
        public var cameraIDs: Set<UUID>
        public var limit: Int?

        public init(
            tagFilter: Set<DetectionType> = [],
            dateRange: ClosedRange<Date>? = nil,
            cameraIDs: Set<UUID> = [],
            limit: Int? = nil
        ) {
            self.tagFilter = tagFilter
            self.dateRange = dateRange
            self.cameraIDs = cameraIDs
            self.limit = limit
        }
    }

    // MARK: - State

    private let storeURL: URL?
    private let errors: AppErrorRecorder
    private let retentionDays: Int
    /// In-memory cache. Keyed by start-of-day so per-day refills are
    /// trivially indexable. Each entry's value is a flat array of all
    /// indexed recordings for that day.
    private var byDay: [Date: [IndexedRecording]] = [:]
    private var loaded: Bool = false
    private var reportedUnreadable = false

    public init(
        storeURL: URL? = RecordingIndex.defaultStoreURL(),
        retentionDays: Int = 30,
        errors: AppErrorRecorder = .shared
    ) {
        self.storeURL = storeURL
        self.errors = errors
        self.retentionDays = retentionDays
    }

    public static func defaultStoreURL() -> URL? {
        SharedContainer.containerURL?.appending(path: "recording-index.v1.json")
    }

    // MARK: - Ingestion

    /// Ingest a batch of CGI `Search` results for one (camera, day).
    /// **Idempotent**: re-ingesting the same camera+day replaces only
    /// that camera's entries — other cameras' entries for the same day
    /// are untouched. Use the `BaichuanAlarmVideoFile` overload to
    /// enrich existing entries with AI tags.
    public func ingest(
        _ files: [SearchFile],
        cameraID: UUID,
        cameraName: String,
        channel: Int,
        day: Date
    ) {
        guard ensureLoaded() else { return }
        let dayKey = Calendar.current.startOfDay(for: day)
        var existing = byDay[dayKey] ?? []
        // Remove this camera+channel's prior entries for the day so
        // re-ingestion doesn't double-count.
        existing.removeAll { $0.cameraID == cameraID && $0.channel == channel }
        existing += Self.rows(files, cameraID: cameraID, cameraName: cameraName, channel: channel)
        byDay[dayKey] = existing
        purgeOldDays()
        persist()
    }

    /// Adds only the clips that aren't in the index yet. The others keep the kinds that
    /// `mergeAlarmVideos` has added to them.
    func add(_ files: [SearchFile], cameraID: UUID, cameraName: String, channel: Int, day: Date) {
        guard ensureLoaded() else { return }
        let dayKey = Calendar.current.startOfDay(for: day)
        let existing = byDay[dayKey] ?? []
        let known = Set(existing.filter { $0.cameraID == cameraID && $0.channel == channel }.map(\.fileName))
        let new = Self.rows(files.filter { !known.contains($0.name) }, cameraID: cameraID, cameraName: cameraName, channel: channel)
        guard !new.isEmpty else { return }
        byDay[dayKey] = existing + new
        purgeOldDays()
        persist()
    }

    private static func rows(_ files: [SearchFile], cameraID: UUID, cameraName: String, channel: Int) -> [IndexedRecording] {
        files.compactMap { file in
            guard let start = file.startDate, let end = file.endDate else { return nil }
            return IndexedRecording(
                cameraID: cameraID,
                cameraName: cameraName,
                channel: channel,
                fileName: file.name,
                start: start,
                end: end,
                detectionTags: Set(file.triggers),
                source: .cgiSearch
            )
        }
    }

    /// Merge Baichuan alarm-video AI tags into existing CGI Search
    /// entries for the same (camera, day). Matching is by filename
    /// first, then by time-range overlap — mirrors the loader's
    /// three-tier `effectiveDetections` pipeline. Idempotent.
    public func mergeAlarmVideos(
        _ alarmVideos: [BaichuanAlarmVideoFile],
        cameraID: UUID,
        channel: Int,
        day: Date
    ) {
        guard ensureLoaded() else { return }
        let dayKey = Calendar.current.startOfDay(for: day)
        guard var rows = byDay[dayKey], !rows.isEmpty else {
            // Nothing to merge into yet — Baichuan landed before CGI.
            // The next `ingest(_:cameraID:channel:day:)` will re-trigger
            // tag attribution via the loader, so dropping here is safe.
            return
        }
        var changed = false
        for i in rows.indices where rows[i].cameraID == cameraID && rows[i].channel == channel {
            let row = rows[i]
            let matches = alarmVideos.filter { av in
                if av.fileName == row.fileName { return true }
                guard let avStart = av.startDate, let avEnd = av.endDate else { return false }
                return avStart < row.end && avEnd > row.start
            }
            guard !matches.isEmpty else { continue }
            var tags = row.detectionTags
            for av in matches {
                tags.formUnion(av.detections)
            }
            if tags != row.detectionTags {
                rows[i] = IndexedRecording(
                    cameraID: row.cameraID,
                    cameraName: row.cameraName,
                    channel: row.channel,
                    fileName: row.fileName,
                    start: row.start,
                    end: row.end,
                    detectionTags: tags,
                    source: row.source == .cgiSearch ? .both : row.source,
                    hasBookmark: row.hasBookmark
                )
                changed = true
            }
        }
        if changed {
            byDay[dayKey] = rows
            persist()
        }
    }

    // MARK: - Queries

    /// Run a query. Empty filters → "everything within retention".
    /// Returns newest-first, capped at `limit` if specified.
    public func query(_ q: Query = Query()) -> [IndexedRecording] {
        ensureLoaded()
        let days = relevantDays(for: q.dateRange)
        var results: [IndexedRecording] = []
        for day in days {
            guard let rows = byDay[day] else { continue }
            for row in rows where matches(row, query: q) {
                results.append(row)
            }
        }
        results.sort { $0.start > $1.start }
        if let limit = q.limit { results = Array(results.prefix(limit)) }
        return results
    }

    private func relevantDays(for range: ClosedRange<Date>?) -> [Date] {
        guard let range else {
            return byDay.keys.sorted(by: >)
        }
        let cal = Calendar.current
        let lo = cal.startOfDay(for: range.lowerBound)
        let hi = cal.startOfDay(for: range.upperBound)
        return byDay.keys
            .filter { $0 >= lo && $0 <= hi }
            .sorted(by: >)
    }

    private func matches(_ row: IndexedRecording, query: Query) -> Bool {
        if !query.tagFilter.isEmpty,
           row.detectionTags.intersection(query.tagFilter).isEmpty {
            return false
        }
        if !query.cameraIDs.isEmpty, !query.cameraIDs.contains(row.cameraID) {
            return false
        }
        if let range = query.dateRange {
            if row.start < range.lowerBound || row.start > range.upperBound {
                return false
            }
        }
        return true
    }

    /// Total row count across all indexed days. Mainly for telemetry +
    /// the "Index now" button's progress display.
    public func count() -> Int {
        ensureLoaded()
        return byDay.values.reduce(0) { $0 + $1.count }
    }

    /// Days currently indexed, newest-first. Useful for the index-
    /// status section in Settings.
    public func indexedDays() -> [Date] {
        ensureLoaded()
        return byDay.keys.sorted(by: >)
    }

    /// Wipe the index, also one that can't be read. Nothing in the app calls
    /// this yet.
    public func clear() {
        loaded = true
        byDay.removeAll()
        persist()
    }

    /// Mark a recording as bookmarked. Called from the bookmark store
    /// so the search results can show a bookmark chip without a join.
    public func setBookmark(
        cameraID: UUID,
        channel: Int,
        fileName: String,
        hasBookmark: Bool
    ) {
        ensureLoaded()
        var changed = false
        for (day, rows) in byDay {
            var updated = rows
            for i in updated.indices
                where updated[i].cameraID == cameraID
                    && updated[i].channel == channel
                    && updated[i].fileName == fileName {
                if updated[i].hasBookmark != hasBookmark {
                    updated[i].hasBookmark = hasBookmark
                    changed = true
                }
            }
            if changed { byDay[day] = updated }
        }
        if changed { persist() }
    }

    // MARK: - Persistence

    private func purgeOldDays() {
        let cutoff = Calendar.current.startOfDay(
            for: Date().addingTimeInterval(-Double(retentionDays * 86_400))
        )
        let removed = byDay.keys.filter { $0 < cutoff }
        for day in removed { byDay.removeValue(forKey: day) }
    }

    /// False when the index is there but can't be read. Then nothing is kept
    /// or saved, and the next call tries again. The failure shows in
    /// Diagnostics Center, once.
    @discardableResult
    private func ensureLoaded() -> Bool {
        if loaded { return true }
        if let url = storeURL {
            do {
                let file = try Self.decoder.decodeSaved(RecordingIndexFile.self, at: url)
                if let file, file.version != RecordingIndexFile.currentVersion {
                    throw VersionedCodableError.versionMismatch(found: file.version, expected: RecordingIndexFile.currentVersion)
                }
                byDay = Dictionary(grouping: file?.rows ?? []) { Calendar.current.startOfDay(for: $0.start) }
            } catch {
                log.error("Couldn't read the recording index: \(error.localizedDescription, privacy: .public)")
                if !reportedUnreadable {
                    reportedUnreadable = true
                    errors.recordUnreadable(url, error, context: "recordingIndex.load")
                }
                return false
            }
            purgeOldDays()
        }
        loaded = true
        return true
    }

    private func persist() {
        guard let url = storeURL else { return }
        let rows = byDay.values.flatMap { $0 }
        let file = RecordingIndexFile(
            version: RecordingIndexFile.currentVersion,
            rows: rows
        )
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try Self.encoder.encode(file)
            try data.write(to: url, options: .atomic)
        } catch {
            log.error("Failed to persist recording index: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

// MARK: - File format

/// Versioned on-disk envelope. Bumping `currentVersion` plus adding a
/// migration closure handles breaking schema changes; additive field
/// changes don't require a bump because `IndexedRecording` is Codable
/// with defaults.
struct RecordingIndexFile: Codable, Sendable {
    var version: Int
    var rows: [RecordingIndex.IndexedRecording]

    static let currentVersion: Int = 1
}
