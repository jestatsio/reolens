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
        let clips: @MainActor (Date) -> AsyncStream<AllRecordingsLoader.Answer>

        /// Without the names, which can change.
        var identities: Set<String> { Set(cameras.map { "\($0.deviceID.uuidString)|\($0.channel)" }) }

        /// Devices that aren't connected, so that not even their cameras are known.
        var silent: Set<UUID> { hubs.subtracting(cameras.map(\.deviceID)) }

        func reloadKey(day: Date) -> ReloadKey {
            ReloadKey(hubs: hubs, cameras: identities, day: Calendar.current.startOfDay(for: day))
        }
    }

    /// Newest first.
    private(set) var rows: [ScopedRecording] = []
    /// Midnight of the day that everything here belongs to.
    private(set) var shownDay: Date?
    private(set) var details: [CameraChannelKey: [SearchFile.ID: ClipDetails]] = [:]
    /// The cameras that didn't answer for `shownDay`. Their clips from before are still in
    /// `rows`, but there can be others.
    private(set) var unanswered: Set<CameraChannelKey> = []
    /// From the start, so that "No Clips" doesn't show before the first load.
    private(set) var isLoading = true
    private(set) var isLoadingDetails = false
    /// Only for today, and only when every camera has answered: it counts clips.
    private(set) var digest: EventSummarizer.DailyDigest?

    @ObservationIgnored private let cache: RecordingsCache
    @ObservationIgnored private let index: RecordingIndex
    @ObservationIgnored private let descriptions: @MainActor () async -> [EventDescription]
    @ObservationIgnored private let waitForMore: @MainActor () async -> Void
    @ObservationIgnored private let waitWhileBusy: @MainActor () async -> Void
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var loadingDetails: Task<Void, Never>?
    @ObservationIgnored private var isOnScreen = true

    /// - Parameters:
    ///   - descriptions: All that this device has.
    ///   - waitForMore: Several cameras often connect in a row.
    init(
        cache: RecordingsCache, index: RecordingIndex, descriptions: @escaping @MainActor () async -> [EventDescription],
        waitForMore: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(500)) },
        waitWhileBusy: @escaping @MainActor () async -> Void = { await RecordingsLoader.waitForBusyHub() }
    ) {
        self.cache = cache
        self.index = index
        self.descriptions = descriptions
        self.waitForMore = waitForMore
        self.waitWhileBusy = waitWhileBusy
    }

    /// Whether clips can still come. A camera that is connecting can bring some, so "No
    /// Clips" would be too early.
    func isLoading(with connections: [ConnectionStatus]) -> Bool { isLoading || connections.contains(.connecting) }

    /// Whether a camera of this device didn't answer, so that it is worth asking again once
    /// the device is back.
    func isMissing(_ device: UUID) -> Bool { unanswered.contains { $0.deviceID == device } }

    func hasAnswered(_ camera: CameraChannelKey) -> Bool {
        !unanswered.contains { $0.isCamera(camera.deviceID, channel: camera.channel) }
    }

    func appeared() { isOnScreen = true }

    /// When the screen goes. A refresh that is still reading bookmarks then doesn't load.
    func disappeared() {
        isOnScreen = false
        stop()
    }

    /// Asks the cameras for everything, whatever is known, after `first`.
    func refresh(
        _ scope: @MainActor () -> Scope, day: @MainActor () -> Date, after first: @MainActor () async -> Void
    ) async {
        await first()
        guard isOnScreen else { return }
        await reload(scope(), day: day(), force: true)
    }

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

    private func stop() {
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
                let silent = silentRows(scope, of: day)
                show(silent.isEmpty ? saved.rows : Self.newestFirst(saved.rows + silent), of: day)
                // Only days that every camera has answered for are saved.
                unanswered = []
                if !saved.isStale {
                    isLoading = false
                    loadDetails(from: scope, onlyMissing: true)
                    await summarize(scope)
                    return
                }
            }
        }
        if shownDay != day { show([], of: day) }

        var fresh: [CameraChannelKey: [ScopedRecording]] = [:]
        for await answer in scope.clips(day) {
            if Task.isCancelled { return }
            let camera = answer.camera
            unanswered = unanswered.filter { !$0.isCamera(camera.deviceID, channel: camera.channel) }
            guard let clips = answer.clips else {
                // Its clips from before stay. Known at once, so that it is asked again when it
                // is back while another one still takes its time.
                unanswered.insert(camera)
                continue
            }
            fresh[camera] = clips
            rows = Self.newestFirst(clips + rows.filter { !$0.cameraKey.isCamera(camera.deviceID, channel: camera.channel) })
        }
        // A cancelled load ends the loop, too, with only a part of the clips.
        if Task.isCancelled { return }
        unanswered = Set(scope.cameras.filter { fresh[$0] == nil })
        // Those of a camera that isn't in the list anymore go.
        rows = Self.newestFirst(
            fresh.values.flatMap(\.self) + rows.filter { !hasAnswered($0.cameraKey) } + silentRows(scope, of: day)
        )
        isLoading = false
        isLoadingDetails = !rows.isEmpty

        // First, because the kinds are added to what the index has. Also without clips, so
        // that a search doesn't find those that the camera has deleted.
        for (camera, clips) in fresh {
            await index.ingest(
                clips.map(\.file), cameraID: camera.deviceID, cameraName: camera.label, channel: camera.channel, day: day
            )
        }
        if Task.isCancelled { return }
        loadDetails(from: scope, onlyMissing: false)
        // Without a camera nothing was asked, so "no clips" isn't an answer. Nor is it when one
        // didn't answer: that day would show without its clips until the cache is stale.
        if !scope.cameras.isEmpty, unanswered.isEmpty {
            await cache.set(
                sessionIDs: scope.hubs, cameras: scope.identities, day: day,
                rows: Self.newestFirst(fresh.values.flatMap(\.self))
            )
            if Task.isCancelled { return }
        }
        await summarize(scope)
    }

    /// The clips that are known from a device that can't say anything now.
    private func silentRows(_ scope: Scope, of day: Date) -> [ScopedRecording] {
        shownDay == day ? rows.filter { scope.silent.contains($0.cameraKey.deviceID) } : []
    }

    private func show(_ rows: [ScopedRecording], of day: Date) {
        if shownDay != day {
            details = [:]
            digest = nil
            unanswered = []
        }
        shownDay = day
        self.rows = rows
    }

    private func loadDetails(from scope: Scope, onlyMissing: Bool) {
        // Not of one that can't be asked: what is known about its clips is better than nothing.
        let rows = rows.filter { row in
            scope.cameras.contains { $0.isCamera(row.cameraKey.deviceID, channel: row.cameraKey.channel) }
                && hasAnswered(row.cameraKey)
        }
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

    /// After a description came or went.
    func descriptionsChanged(_ scope: Scope) async {
        if digest != nil { await summarize(scope) }
    }

    private func summarize(_ scope: Scope) async {
        guard let day = shownDay, Calendar.current.isDateInToday(day) else { return }
        guard unanswered.isEmpty, scope.silent.isEmpty else {
            digest = nil
            return
        }
        let clips = Dictionary(grouping: rows, by: \.cameraKey)
        let summaries = scope.cameras.map { camera in
            let own = clips[camera] ?? []
            return EventSummarizer.CameraSummary(
                cameraID: camera.deviceID, channel: camera.channel, cameraName: camera.label, totalClips: own.count,
                triggers: own.flatMap(\.file.triggers).reduce(into: [:]) { $0[$1, default: 0] += 1 }
            )
        }
        let shown = rows
        let digest = await EventSummarizer.shared.summarize(day: day, perCamera: summaries, descriptions: await descriptions())
        // A load that began meanwhile makes its own.
        if !Task.isCancelled, shownDay == day, rows == shown, unanswered.isEmpty { self.digest = digest }
    }

    /// Starts are read once, because that is slow.
    private static func newestFirst(_ rows: [ScopedRecording]) -> [ScopedRecording] {
        rows.map { (row: $0, start: $0.file.startDate ?? .distantPast) }
            .sorted { $0.start > $1.start }
            .map(\.row)
    }
}
