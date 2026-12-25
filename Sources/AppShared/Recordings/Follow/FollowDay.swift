import Foundation
import OSLog
import ReolinkAPI
import ReolinkBaichuan

private let log = Logger(subsystem: "com.reolens.app", category: "follow")

/// What is known about one camera's day.
struct FollowRow: Identifiable, Sendable {
    /// `failed` means that the camera couldn't be asked. A camera without recordings is `ready`.
    enum State: Sendable { case loading, ready, failed }

    let camera: CameraChannelKey
    var state: State
    /// Both by start.
    var files: [SearchFile] { didSet { recorded = Self.recorded(files) } }
    var spans: [MotionSpan]
    /// When `files` are from. Worked out once, because the dates of a file are slow to read.
    private(set) var recorded: [DateInterval]

    var id: CameraChannelKey { camera }

    init(camera: CameraChannelKey, state: State = .loading, files: [SearchFile] = [], spans: [MotionSpan] = []) {
        self.camera = camera
        self.state = state
        self.files = files
        self.spans = spans
        recorded = Self.recorded(files)
    }

    private static func recorded(_ files: [SearchFile]) -> [DateInterval] {
        files.compactMap { file in
            guard let start = file.startDate, let end = file.endDate, end > start else { return nil }
            return DateInterval(start: start, end: end)
        }
    }
}

/// Asks the cameras what they recorded on one day, and when something moved.
@MainActor
enum FollowDay {
    struct Source: Sendable {
        let camera: CameraChannelKey
        let uid: String?
        let session: any RecordingsDataSource
    }

    /// What is the same for every camera.
    private struct Question: Sendable {
        let day: DateInterval, start: Date, end: Date
        let streams: [String]
        let alerts: [CameraChannelKey: [MotionTimes.Alert]]
    }

    /// Each lookup of motion times without an answer takes 8 seconds.
    private static let mostUnanswered = 2

    /// Calls `show` once for each camera, as soon as it is done. A hub is asked about one
    /// camera after another, because it answers "busy" to two searches at once. Devices go
    /// side by side.
    static func load(
        _ sources: [Source], day: DateInterval, until now: Date, quality: RecordingQuality,
        alerts: [CameraChannelKey: [MotionTimes.Alert]], show: @escaping @MainActor @Sendable (FollowRow) -> Void
    ) async {
        let question = Question(
            // How much of the day was recorded counts, so today ends now.
            day: DateInterval(start: day.start, end: max(day.start, min(day.end, now))),
            start: day.start, end: max(day.start, min(day.end - 1, now)),
            streams: quality == .low ? ["sub", "main"] : ["main", "sub"], alerts: alerts)
        let devices = Dictionary(grouping: sources, by: \.camera.deviceID).values
        await withTaskGroup(of: Void.self) { group in
            for cameras in devices {
                group.addTask { await ask(cameras, question, show: show) }
            }
        }
    }

    private static func ask(
        _ sources: [Source], _ question: Question, show: @escaping @MainActor @Sendable (FollowRow) -> Void
    ) async {
        var unanswered = 0
        for source in sources {
            var row = FollowRow(camera: source.camera, state: .failed)
            if await source.session.ensureConnectedBeforeFetch(), let files = await recordings(of: source, question) {
                row.state = .ready
                row.files = files
                if !files.isEmpty {
                    var alarms: [BaichuanAlarmVideoFile] = []
                    if unanswered < mostUnanswered, !Task.isCancelled {
                        do {
                            alarms = try await source.session.findAlarmVideos(
                                channel: source.camera.channel, start: question.start, end: question.end,
                                channelUID: source.uid)
                        } catch {
                            unanswered += 1
                            log.info("No motion times for channel \(source.camera.channel): \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                        }
                    }
                    row.spans = MotionTimes.spans(
                        files: files, alarms: alarms,
                        alerts: question.alerts[source.camera, default: []] + liveAlerts(of: source),
                        camera: source.camera, in: question.day)
                }
            }
            // Nobody waits for it anymore, and what was cut off isn't an answer.
            if Task.isCancelled { return }
            show(row)
        }
    }

    /// Nil if neither stream could be asked.
    private static func recordings(of source: Source, _ question: Question) async -> [SearchFile]? {
        var hasAnswered = false
        for stream in question.streams {
            let outcome = await source.session.search(
                channel: source.camera.channel, streamType: stream,
                start: question.start, end: question.end, captureRaw: false)
            guard case .success(let found, _, _) = outcome else { continue }
            hasAnswered = true
            let files = found
                .compactMap { file in file.startDate.map { (file: file, start: $0) } }
                .sorted { $0.start < $1.start }
                .map(\.file)
            if !files.isEmpty { return files }
        }
        return hasAnswered ? [] : nil
    }

    private static func liveAlerts(of source: Source) -> [MotionTimes.Alert] {
        source.session.currentAIEventLog.compactMap { event in
            guard event.channelID == source.camera.channel, let detection = event.detectionType else { return nil }
            return MotionTimes.Alert(time: event.timestamp, detection: detection)
        }
    }
}
