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
    private let open: (RecordingItem) -> Void

    @Environment(CameraStore.self) private var store: CameraStore?
    /// Those of the screen below, which has the same bookmarks.
    @Environment(RecordingActions.self) private var shared: RecordingActions?
    /// For a window of its own.
    @State private var own = RecordingActions()
    @State private var playback = ClipPlayback()
    @State private var export = ClipExport()
    @State private var lastPicture: Data?
    @State private var showsInfo = Self.startsWithInfo

    /// - Parameters:
    ///   - neighbors: The clips around it. Without them there is no strip.
    ///   - open: Plays one of them in place of this clip.
    init(
        recording: PlayableRecording, neighbors: [RecordingItem] = [],
        open: @escaping (RecordingItem) -> Void = { _ in }
    ) {
        self.recording = recording
        self.neighbors = neighbors
        self.open = open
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
            .onDisappear {
                export.cancel()
                playback.close()
            }
            .task(id: recording.id) {
                lastPicture = nil
                let picture = await ClipPictureView.lastPicture(of: recording.cameraID, channel: recording.channel)
                if !Task.isCancelled { lastPicture = picture }
            }
            .task(id: recording.cameraID) {
                if shared == nil { await own.loadBookmarks(of: [recording.cameraID]) }
            }
    }

    private var screen: some View {
        let when = ClipInfo.when(recording.startDate)
        return ClipScreen(
            title: recording.cameraName, subtitle: when, state: state, progress: { playback.progress },
            lastPicture: lastPicture, resolution: resolution, quality: quality, qualities: qualities,
            choose: { choose($0) }, retry: { playback.start() }, bookmark: bookmark,
            shared: PlayableRecordingTransferable(recording: playing, quality: quality, trim: playing.initialTrim),
            export: { destination in
                if let engine = playback.engine { export.start(destination, of: engine) }
            },
            rows: rows, strip: strip, showsInfo: $showsInfo
        ) {
            if let player = playback.engine?.player { AVPlayerSurface(player: player) }
        }
    }

    // MARK: - The clip

    /// With the address of its Low clip, once that was asked for.
    private var playing: PlayableRecording { playback.engine?.recording ?? recording }

    private var quality: RecordingQuality { playback.engine?.currentQuality ?? recording.initialQuality }

    private var state: ClipState {
        guard let engine = playback.engine else { return .loading }
        switch engine.status {
        case .idle, .loading: return .loading
        case .ready: return engine.player == nil ? .loading : .playing
        case .failed(let message): return .failed(message)
        }
    }

    /// The Low clip of one that plays from this device has to be asked for.
    private var qualities: [RecordingQuality] {
        let known = playing.availableQualities
        return playing.lowOnCamera != nil && hasCamera ? [.low] + known : known
    }

    private func choose(_ quality: RecordingQuality) {
        Task {
            await playback.choose(quality) { file in
                guard let session else { return nil }
                return await actions.address(of: file, on: session)
            }
        }
    }

    /// The list's, or else the video's own once it is there.
    private var resolution: CGSize? {
        if let listed = ClipInfo.resolution(of: playing.variant(for: quality)?.file) { return listed }
        guard state == .playing, let size = playback.engine?.player?.currentItem?.presentationSize,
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

    // MARK: - Its camera and bookmark

    private var actions: RecordingActions { shared ?? own }

    private var hasCamera: Bool { store?.cameras.contains { $0.id == recording.cameraID } == true }

    private var session: CameraSession? { hasCamera ? store?.session(for: recording.cameraID) : nil }

    private var isOnDevice: Bool {
        guard actions.hasLoadedBookmarks else { return recording.highQuality?.url.isFileURL == true }
        guard let item = recording.item(among: actions.bookmarks) else { return false }
        return hasCopy(item)
    }

    private func hasCopy(_ item: RecordingItem) -> Bool {
        actions.bookmarks(of: item, in: []).contains { actions.onDevice.contains($0.id) }
    }

    /// Nil when there is nothing that could be bookmarked, or no camera to get the clip from.
    private var bookmark: ClipBookmark? {
        guard actions.hasLoadedBookmarks, let item = recording.item(among: actions.bookmarks),
              item.isBookmarked || hasCamera else { return nil }
        return ClipBookmark(isOn: item.isBookmarked) {
            actions.perform(item.isBookmarked ? .removeBookmark : .bookmark, on: item, camera: RecordingActions.Camera(
                session: session, files: recording.highQuality?.file.map { [$0] } ?? [], name: recording.cameraName
            ))
        }
    }

    // MARK: - The clips around it

    private var strip: ClipStripView? {
        // Only once this clip counts as playing, so that no picture starts to load just before.
        guard playback.engine != nil else { return nil }
        let items = ClipStrip.around(recording.id, in: neighbors)
        guard items.count > 1 else { return nil }
        return ClipStripView(
            items: items, openID: recording.id, picture: { picture(of: $0) }, hasCopy: { hasCopy($0) }, open: open
        )
    }

    private func picture(of item: RecordingItem) -> ClipPictures.Source? {
        guard let store, let session = store.session(for: item.camera.deviceID) else { return nil }
        let source = RecordingPictureSource(session: session, channel: item.camera.channel, store: store)
        let bookmarks = actions.bookmarks(of: item, in: [])
        return { await source.url(of: item, bookmarks: bookmarks) }
    }
}

extension PlayableRecording {
    /// This clip as Recordings shows it, for its bookmark. Nil without a clip on the camera
    /// that a bookmark could be made from.
    func item(among bookmarks: [RecordingBookmark]) -> RecordingItem? {
        let camera = CameraChannelKey(deviceID: cameraID, channel: channel, label: cameraName)
        if let bookmark = bookmarks.first(where: { RecordingItem($0, camera: camera).id == id }) {
            return RecordingItem(bookmark, camera: camera)
        }
        guard let file = highQuality?.file else { return nil }
        let isBookmarked = bookmarks.contains {
            camera.isCamera($0.cameraID, channel: $0.channel) && RecordingsAutoPlay.recording(for: $0, in: [file]) != nil
        }
        return RecordingItem(
            ScopedRecording(file: file, cameraKey: camera),
            details: ClipDetails(low: lowQuality?.file ?? lowOnCamera, detections: detections), isBookmarked: isBookmarked
        )
    }
}
