import Foundation
import OSLog
import ReolinkAPI
import ReolinkBaichuan

private let log = Logger(subsystem: "com.reolens.app", category: "clip-details")

/// What the list of High clips doesn't say about a clip.
struct ClipDetails: Hashable, Sendable {
    var low: SearchFile?
    var detections: [DetectionType] = []
}

extension ClipDetails {
    /// Alarm lookup and Low clips for one camera's day, by the High clip's id. Never
    /// throws: what can't be asked is empty, and every clip of `files` is in the result.
    ///
    /// The two go one after the other. When canceled, what wasn't asked yet isn't asked.
    /// `onAlarmVideos` gets what the lookup found, for `RecordingIndex`.
    @MainActor
    static func load(
        for files: [SearchFile],
        from source: any RecordingsDataSource,
        channel: Int,
        channelUID: String?,
        day: Date,
        waitWhileBusy: @MainActor () async -> Void = { await RecordingsLoader.waitForBusyHub() },
        onAlarmVideos: @MainActor ([BaichuanAlarmVideoFile]) async -> Void = { _ in }
    ) async -> [SearchFile.ID: ClipDetails] {
        guard !files.isEmpty else { return [:] }
        var alarmVideos: [BaichuanAlarmVideoFile] = [], lowClips: [SearchFile] = []
        if let window = RecordingsLoader.searchWindow(for: day), await source.ensureConnectedBeforeFetch() {
            // A clip's own kinds win, so there is nothing to look up when all have some.
            if !Task.isCancelled, files.contains(where: { $0.triggers.isEmpty }) {
                do {
                    alarmVideos = try await source.findAlarmVideos(
                        channel: channel, start: window.start, end: window.end, channelUID: channelUID
                    )
                    await onAlarmVideos(alarmVideos)
                } catch {
                    log.info("No alarm clips for channel \(channel): \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                }
            }
            lowClips = await searchLow(source, channel: channel, from: window.start, to: window.end, waitWhileBusy: waitWhileBusy)
        }
        return await matched(
            files, channel: channel, alarmVideos: alarmVideos, lowClips: lowClips, liveEvents: source.currentAIEventLog
        )
    }

    @MainActor
    private static func searchLow(
        _ source: any RecordingsDataSource, channel: Int, from start: Date, to end: Date, waitWhileBusy: @MainActor () async -> Void
    ) async -> [SearchFile] {
        for isLastTry in [false, true] {
            if Task.isCancelled { break }
            switch await source.search(channel: channel, streamType: "sub", start: start, end: end, captureRaw: false) {
            case .success(let found, _, _):
                return found
            case .busy where !isLastTry:
                await waitWhileBusy()
            case .busy(let message), .failure(let message):
                log.info("No Low clips for channel \(channel): \(message, privacy: .public)")
                return []
            }
        }
        return []
    }

    /// Off the main actor: every clip looks at every entry, and reading a camera's dates is slow.
    @concurrent
    static func matched(
        _ files: [SearchFile], channel: Int, alarmVideos: [BaichuanAlarmVideoFile], lowClips: [SearchFile],
        liveEvents: [TimestampedAIEvent], eventLog: [HubEvent] = []
    ) async -> [SearchFile.ID: ClipDetails] {
        files.reduce(into: [:]) { details, file in
            details[file.id] = ClipDetails(
                low: RecordingsLoader.subFileMatch(for: file, in: lowClips),
                detections: RecordingsLoader.detections(
                    for: file, channel: channel, alarmVideos: alarmVideos, liveEvents: liveEvents, eventLog: eventLog
                )
            )
        }
    }
}
