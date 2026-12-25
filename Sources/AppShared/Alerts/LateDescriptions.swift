import CloudKit
import Foundation

/// Gets the AI descriptions that reached iCloud after their alert did. An alert
/// waits 3 seconds at most, and a slow text is added to its record later.
public actor LateDescriptions {
    /// Hands over the alerts from after `since`, one page at a time.
    typealias Pages = @Sendable (_ since: Date, _ page: @Sendable ([MotionEvent]) async -> Void) async throws -> Void

    static let lastFetchKey = "com.reolens.aiDescriptions.lastFetch"
    /// Late text belongs to an alert from before it.
    private static let overlap: TimeInterval = 600

    struct NoICloud: Error {}

    /// The date of the last fetch, wherever it is kept.
    struct LastFetch: Sendable {
        let get: @Sendable () -> Date?
        let set: @Sendable (Date?) -> Void

        static let onDevice = LastFetch(
            get: { UserDefaults.standard.object(forKey: LateDescriptions.lastFetchKey) as? Date },
            set: { UserDefaults.standard.set($0, forKey: LateDescriptions.lastFetchKey) }
        )
    }

    public static let shared = LateDescriptions(
        store: EventDescriptions.shared, isOn: { DescriptionSwitch.isOnNow }, lastFetch: .onDevice
    ) { since, page in
        guard ICloudState.current == .ready else { throw NoICloud() }
        typealias Key = MotionEvent.RecordKey
        try await CKContainer(identifier: "iCloud.com.reolens.Reolens").privateCloudDatabase.motionEvents(
            NSPredicate(format: "%K > %@", Key.timestamp, since as NSDate),
            // Without the pictures.
            keys: [Key.cameraID, Key.channel, Key.cameraName, Key.detection, Key.timestamp, Key.aiDescription]
        ) { records in await page(records.compactMap { MotionEvent(record: $0) }) }
    }

    private let store: EventDescriptions
    private let isOn: @Sendable () -> Bool
    private let lastFetch: LastFetch
    private let pages: Pages
    private var running: Task<Void, Never>?
    /// Goes up each time the saved text is deleted.
    private var generation = 0

    init(store: EventDescriptions, isOn: @escaping @Sendable () -> Bool, lastFetch: LastFetch, pages: @escaping Pages) {
        self.store = store
        self.isOn = isOn
        self.lastFetch = lastFetch
        self.pages = pages
    }

    /// A second call while one runs waits for the first. Errors are silent: the text
    /// is an extra, and the next call asks for the same alerts again.
    public func fetch(now: Date = Date()) async {
        if let running { return await running.value }
        let task = Task { await run(now: now) }
        running = task
        await task.value
        running = nil
    }

    /// The next fetch asks for all 30 days. For when the saved text is deleted.
    func startOver() {
        generation += 1
        lastFetch.set(nil)
    }

    private func run(now: Date) async {
        guard isOn() else { return }
        let started = generation
        let oldest = now.addingTimeInterval(-EventDescriptions.kept)
        let since = max(oldest, lastFetch.get()?.addingTimeInterval(-Self.overlap) ?? oldest)
        do {
            try await pages(since) { [store] events in
                await store.add(events.compactMap { EventDescription($0) }, now: now)
            }
        } catch {
            return
        }
        // Turned off on the way, some of the text is gone or was never saved.
        guard isOn(), generation == started else { return }
        lastFetch.set(now)
    }
}
