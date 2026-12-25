import AVFoundation
import ReolinkAPI
import SwiftUI

/// One clip, as large as the window, with its details beside it. It plays for as long as it
/// is on screen.
///
/// Without a `CameraStore` around it, or for a camera that isn't in the list, what needs
/// the camera is left out.
struct ClipView: View {
    private let recording: PlayableRecording
    private let neighbors: [RecordingItem]
    private let handlers: RecordingHandlers?
    private let choice: ClipWindows.Choice?

    @Environment(CameraStore.self) private var store: CameraStore?
    /// Those of the screen below, which has the same bookmarks.
    @Environment(RecordingActions.self) private var shared: RecordingActions?
    /// For a window of its own.
    @State private var own = RecordingActions()
    @State private var playback = ClipPlayback()
    @State private var export = ClipExport()
    @State private var lastPicture: Data?
    /// What was seen in the clip with this ID.
    @State private var described: (clip: PlayableRecording.ID, text: String)?
    @State private var showsInfo = Self.startsWithInfo

    /// - Parameters:
    ///   - neighbors: The clips around it. Without them there is no strip.
    ///   - handlers: What they can do. Opening one shows it in place of this clip.
    ///   - choice: A quality that was asked for from outside, in the clip's own window.
    init(
        recording: PlayableRecording, neighbors: [RecordingItem] = [], handlers: RecordingHandlers? = nil,
        choice: ClipWindows.Choice? = nil
    ) {
        self.recording = recording
        self.neighbors = neighbors
        self.handlers = handlers
        self.choice = choice
    }

    /// Only the Mac's window has room for it from the start.
    private static var startsWithInfo: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    var body: some View {
        screen
            .modifier(ClipExportPresenter(export: export))
            .recordingMessages(actions)
            .onAppear { playback.open(recording) }
            .onChange(of: recording.id) {
                export.cancel()
                playback.open(recording)
            }
            .onChange(of: choice?.number) {
                guard let choice else { return }
                playback.engine?.add(from: choice.recording)
                choose(choice.recording.initialQuality)
            }
            .onDisappear {
                export.cancel()
                playback.close()
            }
            .task(id: recording.id) {
                lastPicture = nil
                if isDemo {
                    if let sample = store?.places.sample {
                        lastPicture = await SampleStill.read(sample.still(recording.channel))
                    }
                    return
                }
                let picture = await ClipPictureView.lastPicture(of: recording.cameraID, channel: recording.channel)
                if !Task.isCancelled { lastPicture = picture }
            }
            .task(id: Describing(clip: recording.id, isPlaying: playback.state == .playing)) { await describe() }
            .task(id: recording.cameraID) {
                if shared == nil, !isDemo { await own.loadBookmarks(of: [recording.cameraID]) }
            }
    }

    private var screen: some View {
        let when = ClipInfo.when(recording.startDate)
        return ClipScreen(
            title: recording.cameraName, subtitle: when, state: playback.state, progress: { playback.progress },
            lastPicture: lastPicture, resolution: resolution, quality: quality, qualities: qualities,
            pending: playback.pending, choose: { choose($0) }, retry: retry, bookmark: bookmark,
            shared: shareable, export: { save(to: $0) },
            rows: rows, sentence: sentence, strip: strip, showsInfo: $showsInfo
        ) {
            if let player = playback.engine?.player { AVPlayerSurface(player: player) }
        }
    }

    // MARK: - The clip

    /// With the address of its Low clip, once that was asked for.
    private var playing: PlayableRecording { playback.engine?.recording ?? recording }

    private var quality: RecordingQuality { playback.engine?.currentQuality ?? recording.initialQuality }

    /// The Low clip of one that plays from this device has to be asked for.
    private var qualities: [RecordingQuality] {
        let known = playing.availableQualities
        return playing.lowOnCamera != nil && hasCamera ? [.low] + known : known
    }

    private func choose(_ quality: RecordingQuality) {
        Task {
            if let problem = await playback.choose(quality, address: { try await address(of: $0) }) { actions.say(problem) }
        }
    }

    private func retry() {
        Task {
            if let problem = await playback.retry(address: { try await address(of: $0) }) { actions.say(problem) }
        }
    }

    private func address(of file: SearchFile) async throws -> URL {
        guard let session else { throw ClipProblem.notConnected }
        return try await session.recordingURL(of: file)
    }

    private func save(to destination: RecordingExportDestination) {
        guard let engine = playback.engine else { return }
        let quality = quality
        export.start(destination, of: engine) {
            _ = try await playback.prepare(quality) { try await address(of: $0) }
        }
    }

    private var shareable: PlayableRecordingTransferable {
        let clip = playing, quality = quality
        return PlayableRecordingTransferable(recording: clip, quality: quality) {
            // The person can pick where to share it after the clip was closed.
            guard playback.engine?.recording.id == clip.id else { return clip }
            return try await playback.prepare(quality) { try await address(of: $0) }
        }
    }

    /// The list's, or else the video's own once it is there.
    private var resolution: CGSize? {
        if let listed = ClipInfo.resolution(of: playing.variant(for: quality)?.file) { return listed }
        guard playback.state == .playing, let size = playback.engine?.player?.currentItem?.presentationSize,
              size.width > 0, size.height > 0 else { return nil }
        return size
    }

