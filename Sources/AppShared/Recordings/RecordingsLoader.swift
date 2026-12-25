import Foundation
import OSLog
import ReolinkAPI
import ReolinkBaichuan

private let log = Logger(subsystem: "com.reolens.app", category: "recordings-loader")

/// 0.6.0 — `RecordingsLoader` owns the network orchestration + derived
/// state that used to live as 12 `@State` variables on each of the two
/// `RecordingsView` files (macOS 1,430 LOC and iOS 789 LOC, virtually
/// identical reload logic).
///
/// Responsibilities:
/// - Run the main → sub stream Search sequence, serialized to dodge
///   Home Hub Pro's `rcv failed` (-17) collision on concurrent Search
///   commands. A main Search that is refused all the same runs once more.
/// - Kick off the Baichuan `findAlarmVideo` and CGI `GetEvents`
///   enrichment passes in parallel once main has returned.
/// - Cancel stale reloads via a monotonically increasing generation
///   counter — rapid date flips never publish previous-day data on top
///   of the latest reload.
/// - Memoize `effectiveDetections(for:)` (the three-tier triggers →
///   Baichuan overlap → live aiEventLog fallback) by `SearchFile.id` so
///   the view doesn't re-walk the alarm-video list on every render.
///
/// Stays in the view: UI-only state — the filter, the alert that opened it,
/// sheet/popover bindings. The view consumes
/// `loader.files` etc. via `@Observable` change notifications.
@MainActor
@Observable
public final class RecordingsLoader {
    // MARK: - Phases

    public enum LoadPhase: Sendable, Equatable {
        case idle
        case loading
        case ready
        case error(String)
    }

    // MARK: - Inputs

    /// View-driven input. The view should bind this to its date
    /// picker, then call `reload()` from `.task(id: loader.selectedDate)`.
    /// Mutating this property alone does **not** trigger a reload —
    /// the explicit `reload()` keeps the contract simple and avoids
    /// racing detached `Task`s with the view's own task.
    public var selectedDate: Date

    // MARK: - Outputs

    public private(set) var files: [SearchFile] = []
    /// The day that `files` belong to. The last day's stay until the new ones are there.
    private(set) var filesDay: Date?
    /// Low clip and kinds of each clip, from when the Low clips were looked up. After a
    /// reload of the same day, those from before stay until the new ones are there.
    private(set) var details: [SearchFile.ID: ClipDetails] = [:]
    public private(set) var subFiles: [SearchFile] = []
    public private(set) var alarmVideoEntries: [BaichuanAlarmVideoFile] = []
    public private(set) var eventLog: [HubEvent] = []
    public private(set) var eventsUnsupported: Bool = false
    public private(set) var alarmVideoLoading: Bool = false
    public private(set) var phase: LoadPhase = .idle
    /// Whether the search for the Low clips of `files` still runs.
    private(set) var subFilesLoading = false
    /// Whether a Low clip or a kind can still be added to `details`.
    var isLoadingDetails: Bool { subFilesLoading || alarmVideoLoading }
    public private(set) var lastRawResponse: String?

    /// True iff the view should display the spinner. The main Search
    /// drives this flag; once main resolves, the spinner clears and
    /// background enrichment (sub, GetEvents, findAlarmVideo) populates
    /// rows in-place.
    public var isLoading: Bool {
        if case .loading = phase { return true }
        return false
    }

    public var errorMessage: String? {
        if case .error(let message) = phase { return message }
        return nil
    }

    // MARK: - Dependencies

    private let source: any RecordingsDataSource
    private let channel: Int
    private let channelUID: String?
    /// Read by each `reload()`, so it can change while the screen is open.
    var captureRawResponses = false
    var waitWhileBusy: @MainActor () async -> Void = { await RecordingsLoader.waitForBusyHub() }
    /// 0.6.0 — Identity used by cross-day ingestion. Optional so
    /// existing call sites can adopt the loader without simultaneously
    /// turning on the index; when nil the loader skips index writes.
    private let cameraID: UUID?
    private let cameraName: String
    private let index: RecordingIndex?

    // MARK: - Generation guard

