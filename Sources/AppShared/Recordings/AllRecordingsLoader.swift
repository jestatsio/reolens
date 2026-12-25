import Foundation
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.app", category: "all-recordings")

/// A camera on a hub, or a camera of its own. Its name can change, so compare two
/// with `isCamera(_:channel:)` where one may be older.
public struct CameraChannelKey: Hashable, Sendable {
    public let deviceID: UUID
    public let channel: Int
    public let label: String

    public init(deviceID: UUID, channel: Int, label: String) {
        self.deviceID = deviceID
        self.channel = channel
        self.label = label
    }

    /// The same camera, whatever its name was when the key was made.
    func isCamera(_ deviceID: UUID, channel: Int) -> Bool {
        self.deviceID == deviceID && self.channel == channel
    }
}

/// 0.5.1 — A `SearchFile` decorated with its source camera so the All
/// Recordings view can display the camera name alongside each row.
public struct ScopedRecording: Identifiable, Sendable, Hashable {
    public let file: SearchFile
    public let cameraKey: CameraChannelKey

    /// Composite ID — `SearchFile.name` is only unique within a single
    /// channel of a single hub. Different channels, and the same channel on
    /// two hubs, can share the same filename for the same minute.
    public var id: String { "\(cameraKey.deviceID.uuidString):\(cameraKey.channel):\(file.id)" }

    public init(file: SearchFile, cameraKey: CameraChannelKey) {
        self.file = file
        self.cameraKey = cameraKey
    }
}

/// 0.5.1 — All Recordings loader. Fans out `Commands.search` across
/// (hub, channel) pairs in parallel (bounded so large NVRs and
/// multi-hub setups don't slam the network), merges into one sorted
/// feed, and returns the result. Per-(hub, channel) errors surface
/// as warnings — one bad channel doesn't fail the whole view.
///
/// Bounded concurrency is important because Home Hub Pro caps
/// concurrent CGI requests per device; widening the cap to 6 across
/// all hubs gives multi-hub users reasonable parallelism without
/// any one hub ever seeing more than ~4 in-flight calls.
public enum AllRecordingsLoader {
    /// Global cap across all hubs. Each hub still self-throttles via
    /// its own session-level concurrency primitives.
    public static let maxConcurrentChannels = 6

    /// 0.5.1 — A (session, camera) pair queued for fan-out fetch.
    /// Public so call sites can build the work list directly (most
    /// commonly: every channel under every session in `CameraStore`).
    public struct ChannelTask: Sendable {
        public let session: CameraSession
        public let camera: CameraChannelKey

        public init(session: CameraSession, camera: CameraChannelKey) {
            self.session = session
            self.camera = camera
        }
    }

    /// Hub-scoped convenience overload (backwards compatible). Builds a
    /// list of `ChannelTask`s from one session's `cameras`.
    public static func load(
        session: CameraSession,
        cameras: [CameraChannelKey],
        day: Date
    ) async -> [ScopedRecording] {
        let tasks = cameras.map { ChannelTask(session: session, camera: $0) }
        return await load(tasks: tasks, day: day)
    }

    /// Cross-hub variant. Each `ChannelTask` carries its own session,
    /// so the loader can fan out across multiple Reolink accounts /
    /// hubs without needing a single shared client.
    public static func load(
        tasks: [ChannelTask],
        day: Date
    ) async -> [ScopedRecording] {
        var merged: [ScopedRecording] = []
        for await batch in loadStreaming(tasks: tasks, day: day) {
            merged.append(contentsOf: batch)
        }
        merged.sort { lhs, rhs in
            (lhs.file.startDate ?? .distantPast) > (rhs.file.startDate ?? .distantPast)
        }
        return merged
    }

