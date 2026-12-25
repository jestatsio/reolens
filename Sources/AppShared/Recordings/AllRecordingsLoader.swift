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

/// Asks many cameras for the same day or month.
///
/// Devices are asked side by side, and the cameras of one hub one after another: a hub does
/// one search at a time and refuses a second one. Within a device, `CameraSession.searchLine`
/// also keeps these searches apart from those of other screens.
public enum AllRecordingsLoader {
    /// A camera that can be asked. Cameras of one hub share its `source`.
    struct ChannelSource: Sendable {
        let source: any RecordingsDataSource
        let camera: CameraChannelKey
        let channelUID: String?
    }

    // MARK: - Clips

    /// What a camera said about a day.
    struct Answer: Sendable {
        let camera: CameraChannelKey
        /// Nil when the camera didn't answer, which doesn't mean that nothing was recorded.
        let clips: [ScopedRecording]?
    }

    /// Each camera's clips of a day, as they come in. Every camera yields once, unless nobody
    /// reads the stream anymore, which stops the work.
    static func clipsStream(
        from sources: [ChannelSource], day: Date,
        waitWhileBusy: @escaping @MainActor () async -> Void = { await RecordingsLoader.waitForBusyHub() }
    ) -> AsyncStream<Answer> {
        let (start, end) = dayBounds(for: day)
        let devices = Array(Dictionary(grouping: sources) { ObjectIdentifier($0.source) }.values)
        return AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    for device in devices {
                        group.addTask {
                            // Once, because it waits a moment for a device that isn't connected.
                            guard let source = device.first?.source, await source.ensureConnectedBeforeFetch() else {
                                if Task.isCancelled { return }
                                for channel in device { continuation.yield(Answer(camera: channel.camera, clips: nil)) }
                                return
                            }
                            for (place, channel) in device.enumerated() {
                                if Task.isCancelled { return }
                                let answer = await RecordingsSearchOutcome.askingTwice(waitWhileBusy: waitWhileBusy) {
                                    await source.search(
                                        channel: channel.camera.channel, streamType: "main", start: start, end: end, captureRaw: false
                                    )
                                }
                                // Cut short, so it would look as if the camera hadn't answered.
                                if Task.isCancelled { return }
                                if case .unreachable = answer {
                                    log.warning("All Recordings: no connection at channel \(channel.camera.channel)")
                                    // Each of the others would take as long to give up on.
                                    for channel in device[place...] { continuation.yield(Answer(camera: channel.camera, clips: nil)) }
                                    return
                                }
                                var clips: [ScopedRecording]?
                                if case .success(let files, _, _) = answer {
                                    clips = files.map { ScopedRecording(file: $0, cameraKey: channel.camera) }
                                } else {
                                    log.warning("All Recordings: channel \(channel.camera.channel) didn't answer")
                                }
                                continuation.yield(Answer(camera: channel.camera, clips: clips))
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Details

    /// What else is known about each camera's clips, as each camera is done. Start it
    /// once `recordings` are on screen and in `index`, because the kinds are added there.
    ///
    /// Of a hub's cameras, the one whose clip comes first in `recordings` is asked first,
    /// because that clip is at the top of the screen. A camera without a clip there isn't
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
        var seen: Set<CameraChannelKey> = []
        let cameras = recordings.map(\.cameraKey).filter { seen.insert($0).inserted }
        let asked = cameras.compactMap { camera in
            // By device and channel, because saved rows can have an older name.
            sources.first { $0.camera.isCamera(camera.deviceID, channel: camera.channel) }
                .map { (channel: $0, camera: camera, files: clips[camera, default: []].map(\.file)) }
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

    /// The days of a month on which any of these cameras has clips.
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

    private static func dayBounds(for day: Date) -> (Date, Date) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return (start, end)
    }
}
