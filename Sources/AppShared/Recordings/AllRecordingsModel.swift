import Foundation
import Observation
import ReolinkAPI

/// Loads one day of all cameras: their clips, then what else is known about them.
@MainActor
@Observable
final class AllRecordingsModel {

    /// A new one means that the clips have to be loaded again.
    struct ReloadKey: Hashable {
        let hubs: Set<UUID>
        /// A camera that connects later brings its recordings.
        let cameras: Set<String>
        /// Midnight.
        let day: Date
    }

    /// The cameras to ask, and how.
    struct Scope {
        let hubs: Set<UUID>
        let cameras: [CameraChannelKey]
        let sources: [AllRecordingsLoader.ChannelSource]
        /// Each camera's clips of a day, as they come in.
        let clips: @MainActor (Date) -> AsyncStream<[ScopedRecording]>

        /// Without the names, which can change.
        var identities: Set<String> { Set(cameras.map { "\($0.deviceID.uuidString)|\($0.channel)" }) }

        func reloadKey(day: Date) -> ReloadKey {
            ReloadKey(hubs: hubs, cameras: identities, day: Calendar.current.startOfDay(for: day))
        }
    }

    /// Newest first.
    private(set) var rows: [ScopedRecording] = []
    /// Midnight of the day that everything here belongs to.
    private(set) var shownDay: Date?
    private(set) var details: [CameraChannelKey: [SearchFile.ID: ClipDetails]] = [:]
    /// From the start, so that "No Clips" doesn't show before the first load.
    private(set) var isLoading = true
    private(set) var isLoadingDetails = false
    /// Only for today.
    private(set) var digest: EventSummarizer.DailyDigest?

    @ObservationIgnored private let cache: RecordingsCache
    @ObservationIgnored private let index: RecordingIndex
    @ObservationIgnored private let waitForMore: @MainActor () async -> Void
    @ObservationIgnored private let waitWhileBusy: @MainActor () async -> Void
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var loadingDetails: Task<Void, Never>?

    /// - Parameter waitForMore: Several cameras often connect in a row.
    init(
        cache: RecordingsCache = .shared, index: RecordingIndex = .shared,
        waitForMore: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(500)) },
        waitWhileBusy: @escaping @MainActor () async -> Void = { await RecordingsLoader.waitForBusyHub() }
    ) {
        self.cache = cache
        self.index = index
        self.waitForMore = waitForMore
        self.waitWhileBusy = waitWhileBusy
    }

    /// Whether clips can still come. A camera that is connecting can bring some, so "No
    /// Clips" would be too early.
    func isLoading(with connections: [ConnectionStatus]) -> Bool { isLoading || connections.contains(.connecting) }

    /// Returns when the clips are there. Their details come later.
    /// - Parameter force: Asks the cameras for everything, whatever is known.
    func reload(_ scope: Scope, day: Date, force: Bool = false) async {
        stop()
        isLoading = true
        let day = Calendar.current.startOfDay(for: day)
        let task = Task { await load(scope, day: day, force: force) }
        loading = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// When the screen goes.
    func stop() {
        loading?.cancel()
        loadingDetails?.cancel()
    }

    // MARK: - Loading

    /// Whatever took over cancels this one, so after every wait it may be too late to change anything.
    private func load(_ scope: Scope, day: Date, force: Bool) async {
        if !force {
            // The same day again: a camera has connected. More may follow at once.
            if shownDay == day {
                await waitForMore()
                if Task.isCancelled { return }
            }
            let saved = await cache.get(sessionIDs: scope.hubs, cameras: scope.identities, day: day)
            if Task.isCancelled { return }
            if let saved {
                show(saved.rows, of: day)
                if !saved.isStale {
                    isLoading = false
                    loadDetails(from: scope, onlyMissing: true)
                    await summarize(scope.cameras)
                    return
                }
            }
        }
        if shownDay != day { show([], of: day) }

        var fresh: [ScopedRecording] = []
        for await batch in scope.clips(day) {
            if Task.isCancelled { return }
            fresh += batch
            // The clips from before stay until their camera has answered.
            let answered = Set(fresh.map(\.cameraKey))
            rows = Self.newestFirst(fresh + rows.filter { !answered.contains($0.cameraKey) })
        }
        // A cancelled load ends the loop, too, with only a part of the clips.
        if Task.isCancelled { return }
        rows = Self.newestFirst(fresh)
        isLoading = false
        isLoadingDetails = !rows.isEmpty

        // First, because the kinds are added to what the index has.
        for (camera, clips) in Dictionary(grouping: rows, by: \.cameraKey) {
            await index.ingest(
                clips.map(\.file), cameraID: camera.deviceID, cameraName: camera.label, channel: camera.channel, day: day
            )
        }
        if Task.isCancelled { return }
        loadDetails(from: scope, onlyMissing: false)
        // Without a camera nothing was asked, so "no clips" isn't an answer.
        if !scope.cameras.isEmpty {
            await cache.set(sessionIDs: scope.hubs, cameras: scope.identities, day: day, rows: rows)
            if Task.isCancelled { return }
        }
        await summarize(scope.cameras)
    }

    private func show(_ rows: [ScopedRecording], of day: Date) {
        if shownDay != day {
            details = [:]
            digest = nil
        }
        shownDay = day
        self.rows = rows
    }

    private func loadDetails(from scope: Scope, onlyMissing: Bool) {
        let missing = Set(rows.lazy.filter { self.details[$0.cameraKey]?[$0.file.id] == nil }.map(\.cameraKey))
        let asked = onlyMissing ? rows.filter { missing.contains($0.cameraKey) } : rows
        isLoadingDetails = !asked.isEmpty
        guard let day = shownDay, !asked.isEmpty else { return }
        loadingDetails = Task {
            let stream = AllRecordingsLoader.detailsStream(
                for: asked, from: scope.sources, day: day, index: index, waitWhileBusy: waitWhileBusy
            )
            for await found in stream {
                if Task.isCancelled { return }
                details[found.camera] = found.details
            }
            if !Task.isCancelled { isLoadingDetails = false }
        }
    }

    private func summarize(_ cameras: [CameraChannelKey]) async {
        guard let day = shownDay, Calendar.current.isDateInToday(day) else { return }
        let clips = Dictionary(grouping: rows, by: \.cameraKey)
        let summaries = cameras.map { camera in
            let own = clips[camera] ?? []
            return EventSummarizer.CameraSummary(
                cameraID: camera.deviceID, cameraName: camera.label, totalClips: own.count,
                triggers: own.flatMap(\.file.triggers).reduce(into: [:]) { $0[$1, default: 0] += 1 }
            )
        }
        let digest = await EventSummarizer.shared.summarize(day: day, perCamera: summaries)
        if !Task.isCancelled { self.digest = digest }
    }

    /// Starts are read once, because that is slow.
    private static func newestFirst(_ rows: [ScopedRecording]) -> [ScopedRecording] {
        rows.map { (row: $0, start: $0.file.startDate ?? .distantPast) }
            .sorted { $0.start > $1.start }
            .map(\.row)
    }
}