    /// 0.5.1 — Streaming variant. Yields a `[ScopedRecording]` batch
    /// as each (session, channel) fetch resolves so the UI can paint
    /// rows progressively instead of blocking on the slowest channel.
    /// Each batch is unsorted relative to others; consumers sort on
    /// insert.
    public static func loadStreaming(
        tasks: [ChannelTask],
        day: Date
    ) -> AsyncStream<[ScopedRecording]> {
        AsyncStream { continuation in
            let task = Task {
                guard !tasks.isEmpty else {
                    continuation.finish()
                    return
                }
                let (start, end) = dayBounds(for: day)
                await withTaskGroup(of: [ScopedRecording].self) { group in
                    var iterator = tasks.makeIterator()
                    var inFlight = 0
                    while inFlight < maxConcurrentChannels, let next = iterator.next() {
                        group.addTask {
                            await fetch(client: next.session.client, camera: next.camera, start: start, end: end)
                        }
                        inFlight += 1
                    }
                    while let batch = await group.next() {
                        continuation.yield(batch)
                        if let next = iterator.next() {
                            group.addTask {
                                await fetch(client: next.session.client, camera: next.camera, start: start, end: end)
                            }
                        } else {
                            inFlight -= 1
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Details

    /// A camera whose clips' details can be asked for. Cameras of one hub share its `source`.
    struct ChannelSource: Sendable {
        let source: any RecordingsDataSource
        let camera: CameraChannelKey
        let channelUID: String?
    }

    /// What else is known about each camera's clips, as each camera is done. Start it
    /// once `recordings` are on screen and in `index`, because the kinds are added there.
    ///
    /// A hub does one search at a time, so cameras with the same source go one after
    /// another. Devices go side by side. A camera without a clip in `recordings` isn't
    /// asked. Every other one yields once, also when nothing was found, with its key as
    /// in `recordings`. All of it stops when nobody reads the stream anymore.
    static func detailsStream(
        for recordings: [ScopedRecording],
        from sources: [ChannelSource],
        day: Date,
        index: RecordingIndex?,
        waitWhileBusy: @escaping @MainActor () async -> Void = { await RecordingsLoader.waitForBusyHub() }
    ) -> AsyncStream<(camera: CameraChannelKey, details: [SearchFile.ID: ClipDetails])> {
        let clips = Dictionary(grouping: recordings, by: \.cameraKey)
        let asked = sources.compactMap { channel in
            // By device and channel, because saved rows can have an older name.
            clips.first { $0.key.isCamera(channel.camera.deviceID, channel: channel.camera.channel) }
                .map { (channel: channel, camera: $0.key, files: $0.value.map(\.file)) }
        }
        let devices = Array(Dictionary(grouping: asked) { ObjectIdentifier($0.channel.source) }.values)

        return AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    for device in devices {
                        group.addTask {
                            for (channel, camera, files) in device {
                                if Task.isCancelled { return }
                                let details = await ClipDetails.load(
                                    for: files, from: channel.source, channel: camera.channel,
                                    channelUID: channel.channelUID, day: day, waitWhileBusy: waitWhileBusy,
                                    onAlarmVideos: { found in
                                        await index?.mergeAlarmVideos(
                                            found, cameraID: camera.deviceID, channel: camera.channel, day: day
                                        )
                                    }
                                )
                                // Cut short, so it would look like nothing was found.
                                if Task.isCancelled { return }
                                continuation.yield((camera: camera, details: details))
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Calendar

    /// The days of a month on which any of these cameras has clips. A hub does one search
    /// at a time, so its cameras go one after another. Devices go side by side.
    @MainActor
    static func daysWithClips(in month: Date, from sources: [ChannelSource]) async -> Set<Int> {
        let devices = Array(Dictionary(grouping: sources) { ObjectIdentifier($0.source) }.values)
        return await withTaskGroup(of: Set<Int>.self) { group in
            for device in devices {
                group.addTask { await days(withClipsIn: month, onDevice: device) }
            }
            var all: Set<Int> = []
            for await found in group { all.formUnion(found) }
            return all
        }
    }

    /// Its cameras one after another.
    @MainActor
    private static func days(withClipsIn month: Date, onDevice cameras: [ChannelSource]) async -> Set<Int> {
        var days: Set<Int> = []
        for camera in cameras where !Task.isCancelled {
            days.formUnion(await camera.source.days(withClipsIn: month, channel: camera.camera.channel))
        }
        return days
    }

    private static func fetch(
        client: CGIClient,
        camera: CameraChannelKey,
        start: Date,
        end: Date
    ) async -> [ScopedRecording] {
        let cmd = Commands.search(
            channel: camera.channel,
            onlyStatus: false,
            streamType: "main",
            start: start,
            end: end
        )
        do {
            let envelope = try await client.send(cmd, as: SearchEnvelope.self)
            let files = envelope.SearchResult.File ?? []
            return files.map { ScopedRecording(file: $0, cameraKey: camera) }
        } catch {
            log.warning("All Recordings: channel \(camera.channel) failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            return []
        }
    }

    private static func dayBounds(for day: Date) -> (Date, Date) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return (start, end)
    }
}