    /// Bumped on every `reload()`. Background enrichment tasks compare
    /// their snapshot of `currentGeneration` to this value before
    /// publishing — a stale reload (rapid date flip) is dropped on the
    /// floor rather than overwriting the latest day's data.
    private var currentGeneration: Int = 0
    /// The Low clips and the alarms of the day. They wait in the hub's line for searches,
    /// where those of a day that nobody looks at anymore would hold up the next one.
    @ObservationIgnored private var lookups: [Task<Void, Never>] = []
    /// Only the last of two that overlap may set `details`.
    private var detailsRevision = 0

    // MARK: - Memoization

    /// Per-file detection cache keyed by `SearchFile.id`. Invalidated
    /// whenever the inputs that feed `effectiveDetections(for:)` change
    /// (file list, alarm-video list, event log, or live aiEventLog).
    private var detectionCache: [String: [DetectionType]] = [:]

    // MARK: - Init

    public init(
        source: any RecordingsDataSource,
        channel: Int,
        channelUID: String? = nil,
        initialDate: Date = Date(),
        cameraID: UUID? = nil,
        cameraName: String = "",
        index: RecordingIndex? = nil
    ) {
        self.source = source
        self.channel = channel
        self.channelUID = channelUID
        self.cameraID = cameraID
        self.cameraName = cameraName
        self.index = index
        self.selectedDate = initialDate
    }

    // MARK: - Public API

    /// Trigger a fresh reload for `selectedDate`. Cancels any prior
    /// reload's published writes via the generation counter, then runs
    /// the canonical main → sub + parallel-enrichment sequence.
    public func reload() async {
        cancel()
        let generation = currentGeneration

        phase = .loading
        // Don't clear `files` here — the view keeps showing the prior
        // day while we fetch, then atomically swaps when main returns.
        // Clearing would induce a flicker on every date flip.

        let connected = await source.ensureConnectedBeforeFetch()
        guard generation == currentGeneration else { return }
        guard connected else {
            publishError(
                "Camera isn't connected yet — try again once the live view is up.",
                generation: generation
            )
            return
        }

        guard let (start, end) = Self.searchWindow(for: selectedDate) else {
            publish(generation: generation) {
                self.files = []
                self.filesDay = Calendar.current.startOfDay(for: self.selectedDate)
                self.phase = .ready
            }
            return
        }

        // Main Search — user-blocking. Once this resolves, the row list
        // can render and we drop the loading flag. Enrichment continues
        // in the background and decorates rows in-place.
        func searchMain() async -> RecordingsSearchOutcome {
            await source.search(
                channel: channel,
                streamType: "main",
                start: start,
                end: end,
                captureRaw: captureRawResponses
            )
        }
        var mainOutcome = await searchMain()
        guard generation == currentGeneration else { return }
        // A hub does one search at a time. It can still be at the one for the
        // screen or day before, which only the app has given up on.
        if case .busy = mainOutcome {
            await waitWhileBusy()
            guard generation == currentGeneration, !Task.isCancelled else { return }
            mainOutcome = await searchMain()
            guard generation == currentGeneration else { return }
        }

        switch mainOutcome {
        case .success(let mainFiles, let raw, _):
            let sortedFiles = mainFiles.sorted {
                ($0.startDate ?? .distantPast) > ($1.startDate ?? .distantPast)
            }
            publish(generation: generation) {
                self.lastRawResponse = raw
                self.files = sortedFiles
                // Not `selectedDate`, which can be another day by now.
                if self.filesDay != start { self.details = [:] }
                self.filesDay = start
                // Sub & enrichment haven't fired yet — reset their
                // outputs so a date flip from a busy day to a quiet
                // day doesn't leave stale tags on rows.
                self.subFiles = []
                self.subFilesLoading = true
                self.alarmVideoEntries = []
                self.alarmVideoLoading = true
                if !self.eventsUnsupported {
                    self.eventLog = []
                }
                self.forgetDetections()
                self.phase = .ready
            }
            // 0.6.0 — Cross-day ingest. Fire-and-forget; the index is
            // an actor so writes are serialized internally. Skips when
            // `cameraID` wasn't supplied (call sites that haven't
            // opted in yet).
            ingestIntoIndex(sortedFiles, day: start)
        case .failure(let message), .busy(let message), .unreachable(let message):
            publishError(message, generation: generation)
            return
        }

        // Background enrichment — three parallel tasks. Each guards
        // its publication against the generation counter so a stale
        // reload never decorates the newer day's rows.
        let lowClips: Task<Void, Never> = Task { @MainActor [weak self] in
            await self?.loadSubStream(start: start, end: end, generation: generation)
        }
        Task { @MainActor [weak self] in
            await self?.loadEvents(start: start, end: end, generation: generation)
        }
        let alarms: Task<Void, Never> = Task { @MainActor [weak self] in
            await self?.loadAlarmVideos(start: start, end: end, generation: generation)
        }
        lookups = [lowClips, alarms]
    }

