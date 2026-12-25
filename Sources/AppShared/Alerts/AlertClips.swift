import Foundation
import ReolinkAPI

/// Finds the clips behind the alerts on screen, for their pictures in Activity.
///
/// First it looks at what this device knows. The camera is asked only when that doesn't
/// lead to a picture: once for each day of a camera, and only while one of its alerts of
/// that day is on screen.
@MainActor
@Observable
final class AlertClips {
    struct Clip: Hashable, Sendable {
        /// The High file's name, by which its picture is saved.
        let name: String
        var high: SearchFile?
        var low: SearchFile?
        /// Whether its picture is on this device.
        var isSaved = false
        /// Whether the search for it is over. Before that it would only seem to have no picture.
        var isSettled = false

        var hasSource: Bool { isSaved || low != nil }
    }

    private struct Day: Hashable {
        let camera: UUID, channel: Int, start: Date
    }

    private struct Found: Sendable {
        /// Newest first.
        var high: [SearchFile] = []
        var low: [SearchFile] = []
        let asked: Date
    }

    private struct Search {
        let id = UUID()
        let task: Task<Found?, Never>
        /// How many alerts wait for it.
        var readers = 0
    }

    /// The clip is there, and listed, only some time after the alert.
    nonisolated static let delay: TimeInterval = 90
    /// Farther away than this, a clip shows something else. Opening an alert allows more,
    /// because there the time is plain to see.
    nonisolated static let longestGap: TimeInterval = 30
    /// A camera that records all the time has files of an hour, and the picture of such a
    /// file is from its beginning.
    nonisolated static let longestClip: TimeInterval = 600
    /// After a camera didn't answer.
    private static let pause: TimeInterval = 60

    private(set) var clips: [NotificationRecord.ID: Clip] = [:]
    /// Goes up when everything on screen should be looked for again.
    private(set) var round = 0

    @ObservationIgnored private var days: [Day: Found] = [:]
    @ObservationIgnored private var searches: [Day: Search] = [:]
    @ObservationIgnored private var failures: [Day: Date] = [:]
    private let hasPicture: @Sendable (ClipPictureRequest) async -> Bool
    private let now: @MainActor () -> Date
    /// So that alerts that only scroll by don't ask.
    private let settle: Duration
    private let waitWhileBusy: @MainActor () async -> Void

    init(
        hasPicture: @escaping @Sendable (ClipPictureRequest) async -> Bool = { await AlertClips.isSaved($0) },
        now: @escaping @MainActor () -> Date = { Date() },
        settle: Duration = .milliseconds(300),
        waitWhileBusy: @escaping @MainActor () async -> Void = { await RecordingsLoader.waitForBusyHub() }
    ) {
        self.hasPicture = hasPicture
        self.now = now
        self.settle = settle
        self.waitWhileBusy = waitWhileBusy
    }

    nonisolated private static func isSaved(_ request: ClipPictureRequest) async -> Bool {
        await ThumbnailCache.shared.read(camera: request.camera, channel: request.channel, clip: request.clip) != nil
    }

    static func isReady(_ record: NotificationRecord, now: Date = Date()) -> Bool {
        now.timeIntervalSince(record.timestamp) >= delay
    }

    /// Call it in a task that ends when the alert leaves the screen.
    /// - Parameter source: Nil for a camera that mustn't be asked, or can't be now.
    func find(_ record: NotificationRecord, index: RecordingIndex, from source: (any RecordingsDataSource)?) async {
        if let clip = clips[record.id], clip.hasSource { return }
        guard Self.isReady(record, now: now()) else { return }

        if clips[record.id] == nil, let name = await Self.savedName(for: record, in: index) {
            clips[record.id] = Clip(name: name)
        }
        if let name = clips[record.id]?.name {
            let request = ClipPictureRequest(camera: record.cameraID, channel: record.channel, clip: name)
            if await hasPicture(request) {
                clips[record.id]?.isSaved = true
                clips[record.id]?.isSettled = true
                return
            }
        }
        if let source {
            guard (try? await Task.sleep(for: settle)) != nil else { return }
            let found = await clipsOfDay(of: record, index: index, from: source)
            if Task.isCancelled { return }
            if let found, let clip = await Self.clip(at: record.timestamp, in: found) { clips[record.id] = clip }
        }
        // Also one that is known only by name. The clip itself can be on this device.
        clips[record.id]?.isSettled = true
    }

    /// The person asked for everything again.
    func startOver() {
        days = [:]
        failures = [:]
        clips = clips.filter { $0.value.hasSource }
        round += 1
    }

