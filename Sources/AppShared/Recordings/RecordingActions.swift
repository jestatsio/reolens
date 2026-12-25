import OSLog
import ReolinkAPI
import SwiftUI

private let log = Logger(subsystem: "com.reolens.app", category: "recordings")

/// Playing, bookmarking and saving clips, for All Recordings and for one camera.
/// `recordingActions(_:)` shows what comes of it.
@MainActor
@Observable
final class RecordingActions {
    /// What is known about the camera of a clip.
    struct Camera {
        /// Nil for a camera that isn't there anymore.
        let session: CameraSession?
        /// Its clips that are loaded, newest first.
        var files: [SearchFile] = []
        /// The day of `files`, once they are all there.
        var loadedDay: Date?
        var details: [SearchFile.ID: ClipDetails] = [:]
        /// For the file name of a saved clip.
        var name: String
    }

    private(set) var bookmarks: [RecordingBookmark] = []
    private(set) var hasLoadedBookmarks = false
    var nowPlaying: PlayableRecording?
    /// Shown at the bottom for a moment.
    private(set) var message: String?
    /// The bookmarks that go once the person confirms it. All are of one clip.
    fileprivate var removing: [RecordingBookmark] = []
    fileprivate var savePanelClip: ExportedClipDocument?
    fileprivate var showsSavePanel = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var messageTask: Task<Void, Never>?

    /// Off the main thread, because iCloud Drive can be slow to answer.
    func loadBookmarks(of cameras: [UUID]) async {
        let found = await Task.detached(priority: .userInitiated) {
            cameras.flatMap { RecordingBookmarkStore.read(cameraID: $0) }
        }.value
        if Task.isCancelled { return }
        bookmarks = found
        hasLoadedBookmarks = true
    }

    /// The bookmarks made from this clip, or the one that it shows.
    func bookmarks(of item: RecordingItem, in files: [SearchFile]) -> [RecordingBookmark] {
        switch item.content {
        case .bookmark(let bookmark):
            return [bookmark]
        case .clip(let file, _):
            guard item.isBookmarked else { return [] }
            // A search finds clips of other days, too.
            let files = files.contains(file) ? files : [file]
            return bookmarks.filter {
                item.camera.isCamera($0.cameraID, channel: $0.channel)
                    && RecordingsAutoPlay.recording(for: $0, in: files)?.id == file.id
            }
        }
    }

    func perform(_ action: RecordingAction, on item: RecordingItem, camera: Camera) {
        switch action {
        case .play(let quality): play(item, in: quality, camera: camera)
        case .bookmark: bookmark(item, session: camera.session)
        case .removeBookmark: removing = bookmarks(of: item, in: camera.files)
        case .save: save(item, camera: camera)
        }
    }

    // MARK: - Playing

    /// - Parameter loginFailed: Called when the camera's clip has no address, after the person was told.
    func play(
        _ item: RecordingItem, in quality: RecordingQuality, camera: Camera, loginFailed: (@MainActor () async -> Void)? = nil
    ) {
        Task {
            do {
                if let recording = try await recording(for: item, quality: quality, camera: camera) { nowPlaying = recording }
            } catch {
                // Bookmarked clips can be on this device.
                if let copy = bookmarks(of: item, in: camera.files).first(where: BookmarkAutoDownloader.hasLocalClip) {
                    nowPlaying = Self.localCopy(of: copy, item)
                } else {
                    say(ConnectFailureMessage.text(for: error))
                    await loginFailed?()
                }
            }
        }
    }

    /// Nil when there is nothing to play, after the person was told why.
    private func recording(for item: RecordingItem, quality: RecordingQuality, camera: Camera) async throws -> PlayableRecording? {
        switch item.content {
        case .clip(let file, let details):
            guard let session = camera.session else { return tell(Self.notConnected) }
            return try await Self.recording(of: file, details, item, quality: quality, session: session)
        case .bookmark(let bookmark):
            switch Self.source(for: bookmark, camera: camera) {
            case .offlineCopy:
                return Self.localCopy(of: bookmark, item)
            case .goneFromCamera:
                return tell(Self.goneFromCamera)
            case .recording(let file):
                guard let session = camera.session else { return tell(Self.notConnected) }
                let details = camera.details[file.id] ?? ClipDetails()
                let recording = try await Self.recording(of: file, details, item, quality: quality, session: session)
                download(bookmark, named: file.name, from: session)
                return recording
            case .dayNotOpen:
                guard let session = camera.session else { return tell(Self.notConnected) }
                guard let name = bookmark.sourceFileName else { return tell("Open this recording's day to play it.") }
                let url = try await session.recordingURL(source: name, length: bookmark.duration)
                download(bookmark, named: name, from: session)
                return PlayableRecording(bookmark: bookmark, cameraName: item.camera.label, url: url, fileName: name)
            }
        }
    }

