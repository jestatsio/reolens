#if os(macOS)
import CloudKit
import Foundation
import OSLog
import Synchronization

/// Deletes alert records, with their pictures, from the user's private iCloud
/// 30 days after the alert. Nothing else deletes them, and there is no undo:
/// `mayDelete` is the whole rule, and anything it can't tell means no.
///
/// macOS only: the always-on Mac writes these records, so it also clears them.
public enum AlertCleanup {
    static let keep: TimeInterval = 30 * 86_400
    static let lastRunKey = "com.reolens.alertCleanup.lastRun"
    private static let log = Logger(subsystem: "com.reolens.Reolens", category: "AlertCleanup")

    /// What the rule needs to know about a record.
    struct Candidate: Sendable, Equatable {
        let id: CKRecord.ID
        let type: String
        let cameraID: UUID?
        /// When the alert happened, by the clock of the Mac that sent it.
        let time: Date?
        /// When iCloud received it, by its own clock.
        let created: Date?
    }

    /// Hands over the records from before `before`, one page at a time.
    typealias Pages = @Sendable (_ before: Date, _ page: @Sendable ([Candidate]) async throws -> Void) async throws -> Void

    /// The records don't say which Mac wrote them, so a camera in this Mac's
    /// list is what makes one its own.
    static func mayDelete(_ record: Candidate, cameras: Set<UUID>, now: Date) -> Bool {
        guard record.type == MotionEvent.recordType,
              let cameraID = record.cameraID, cameras.contains(cameraID),
              let time = record.time, let created = record.created else { return false }
        let limit = now.addingTimeInterval(-keep)
        return time < limit && created < limit
    }

    /// Every record that comes back is checked again with `mayDelete`, whatever
    /// iCloud was asked for. An error stops the run.
    static func run(
        cameras: Set<UUID>, deviceTime: Date, serverTime: Date,
        pages: Pages, delete: @escaping @Sendable ([CKRecord.ID]) async throws -> Void
    ) async throws {
        // The earlier clock: a Mac with a wrong date must not delete anything early.
        let now = min(deviceTime, serverTime)
        // Read to the end before deleting. iCloud's cursor is an offset into a fresh
        // search, so each page deleted on the way would hide another one.
        let read = Mutex<[[Candidate]]>([])
        try await pages(now.addingTimeInterval(-keep)) { page in read.withLock { $0.append(page) } }
        let old = read.withLock { $0 }
        let due = old.map { page in page.filter { mayDelete($0, cameras: cameras, now: now) }.map(\.id) }
        log.info("Alerts over 30 days old in iCloud: \(old.joined().count), deleting \(due.joined().count)")
        for ids in due {
            for start in stride(from: 0, to: ids.count, by: 200) {
                try await delete(Array(ids[start..<min(start + 200, ids.count)]))
            }
        }
    }

    /// Call it after a heartbeat reached iCloud. `serverTime` is iCloud's date of
    /// that heartbeat. Runs at most once a day, by that date, also after an error.
    @MainActor
    static func runIfDue(
        cameras: Set<UUID>, serverTime: Date, deviceTime: Date = Date(), defaults: UserDefaults = .standard,
        account: String? = CloudKitAccountIdentityGuard.currentIdentityHash(),
        clean: @MainActor (Set<UUID>, _ deviceTime: Date, _ serverTime: Date) async throws -> Void = deleteFromICloud
    ) async {
        // An empty list can also mean that it hasn't loaded yet.
        guard !cameras.isEmpty,
              defaults.bool(forKey: AppPreferences.runAsHubKey),
              defaults.bool(forKey: MotionEventRelaySettings.publisherEnabledKey),
              CloudKitAccountIdentityGuard.decide(defaults: defaults, liveHash: account) == .allow else { return }
        if let lastRun = defaults.object(forKey: lastRunKey) as? Date,
           serverTime.timeIntervalSince(lastRun) < 86_400 { return }
        defaults.set(serverTime, forKey: lastRunKey)
        do {
            try await clean(cameras, deviceTime, serverTime)
        } catch {
            log.warning("Deleting old alerts stopped until tomorrow: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
        }
    }

    private static func deleteFromICloud(cameras: Set<UUID>, deviceTime: Date, serverTime: Date) async throws {
        let db = CKContainer(identifier: "iCloud.com.reolens.Reolens").privateCloudDatabase
        try await run(cameras: cameras, deviceTime: deviceTime, serverTime: serverTime) { before, page in
            let old = NSPredicate(format: "%K < %@", MotionEvent.RecordKey.timestamp, before as NSDate)
            // System fields, such as the creation date, come back whatever `keys` says.
            try await db.motionEvents(old, keys: [MotionEvent.RecordKey.cameraID, MotionEvent.RecordKey.timestamp]) {
                try await page($0.map(Candidate.init))
            }
        } delete: { ids in
            let (_, results) = try await db.modifyRecords(saving: [], deleting: ids, atomically: false)
            // One refused record must not keep the ones after it in iCloud. It is tried again the next day.
            var refusals: [any Error] = []
            for case .failure(let error) in results.values where (error as? CKError)?.code != .unknownItem {
                refusals.append(error)
            }
            if let first = refusals.first {
                log.warning("iCloud kept \(refusals.count) old alerts: \(ConnectErrorDetail.codes(for: first), privacy: .public)")
            }
        }
    }
}

extension AlertCleanup.Candidate {
    init(_ record: CKRecord) {
        self.init(
            id: record.recordID,
            type: record.recordType,
            cameraID: (record[MotionEvent.RecordKey.cameraID] as? String).flatMap(UUID.init(uuidString:)),
            time: record[MotionEvent.RecordKey.timestamp] as? Date,
            created: record.creationDate
        )
    }
}
#endif