    /// How many alerts wait for a camera's answer.
    var waiting: Int { searches.values.reduce(0) { $0 + $1.readers } }

    // MARK: - On this device

    private static func savedName(for record: NotificationRecord, in index: RecordingIndex) async -> String? {
        let day = Calendar.current.startOfDay(for: record.timestamp)
        let rows = await index.query(.init(
            dateRange: day...record.timestamp.addingTimeInterval(longestGap), cameraIDs: [record.cameraID]
        ))
        return RecordingsAutoPlay.nearest(
            to: record.timestamp, within: longestGap,
            in: rows.filter { $0.channel == record.channel && $0.end.timeIntervalSince($0.start) <= longestClip }
        ) { ($0.start, $0.end) }?.fileName
    }

    // MARK: - On the camera

    private func clipsOfDay(
        of record: NotificationRecord, index: RecordingIndex, from source: any RecordingsDataSource
    ) async -> Found? {
        let day = Day(
            camera: record.cameraID, channel: record.channel, start: Calendar.current.startOfDay(for: record.timestamp)
        )
        let needed = record.timestamp.addingTimeInterval(Self.delay)
        while !Task.isCancelled {
            if let found = days[day], found.asked >= needed { return found }
            if let failed = failures[day], now().timeIntervalSince(failed) < Self.pause { return nil }
            let search = join(day, name: record.cameraName, index: index, source: source)
            let found = await withTaskCancellationHandler {
                await search.task.value
            } onCancel: {
                Task { @MainActor in self.leave(day, search.id) }
            }
            if found == nil { return nil }
            // One that began before this alert had its clip doesn't count.
        }
        return nil
    }

    private func join(_ day: Day, name: String, index: RecordingIndex, source: any RecordingsDataSource) -> Search {
        var search = searches[day] ?? {
            let asked = now()
            return Search(task: Task { await ask(source, day, name: name, index: index, at: asked) })
        }()
        search.readers += 1
        searches[day] = search
        return search
    }

    /// With nobody waiting, a search leaves the hub's line, where it would hold up the clip
    /// that the person opens.
    private func leave(_ day: Day, _ id: UUID) {
        guard var search = searches[day], search.id == id else { return }
        search.readers -= 1
        searches[day] = search.readers > 0 ? search : nil
        if search.readers == 0 { search.task.cancel() }
    }

    private func ask(
        _ source: any RecordingsDataSource, _ day: Day, name: String, index: RecordingIndex, at asked: Date
    ) async -> Found? {
        let high = await search(source, day, stream: "main")
        // Without High clips there is nothing to look for.
        let low = high?.isEmpty == false ? await search(source, day, stream: "sub") : []
        // Canceled, it is no longer in `searches`, or another one is.
        if Task.isCancelled { return nil }
        guard let high, let low else {
            searches[day] = nil
            failures[day] = now()
            return nil
        }
        // So that next time their pictures are found without asking.
        await index.add(high, cameraID: day.camera, cameraName: name, channel: day.channel, day: day.start)
        let found = Found(high: await Self.newestFirst(high), low: low, asked: asked)
        if Task.isCancelled { return nil }
        searches[day] = nil
        days[day] = found
        return found
    }

    private func search(_ source: any RecordingsDataSource, _ day: Day, stream: String) async -> [SearchFile]? {
        guard !Task.isCancelled, let window = RecordingsLoader.searchWindow(for: day.start) else { return nil }
        let answer = await RecordingsSearchOutcome.askingTwice(waitWhileBusy: waitWhileBusy) {
            await source.search(
                channel: day.channel, streamType: stream, start: window.start, end: window.end, captureRaw: false
            )
        }
        guard case .success(let files, _, _) = answer else { return nil }
        return files
    }

    // MARK: - Off the main actor, because reading a camera's dates is slow

    @concurrent
    private static func newestFirst(_ files: [SearchFile]) async -> [SearchFile] {
        files.map { (file: $0, start: $0.startDate ?? .distantPast) }.sorted { $0.start > $1.start }.map(\.file)
    }

    @concurrent
    private static func clip(at time: Date, in found: Found) async -> Clip? {
        let clips = found.high.filter { ($0.durationSeconds ?? 0) <= longestClip }
        guard let high = RecordingsAutoPlay.bestMatch(for: time, in: clips, within: longestGap) else { return nil }
        return Clip(name: high.name, high: high, low: RecordingsLoader.subFileMatch(for: high, in: found.low))
    }
}