    private var rows: [(name: String, value: String)] {
        ClipInfo.rows(
            for: playing, quality: quality,
            storedOn: store?.cameras.first { $0.id == recording.cameraID }?.displayName ?? "",
            isOnDevice: isOnDevice, size: playback.engine?.totalBytes, resolution: resolution
        )
    }

    // MARK: - Its AI description

    private struct Describing: Equatable {
        let clip: PlayableRecording.ID
        /// Before that there is only a saved one.
        let isPlaying: Bool
    }

    private var sentence: String? {
        guard let described, described.clip == recording.id, DescriptionSwitch.shared.isOn else { return nil }
        return described.text
    }

    /// The saved description of this clip, or a new one. That stays on this device.
    private func describe() async {
        let clip = recording
        guard !isDemo, let start = clip.startDate, described?.clip != clip.id else { return }
        let saved = await EventDescriptions.shared.all()
            .text(cameraID: clip.cameraID, channel: clip.channel, from: start, to: clip.endDate ?? start)
        if Task.isCancelled { return }
        if let saved {
            described = (clip.id, saved)
            return
        }
        guard playback.state == .playing, DescriptionSwitch.isOnNow, OnDeviceModel.availability == .available,
              CameraNotificationPreferences.shared.isNotificationsEnabled(for: clip.cameraID, channel: clip.channel)
        else { return }
        let new = await ClipDescription.sentence(detections: clip.detections) { await picture(at: $0) }
        guard let new, !Task.isCancelled else { return }
        described = (clip.id, new.text)
        await EventDescriptions.shared.add([EventDescription(
            cameraID: clip.cameraID, channel: clip.channel, cameraName: clip.cameraName,
            detection: new.detection, time: start, text: new.text
        )])
    }

    /// From what the player loads, so that nothing is loaded twice.
    private func picture(at position: Double) async -> CGImage? {
        guard let asset = playback.engine?.player?.currentItem?.asset else { return nil }
        // Not Sendable, but `cancelAllCGImageGeneration()` is meant to be called while it works.
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 0)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        return await withTaskCancellationHandler {
            guard let duration = try? await asset.load(.duration).seconds, duration.isFinite else { return nil }
            return try? await generator.image(at: CMTime(seconds: duration * position, preferredTimescale: 600)).image
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }

    // MARK: - Its camera and bookmark

    private var actions: RecordingActions { shared ?? own }

    /// Not by the store: on the Mac, a clip's window has the user's, also for a clip of the demo.
    private var isDemo: Bool { recording.cameraID == DemoHome.cameraID }

    private var hasCamera: Bool { store?.cameras.contains { $0.id == recording.cameraID } == true }

    private var session: CameraSession? { hasCamera ? store?.session(for: recording.cameraID) : nil }

    /// Those of this clip.
    private var bookmarks: [RecordingBookmark] { actions.bookmarks.filter(recording.isClip(of:)) }

    private var isOnDevice: Bool {
        if isDemo { return false }
        guard actions.hasLoadedBookmarks else { return recording.highQuality?.url.isFileURL == true }
        return bookmarks.contains { actions.onDevice.contains($0.id) }
    }

    /// Nil when there is nothing that could be bookmarked, or no camera to get the clip from.
    private var bookmark: ClipBookmark? {
        guard actions.hasLoadedBookmarks else { return nil }
        let bookmarks = bookmarks
        if !bookmarks.isEmpty { return ClipBookmark(isOn: true) { actions.confirmRemoval(of: bookmarks) } }
        guard hasCamera, let item = playing.itemToBookmark else { return nil }
        return ClipBookmark(isOn: false) {
            actions.perform(.bookmark, on: item, camera: RecordingActions.Camera(session: session, name: recording.cameraName))
        }
    }

    // MARK: - The clips around it

    private var strip: ClipStripView? {
        // Only once this clip has begun to load, so that no picture starts just before.
        guard playback.engine != nil, let handlers else { return nil }
        let items = ClipStrip.around(recording.id, in: neighbors)
        guard items.count > 1 else { return nil }
        return ClipStripView(
            items: items, openID: recording.id, picture: handlers.picture,
            hasCopy: { $0.isBookmarked && handlers.share($0) != nil }, open: handlers.open
        )
    }
}

extension PlayableRecording {
    /// Never a neighbor: by the clip's name, or by its exact start for an old bookmark without one.
    func isClip(of bookmark: RecordingBookmark) -> Bool {
        if id == Self.id(of: bookmark) { return true }
        guard bookmark.cameraID == cameraID, bookmark.channel == channel else { return false }
        if let name = bookmark.sourceFileName { return name == highName }
        return bookmark.startDate == startDate
    }

    /// Nil when the clip on the camera isn't known.
    var itemToBookmark: RecordingItem? {
        highQuality?.file.map { file in
            RecordingItem(
                ScopedRecording(
                    file: file, cameraKey: CameraChannelKey(deviceID: cameraID, channel: channel, label: cameraName)
                ),
                details: ClipDetails(low: lowQuality?.file ?? lowOnCamera, detections: detections)
            )
        }
    }
}