    /// Both qualities are signed up front, so the player can switch between them.
    private static func recording(
        of file: SearchFile, _ details: ClipDetails, _ item: RecordingItem, quality: RecordingQuality, session: CameraSession
    ) async throws -> PlayableRecording {
        let high = PlayableRecording.Variant(url: try await session.recordingURL(of: file), file: file)
        var low: PlayableRecording.Variant?
        // safe: without the Low clip's address, High still plays.
        if let clip = details.low, let url = try? await session.recordingURL(of: clip) { low = .init(url: url, file: clip) }
        return PlayableRecording(
            id: item.id, displayName: file.name, cameraID: item.camera.deviceID, cameraName: item.camera.label,
            channel: item.camera.channel, startDate: file.startDate, endDate: file.endDate, detections: item.detections,
            highQuality: high, lowQuality: low, initialQuality: quality
        )
    }

    private static func localCopy(of bookmark: RecordingBookmark, _ item: RecordingItem) -> PlayableRecording {
        PlayableRecording(
            bookmark: bookmark, cameraName: item.camera.label, url: BookmarkAutoDownloader.localFileURL(for: bookmark)
        )
    }

    private static func source(for bookmark: RecordingBookmark, camera: Camera) -> RecordingsAutoPlay.BookmarkSource {
        RecordingsAutoPlay.source(
            for: bookmark, in: camera.files, loadedDay: camera.loadedDay,
            hasOfflineCopy: BookmarkAutoDownloader.hasLocalClip(for: bookmark)
        )
    }

    /// So that the next time it plays without the camera.
    private func download(_ bookmark: RecordingBookmark, named name: String, from session: CameraSession) {
        Task { await BookmarkAutoDownloader.shared.enqueueIfMissing(bookmark: bookmark, session: session, fallbackFileName: name) }
    }

    // MARK: - Bookmarks

    private func bookmark(_ item: RecordingItem, session: CameraSession?) {
        guard case .clip(let file, _) = item.content, let session, let bookmark = RecordingBookmark(
            file: file, cameraID: item.camera.deviceID, channel: item.camera.channel, detections: item.detections
        ) else {
            say("Couldn't save the bookmark.")
            return
        }
        do {
            try RecordingBookmarkStore.add(bookmark)
        } catch {
            log.warning("Couldn't save bookmark: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            say("Couldn't save the bookmark.")
            return
        }
        bookmarks.append(bookmark)
        Task {
            let outcome = await BookmarkAutoDownloader.shared.enqueueIfMissing(bookmark: bookmark, session: session)
            say(outcome == .notLoggedIn ? "Bookmarked." : "Bookmarked — downloading…")
        }
    }

    /// Gone from the screen at once, and back if that failed.
    fileprivate func remove(_ removed: [RecordingBookmark]) {
        removing = []
        let ids = Set(removed.map(\.id))
        bookmarks.removeAll { ids.contains($0.id) }
        Task {
            for bookmark in removed {
                if await BookmarkAutoDownloader.shared.removeBookmark(bookmark) { continue }
                bookmarks.append(bookmark)
                say(Self.removeFailed)
            }
        }
    }

    // MARK: - Saving

    /// Cuts the clip to the bookmark, then hands it to Photos or a save panel.
    private func save(_ item: RecordingItem, camera: Camera) {
        // Two saves would write the same cut copy.
        guard saveTask == nil, let bookmark = bookmarks(of: item, in: camera.files).first else { return }
        let file: SearchFile?
        switch Self.source(for: bookmark, camera: camera) {
        case .recording(let found):
            file = found
        case .offlineCopy:
            file = nil
        case .goneFromCamera:
            say(Self.goneFromCamera)
            return
        case .dayNotOpen:
            guard bookmark.sourceFileName != nil else {
                say("Open this recording's day in Recordings to export.")
                return
            }
            file = nil
        }
        say("Preparing clip…", stays: true)
        saveTask = Task {
            defer {
                saveTask = nil
                // Nothing else clears the cut copies. Recent ones may still be in use.
                ClipExportCoordinator.pruneStaging(olderThan: 30)
            }
            do {
                let clip = try await cut(bookmark, file: file, camera: camera)
                try Task.checkCancellation()
                try await handOver(clip)
            } catch {
                // Checked on the task, because cutting a clip reports a cancellation as its own error.
                if Task.isCancelled { say(nil) } else { say("Export failed: \(Self.text(for: error))") }
            }
        }
    }

    /// - Parameter file: The bookmark's recording, if it is known.
    private func cut(_ bookmark: RecordingBookmark, file: SearchFile?, camera: Camera) async throws -> URL {
        var source = BookmarkAutoDownloader.localFileURL(for: bookmark)
        if !BookmarkAutoDownloader.hasLocalClip(for: bookmark), let name = file?.name ?? bookmark.sourceFileName {
            guard let session = camera.session else { throw NotConnected() }
            let url: URL
            do {
                url = try await session.recordingURL(source: name, length: file?.durationSeconds ?? bookmark.duration)
            } catch {
                throw LoginFailed(reason: ConnectFailureMessage.text(for: error))
            }
            source = try await PlayableRecordingTransferable.fullDownload(from: url, camera: bookmark.cameraID)
        }
        // A bookmark covers its whole recording, so without the file they start together.
        let start = file?.startDate ?? bookmark.startDate
        let from = max(0, bookmark.startDate.timeIntervalSince(start))
        let to = max(from, bookmark.endDate.timeIntervalSince(start))
        return try await ClipExportCoordinator.stage(ClipExportRequest(
            sources: [.init(url: source, range: from...to)],
            suggestedFilename: ClipExportCoordinator.suggestedFilename(
                cameraName: camera.name, start: bookmark.startDate, timeZone: .current
            )
        )).stagedURL
    }

    private func handOver(_ clip: URL) async throws {
        guard ClipExportDestination.forSaving == .photos else {
            savePanelClip = ExportedClipDocument(data: try Data(contentsOf: clip), suggestedFilename: clip.lastPathComponent)
            say(nil)
            showsSavePanel = true
            return
        }
        switch await ClipPhotosSaver.save(videoFileURL: clip) {
        case .saved: say("Saved to Photos.")
        case .denied: say("Photos access denied. Enable it in Settings to save clips.")
        case .unsupported: say("Save to Photos isn't supported on this platform.")
        case .noFile: say("Couldn't prepare the clip file.")
        case .failed(let message): say("Couldn't save: \(message)")
        }
    }

    fileprivate func savePanelClosed(_ result: Result<URL, any Error>?) {
        savePanelClip = nil   // It holds the whole clip.
        switch result {
        case .success: say("Saved.")
        case .failure(let error): say("Couldn't save: \(error.localizedDescription)")
        case nil: break
        }
    }

    /// When the screen goes.
    func cancelSaving() { saveTask?.cancel() }

    /// The system's text for a failed login can quote the camera's address.
    private struct LoginFailed: Error { let reason: String }
    private struct NotConnected: Error {}

    private static func text(for error: any Error) -> String {
        switch error {
        case let error as LoginFailed: error.reason
        case is NotConnected: notConnected
        default: error.localizedDescription
        }
    }

    // MARK: - Messages

    private static let removeFailed = "Couldn't remove the bookmark."
    private static let goneFromCamera = "This recording is no longer on the camera."
    private static let notConnected = "Camera not connected — open it once, then try again."

    private func tell(_ text: String) -> PlayableRecording? {
        say(text)
        return nil
    }

    /// Also reads it to VoiceOver, which doesn't notice it by itself.
    private func say(_ text: String?, stays: Bool = false) {
        messageTask?.cancel()
        message = text
        guard let text else { return }
        AccessibilityNotification.Announcement(text).post()
        guard !stays else { return }
        messageTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { message = nil }
        }
    }
}