    /// Cancel any in-flight reload by bumping the generation. Already-
    /// scheduled `Task`s will detect the mismatch and drop their writes.
    /// The day's searches also leave the hub's line.
    public func cancel() {
        currentGeneration &+= 1
        for lookup in lookups { lookup.cancel() }
        lookups = []
    }

    /// Longer than most searches take.
    nonisolated static func waitForBusyHub() async {
        try? await Task.sleep(for: .seconds(2))
    }

    /// Find the sub-stream `SearchFile` whose time range overlaps the
    /// most with `file`. Stream chunkers can emit ±2–6s offset segment
    /// boundaries, so equality matching fails; longest-overlap wins.
    public func subFileMatch(for file: SearchFile) -> SearchFile? {
        Self.subFileMatch(for: file, in: subFiles)
    }

    /// Shared with `ClipDetails`. Of two that overlap equally long the earlier one wins,
    /// whatever order the camera lists them in.
    nonisolated static func subFileMatch(for file: SearchFile, in subFiles: [SearchFile]) -> SearchFile? {
        guard let mainStart = file.startDate, let mainEnd = file.endDate else { return nil }
        var best: (sub: SearchFile, start: Date, overlap: TimeInterval)?
        for sub in subFiles {
            guard let subStart = sub.startDate, let subEnd = sub.endDate else { continue }
            let lo = max(mainStart, subStart)
            let hi = min(mainEnd, subEnd)
            let overlap = hi.timeIntervalSince(lo)
            guard overlap > 0 else { continue }
            if let best {
                let isEarlier = (subStart, sub.name) < (best.start, best.sub.name)
                guard overlap > best.overlap || (overlap == best.overlap && isEarlier) else { continue }
            }
            best = (sub, subStart, overlap)
        }
        return best?.sub
    }

    /// Three-tier detection lookup, memoized by `SearchFile.id`.
    /// Order: `SearchFile.triggers` bitfield (when populated) →
    /// Baichuan `findAlarmVideo` entries overlapping the file's time
    /// range → live `aiEventLog` events overlapping → speculative
    /// CGI `GetEvents` probe response.
    public func effectiveDetections(for file: SearchFile) -> [DetectionType] {
        if let cached = detectionCache[file.id] { return cached }
        let computed = computeDetections(for: file)
        detectionCache[file.id] = computed
        return computed
    }

    /// Every Baichuan alarm-video entry whose time range overlaps `file`.
    /// Falls back to filename match when timestamps are missing.
    private nonisolated static func alarmVideos(_ entries: [BaichuanAlarmVideoFile], overlapping file: SearchFile) -> [BaichuanAlarmVideoFile] {
        guard let fileStart = file.startDate, let fileEnd = file.endDate else {
            return entries.filter { $0.fileName == file.name }
        }
        return entries.filter { av in
            if av.fileName == file.name { return true }
            guard let avStart = av.startDate, let avEnd = av.endDate else { return false }
            return avStart < fileEnd && avEnd > fileStart
        }
    }

    // MARK: - Internals

    private func computeDetections(for file: SearchFile) -> [DetectionType] {
        Self.detections(
            for: file, channel: channel, alarmVideos: alarmVideoEntries,
            liveEvents: source.currentAIEventLog, eventLog: eventLog
        )
    }

    /// What triggered `file`, from the first source that knows. Shared with
    /// the API's recording search and `ClipDetails`.
    nonisolated static func detections(
        for file: SearchFile,
        channel: Int,
        alarmVideos: [BaichuanAlarmVideoFile],
        liveEvents: [TimestampedAIEvent],
        eventLog: [HubEvent] = []
    ) -> [DetectionType] {
        if !file.triggers.isEmpty { return file.triggers }

        var matches: [DetectionType] = []
        var seen = Set<DetectionType>()

        for av in Self.alarmVideos(alarmVideos, overlapping: file) {
            for d in av.detections where seen.insert(d).inserted {
                matches.append(d)
            }
        }
        if !matches.isEmpty { return matches }

        guard let start = file.startDate, let end = file.endDate else { return [] }

        for event in liveEvents
            where event.channelID == channel
                && event.timestamp >= start
                && event.timestamp <= end {
            if let d = event.detectionType, seen.insert(d).inserted {
                matches.append(d)
            }
        }
        for entry in eventLog where entry.overlaps(start: start, end: end) {
            for d in entry.detectionTypes where seen.insert(d).inserted {
                matches.append(d)
            }
        }
        return matches
    }

    private func loadSubStream(start: Date, end: Date, generation: Int) async {
        let outcome = await RecordingsSearchOutcome.askingTwice(waitWhileBusy: waitWhileBusy) {
            await source.search(
                channel: channel,
                streamType: "sub",
                start: start,
                end: end,
                captureRaw: false
            )
        }
        guard generation == currentGeneration else { return }
        subFilesLoading = false
        switch outcome {
        case .success(let subResults, _, _):
            var seen = Set<String>()
            let unique = subResults.filter { seen.insert($0.name).inserted }
            publish(generation: generation) {
                self.subFiles = unique.sorted {
                    ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast)
                }
            }
            log.info("Sub-stream Search returned \(subResults.count) files")
        case .failure, .busy, .unreachable:
            log.info("Sub-stream Search unavailable on channel \(self.channel). Falling back to main-only.")
            publish(generation: generation) {
                self.subFiles = []
            }
        }
        await updateDetails(generation: generation)
    }

    /// Off the main actor, because it reads every clip's dates, and that is slow.
    private func updateDetails(generation: Int) async {
        guard generation == currentGeneration, !subFilesLoading else { return }
        detailsRevision &+= 1
        let revision = detailsRevision
        var found = await ClipDetails.matched(
            files, channel: channel, alarmVideos: alarmVideoEntries, lowClips: subFiles,
            liveEvents: source.currentAIEventLog, eventLog: eventLog
        )
        guard generation == currentGeneration, revision == detailsRevision else { return }
        if alarmVideoLoading {
            // On a refresh, the kinds from before are better than none in the meantime.
            for (id, old) in details where found[id]?.detections.isEmpty == true { found[id]?.detections = old.detections }
        }
        details = found
    }

    private func loadEvents(start: Date, end: Date, generation: Int) async {
        guard !eventsUnsupported else { return }
        let outcome = await source.getEvents(channel: channel, start: start, end: end)
        guard generation == currentGeneration else { return }
        switch outcome {
        case .events(let events):
            publish(generation: generation) {
                self.eventLog = events
                if events.isEmpty {
                    self.eventsUnsupported = true
                }
                self.forgetDetections()
            }
        case .unsupported:
            publish(generation: generation) {
                self.eventsUnsupported = true
                self.eventLog = []
            }
        case .failure(let error):
            log.debug("GetEvents probe failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            publish(generation: generation) {
                self.eventsUnsupported = true
            }
        }
        await updateDetails(generation: generation)
    }

    private func loadAlarmVideos(start: Date, end: Date, generation: Int) async {
        do {
            let entries = try await source.findAlarmVideos(
                channel: channel,
                start: start,
                end: end,
                channelUID: channelUID
            )
            guard generation == currentGeneration else { return }
            publish(generation: generation) {
                self.alarmVideoEntries = entries
                self.forgetDetections()
            }
            // 0.6.0 — Enrich the cross-day index with the AI tags we
            // just got back.
            mergeAlarmVideosIntoIndex(entries, day: start)
        } catch {
            // Canceled, or another day is shown by now.
            guard generation == currentGeneration else { return }
            log.info("findAlarmVideos for channel \(self.channel) failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
        }
        publish(generation: generation) { self.alarmVideoLoading = false }
        await updateDetails(generation: generation)
    }

    private func ingestIntoIndex(_ files: [SearchFile], day: Date) {
        guard let index, let cameraID else { return }
        let channel = channel
        let cameraName = cameraName
        Task {
            await index.ingest(
                files,
                cameraID: cameraID,
                cameraName: cameraName,
                channel: channel,
                day: day
            )
        }
    }

    private func mergeAlarmVideosIntoIndex(_ entries: [BaichuanAlarmVideoFile], day: Date) {
        guard let index, let cameraID else { return }
        let channel = channel
        Task {
            await index.mergeAlarmVideos(
                entries,
                cameraID: cameraID,
                channel: channel,
                day: day
            )
        }
    }

    private func publish(generation: Int, _ block: () -> Void) {
        guard generation == currentGeneration else { return }
        block()
    }

    private func publishError(_ message: String, generation: Int) {
        publish(generation: generation) {
            self.phase = .error(message)
            self.files = []
        }
    }

    /// Invalidate the per-file detection cache. Called whenever any of
    /// the inputs that feed `effectiveDetections(for:)` change.
    private func forgetDetections() {
        detectionCache.removeAll(keepingCapacity: true)
    }

    // MARK: - Time bounds

    /// Day-aligned `[start, end-of-day-or-now]` window matching the
    /// existing iOS/macOS view behavior. Returns nil for future days,
    /// which the view treats as "no recordings".
    public static func searchWindow(for day: Date) -> (start: Date, end: Date)? {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: start)?
            .addingTimeInterval(-1) else { return nil }
        let now = Date()
        guard start <= now else { return nil }
        return (start, min(endOfDay, now))
    }
}