// MARK: - On screen

extension View {
    /// The player, the messages and the questions of `actions`.
    func recordingActions(_ actions: RecordingActions) -> some View {
        modifier(RecordingActionsPresenter(actions: actions))
    }
}

private struct RecordingActionsPresenter: ViewModifier {
    @Bindable var actions: RecordingActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message = actions.message {
                    Text(message)
                        .font(.callout.weight(.semibold))
                        .reolensGlassToast()
                        .padding(16)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: actions.message)
            .sheet(item: $actions.nowPlaying) { recording in
                RecordingPlayerSheet(recording: recording)
                    // The camera has enough to do with the clip.
                    .onAppear { ClipPictures.shared.setPlaying(recording.id, true) }
                    .onDisappear { ClipPictures.shared.setPlaying(recording.id, false) }
            }
            .confirmationDialog(
                "Remove bookmark?",
                isPresented: Binding { !actions.removing.isEmpty } set: { if !$0 { actions.removing = [] } },
                presenting: actions.removing
            ) { bookmarks in
                Button("Remove bookmark", role: .destructive) { actions.remove(bookmarks) }
                Button("Cancel", role: .cancel) {}
            } message: { bookmarks in
                if bookmarks.contains(where: BookmarkAutoDownloader.hasLocalClip) {
                    Text("Removes the bookmark and the downloaded clip from this device. The original recording on the camera isn't affected.")
                } else {
                    Text("Removes the bookmark. The original recording on the camera isn't affected.")
                }
            }
            .fileExporter(
                isPresented: $actions.showsSavePanel,
                document: actions.savePanelClip,
                contentTypes: [.mpeg4Movie],
                defaultFilename: actions.savePanelClip?.suggestedFilename
            ) { result in
                actions.savePanelClosed(result)
            } onCancellation: {
                actions.savePanelClosed(nil)
            }
            .onDisappear { actions.cancelSaving() }
    }
}