// MARK: - Data source protocol

/// Abstraction over the live `CameraSession` so `RecordingsLoader` can
/// be exercised by unit tests without spinning a real Reolink client.
/// Production conformance lives in `CameraSession+RecordingsLoader.swift`.
public protocol RecordingsDataSource: AnyObject, Sendable {
    /// Snapshot of the session's live AI event log at the moment this
    /// is read. Used by the three-tier detection fallback. Read on the
    /// main actor by the loader.
    @MainActor var currentAIEventLog: [TimestampedAIEvent] { get }

    /// Wait briefly for the underlying session to be connected before
    /// firing the Search command, mirroring the existing pre-flight
    /// check. Returns false if the session is still not connected when
    /// the budget expires.
    @MainActor func ensureConnectedBeforeFetch() async -> Bool

    /// CGI `Search` for one (channel, streamType) over `[start, end]`.
    /// Live conformances should wrap this in their background-polling-
    /// pause primitive so the user-initiated Search isn't queued
    /// behind motion-state pollers on busy hubs.
    @MainActor func search(
        channel: Int,
        streamType: String,
        start: Date,
        end: Date,
        captureRaw: Bool
    ) async -> RecordingsSearchOutcome

    /// Baichuan `findAlarmVideo` lookup. Implementations route via the
    /// channel's per-camera UID when available — the loader passes it
    /// through from `channelUID`.
    @MainActor func findAlarmVideos(
        channel: Int,
        start: Date,
        end: Date,
        channelUID: String?
    ) async throws -> [BaichuanAlarmVideoFile]

    /// The days of this month that have clips, for the calendar's dots.
    /// Empty when the camera can't say.
    @MainActor func days(withClipsIn month: Date, channel: Int) async -> Set<Int>

    /// Speculative CGI `GetEvents` probe. Returns `.unsupported` when
    /// the firmware doesn't carry a historical event list so the
    /// loader can stop retrying for the rest of the session.
    @MainActor func getEvents(
        channel: Int,
        start: Date,
        end: Date
    ) async -> RecordingsEventsOutcome
}

/// Result of a single CGI `Search` request. Carries the parsed file
/// list, the parsed month-status bitfield, and an optional pretty-
/// printed raw response (only when `captureRaw` is set).
public enum RecordingsSearchOutcome: Sendable {
    case success([SearchFile], rawPretty: String, statuses: [SearchStatus])
    case failure(String)
    /// The hub still does another search, and refused this one. The text is
    /// for the user, as in `failure`.
    case busy(String)
    /// The device didn't answer at all, so its other cameras won't either. The
    /// text is for the user, as in `failure`.
    case unreachable(String)
}

/// Result of a CGI `GetEvents` probe. Three-state because the
/// "firmware doesn't support GetEvents" case is sticky for the rest of
/// the session and the loader needs to remember it.
public enum RecordingsEventsOutcome: Sendable {
    case events([HubEvent])
    case unsupported
    case failure(any Error)
}
