import Combine
import OSLog
import ReolinkAPI
import SwiftUI

private let log = Logger(subsystem: "com.reolens.app", category: "recordings")

/// Playing, bookmarking and saving clips, for All Recordings and for one camera.
/// `recordingActions(_:neighbors:handlers:)` shows what comes of it.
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
        /// Called when a clip has no address, after the person was told.
        var loginFailed: (@MainActor () async -> Void)?
    }

    /// Where a clip plays from.
    enum Source: Equatable {
        /// On this device, in High.
        case copy(RecordingBookmark)
        case camera(SearchFile, ClipDetails)
        /// On the camera, on a day that isn't loaded, so only its name is known.
        case named(String, RecordingBookmark)
        /// Says why.
        case nothing(String)
    }

    private(set) var bookmarks: [RecordingBookmark] = []
    private(set) var hasLoadedBookmarks = false
    /// The bookmarks whose clips are on this device, so that no picture has to look for a file.
    private(set) var onDevice: Set<UUID> = []
    var nowPlaying: PlayableRecording?
    /// The clips that get a window as soon as the view sees them. `nowPlaying` stays nil then.
    private(set) var forWindows: [ClipForWindow] = []
    /// Shown at the bottom for a moment.
    private(set) var message: String?
    /// The bookmarks that go once the person confirms it. All are of one clip.
    fileprivate var removing: [RecordingBookmark] = []
    fileprivate var savePanelClip: ExportedClipDocument?
    fileprivate var showsSavePanel = false
    /// Whether several clips can be open, each in a window of its own.
    @ObservationIgnored private let opensWindows: Bool
    /// The clips that wait for the camera, by the item's ID.
    @ObservationIgnored private var playTasks: [RecordingItem.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var openingTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var messageTask: Task<Void, Never>?
    /// Whose bookmarks are loaded.
    @ObservationIgnored private var cameras: [UUID] = []
    /// Removed here. A saved list that is being read can still have them.
    @ObservationIgnored private var removed: Set<UUID> = []
    @ObservationIgnored private var changes: AnyCancellable?
    @ObservationIgnored private let removeBookmark: @MainActor (RecordingBookmark) async -> Bool
    @ObservationIgnored private let address: @MainActor (SearchFile, CameraSession) async throws -> URL
    @ObservationIgnored private let findLow: @MainActor (SearchFile, Int, CameraSession) async -> SearchFile?
    @ObservationIgnored private let lowTakesTooLong: @MainActor () async -> Void
    @ObservationIgnored private let openingTakesLong: @MainActor () async -> Void

    /// - Parameters:
    ///   - findLow: Asks the camera for the Low clip of one High clip, on this channel.
    ///   - lowTakesTooLong: Returns when High plays instead.
    ///   - openingTakesLong: Returns when it is time to say that a clip is being opened.
    init(
        removeBookmark: @escaping @MainActor (RecordingBookmark) async -> Bool = {
            await BookmarkAutoDownloader.shared.removeBookmark($0)
        },
        address: @escaping @MainActor (SearchFile, CameraSession) async throws -> URL = { try await $1.recordingURL(of: $0) },
        findLow: @escaping @MainActor (SearchFile, Int, CameraSession) async -> SearchFile? = { await $2.lowClip(for: $0, channel: $1) },
        lowTakesTooLong: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(3)) },
        openingTakesLong: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(500)) },
        opensWindows: Bool = RecordingActions.isOnMac
    ) {
        self.removeBookmark = removeBookmark
        self.address = address
        self.findLow = findLow
        self.lowTakesTooLong = lowTakesTooLong
        self.openingTakesLong = openingTakesLong
        self.opensWindows = opensWindows
        // Always posted on the main actor.
        changes = NotificationCenter.default.publisher(for: Self.bookmarksChanged).sink { [weak self] note in
            guard let self, note.object as? RecordingActions !== self,
                  let camera = note.userInfo?["camera"] as? UUID, self.cameras.contains(camera) else { return }
            Task { await self.loadBookmarks(of: self.cameras) }
        }
    }

    nonisolated static var isOnMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// Bookmarks were added or removed. The object is the `RecordingActions` that did it: a
    /// clip in its own window has another one than the screen it was opened from.
    private static let bookmarksChanged = Notification.Name("com.reolens.bookmarksChanged")

    private func tellOthers(about bookmark: RecordingBookmark) {
        NotificationCenter.default.post(
            name: Self.bookmarksChanged, object: self, userInfo: ["camera": bookmark.cameraID]
        )
    }

    func loadBookmarks(of cameras: [UUID]) async {
        self.cameras = cameras
        let found = await Self.savedBookmarks(of: cameras)
        if Task.isCancelled { return }
        bookmarks = found.all.filter { !removed.contains($0.id) }
        // Added, because a download can have ended since. A copy goes only with its bookmark.
        onDevice.formUnion(found.onDevice)
        hasLoadedBookmarks = true
    }

    /// Off the main actor, because iCloud Drive can be slow to answer.
    @concurrent
    nonisolated private static func savedBookmarks(of cameras: [UUID]) async -> (all: [RecordingBookmark], onDevice: Set<UUID>) {
        let all = cameras.flatMap { RecordingBookmarkStore.read(cameraID: $0) }
        return (all, Set(all.filter { BookmarkAutoDownloader.hasLocalClip(for: $0) }.map(\.id)))
    }

    /// The download of a bookmark's clip has ended.
    func clipSaved(_ bookmark: UUID) { onDevice.insert(bookmark) }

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
        // The copy is High. Low is only offered when the camera has it.
        case .play(let quality): play(item, in: quality, camera: camera, prefersCopy: quality == .high, isChosen: true)
        case .bookmark: bookmark(item, session: camera.session)
        case .removeBookmark: confirmRemoval(of: bookmarks(of: item, in: camera.files))
        case .save: save(item, camera: camera)
        }
    }

    // MARK: - Playing

    /// With one place for a clip, the last that was chosen wins, however long the camera takes
    /// for the others. With windows every clip opens, and only a new choice for the same one wins.
    /// - Parameters:
    ///   - prefersCopy: False when the person asked for the camera's Low clip.
    ///   - isChosen: Whether the person asked for this quality.
    func play(
        _ item: RecordingItem, in quality: RecordingQuality, camera: Camera, prefersCopy: Bool = true, isChosen: Bool = false
    ) {
        if opensWindows { playTasks[item.id]?.cancel() } else { cancelPlaying() }
        playTasks[item.id] = Task {
            // A canceled one has been taken out or replaced already.
            defer {
                if !Task.isCancelled {
                    playTasks[item.id] = nil
                    clearOpening()
                }
            }
            do {
                let origin = source(of: item, camera: camera, prefersCopy: prefersCopy)
                if var recording = try await recording(of: item, from: origin, quality: quality, camera: camera) {
                    recording.isQualityChosen = isChosen && recording.initialQuality == quality
                    if Task.isCancelled { recording.lateLow?.cancel() }
                    try Task.checkCancellation()
                    show(recording)
                }
            } catch {
                // Checked on the task, because a request reports a cancellation as its own error.
                if Task.isCancelled { return }
                if let copy = localClip(of: item, in: camera.files) {
                    show(Self.localCopy(of: copy, item, camera))
                } else {
                    say(ConnectFailureMessage.text(for: error))
                    await camera.loginFailed?()
                }
            }
        }
        sayOpening()
    }

    /// Only if it takes a while, and never in place of another message.
    private func sayOpening() {
        openingTask?.cancel()
        openingTask = Task {
            await openingTakesLong()
            if !Task.isCancelled, !playTasks.isEmpty, message == nil { say(Self.opening, stays: true) }
        }
    }

    /// Once no clip is being opened anymore.
    private func clearOpening() {
        guard playTasks.isEmpty else { return }
        openingTask?.cancel()
        if message == Self.opening { say(nil) }
    }

    private func show(_ recording: PlayableRecording) {
        if opensWindows {
            forWindows.append(ClipForWindow(recording: recording))
            return
        }
        // The same clip again changes nothing for the one that is open, so it keeps its own search.
        (nowPlaying?.id == recording.id ? recording : nowPlaying)?.lateLow?.cancel()
        nowPlaying = recording
    }

    func takeForWindows() -> [PlayableRecording] {
        let clips = forWindows.map(\.recording)
        forWindows = []
        return clips
    }

    /// When the screen goes, or the clip over it.
    func cancelPlaying() {
        for task in playTasks.values { task.cancel() }
        playTasks = [:]
        for clip in forWindows { clip.recording.lateLow?.cancel() }
        forWindows = []
        clearOpening()
    }

    fileprivate func clipClosed() {
        nowPlaying = nil
        // One that was chosen in the strip would open the clip again.
        cancelPlaying()
    }

    /// A copy on this device comes first, and also does when the camera can't be asked.
    func source(of item: RecordingItem, camera: Camera, prefersCopy: Bool = true) -> Source {
        let copy = localClip(of: item, in: camera.files)
        if prefersCopy, let copy { return .copy(copy) }
        let source = cameraSource(of: item, camera: camera)
        if case .nothing = source, let copy { return .copy(copy) }
        return source
    }

    private func cameraSource(of item: RecordingItem, camera: Camera) -> Source {
        guard camera.session != nil else { return .nothing(Self.notConnected) }
        switch item.content {
        case .clip(let file, let details):
            return .camera(file, details)
        case .bookmark(let bookmark):
            switch RecordingsAutoPlay.source(
                for: bookmark, in: camera.files, loadedDay: camera.loadedDay, hasOfflineCopy: false
            ) {
            case .offlineCopy: return .copy(bookmark)
            case .recording(let file): return .camera(file, camera.details[file.id] ?? ClipDetails())
            case .goneFromCamera: return .nothing(Self.goneFromCamera)
            case .dayNotOpen:
                guard let name = bookmark.sourceFileName else { return .nothing("Open this recording's day to play it.") }
                return .named(name, bookmark)
            }
        }
    }

    /// Whether the camera has a Low clip for a bookmark, as far as is known.
    static func hasLow(_ bookmark: RecordingBookmark, camera: Camera) -> Bool {
        RecordingsAutoPlay.recording(for: bookmark, in: camera.files).flatMap { camera.details[$0.id]?.low } != nil
    }

    private func localClip(of item: RecordingItem, in files: [SearchFile]) -> RecordingBookmark? {
        bookmarks(of: item, in: files).first { BookmarkAutoDownloader.hasLocalClip(for: $0) }
    }

    /// Nil when there is nothing to play, after the person was told why.
    private func recording(
        of item: RecordingItem, from source: Source, quality: RecordingQuality, camera: Camera
    ) async throws -> PlayableRecording? {
        switch source {
        case .copy(let bookmark):
            return Self.localCopy(of: bookmark, item, camera)
        case .nothing(let reason):
            say(reason)
            return nil
        case .camera(let file, var details):
            guard let session = camera.session else { return nil }
            var late: Task<SearchFile?, Never>?, isHandedOver = false
            defer { if !isHandedOver { late?.cancel() } }
            let copy = localClip(of: item, in: camera.files).map { BookmarkAutoDownloader.localFileURL(for: $0) }
            // Not known on another day, or while the day still loads. Without asking, High would
            // play on a phone that is to save data.
            if quality == .low, copy == nil, details.low == nil, camera.details[file.id] == nil {
                (details.low, late) = await lowClip(of: file, channel: item.camera.channel, on: session)
                try Task.checkCancellation()
            }
            var recording = try await self.recording(of: file, details, item, copy: copy, quality: quality, session: session)
            try Task.checkCancellation()
            if case .bookmark(let bookmark) = item.content { download(bookmark, named: file.name, from: session) }
            recording.lateLow = late
            isHandedOver = true
            return recording
        case .named(let name, let bookmark):
            // A bookmark covers its whole recording.
            let file = SearchFile(
                name: name, StartTime: ReolinkTime(date: bookmark.startDate), EndTime: ReolinkTime(date: bookmark.endDate)
            )
            return try await recording(of: item, from: .camera(file, ClipDetails()), quality: quality, camera: camera)
        }
    }

    private enum LowAnswer {
        /// Nil when the camera has none, or doesn't say.
        case found(SearchFile?)
        case takesTooLong
    }

    /// - Returns: The Low clip, or the search for it when that takes too long: it goes on.
    private func lowClip(
        of file: SearchFile, channel: Int, on session: CameraSession
    ) async -> (low: SearchFile?, late: Task<SearchFile?, Never>?) {
        // Whoever is first.
        let (answers, answer) = AsyncStream.makeStream(of: LowAnswer.self)
        let search = Task { await findLow(file, channel, session) }
        Task { answer.yield(.found(await search.value)) }
        let limit = Task {
            await lowTakesTooLong()
            answer.yield(.takesTooLong)
        }
        defer { limit.cancel() }
        for await first in answers {
            switch first {
            case .found(let low): return (low, nil)
            case .takesTooLong: return (nil, search)
            }
        }
        // Canceled.
        search.cancel()
        return (nil, nil)
    }

    /// Both qualities are signed up front, so the player can switch between them.
    /// - Parameter copy: The clip on this device, which is High.
    private func recording(
        of file: SearchFile, _ details: ClipDetails, _ item: RecordingItem, copy: URL?, quality: RecordingQuality,
        session: CameraSession
    ) async throws -> PlayableRecording {
        let url: URL
        if let copy { url = copy } else { url = try await address(file, session) }
        let high = PlayableRecording.Variant(url: url, file: file)
        var low: PlayableRecording.Variant?
        // safe: without the Low clip's address, High still plays.
        if let clip = details.low, let url = try? await address(clip, session) { low = .init(url: url, file: clip) }
        return PlayableRecording(
            id: item.id, displayName: file.name, cameraID: item.camera.deviceID, cameraName: item.camera.label,
            channel: item.camera.channel, startDate: file.startDate, endDate: file.endDate, detections: item.detections,
            highQuality: high, lowQuality: low, initialQuality: quality
        )
    }

    /// It plays at once. The camera is asked for its Low clip only when the person picks that.
    private static func localCopy(of bookmark: RecordingBookmark, _ item: RecordingItem, _ camera: Camera) -> PlayableRecording {
        let file: SearchFile?, low: SearchFile?
        switch item.content {
        case .clip(let clip, let details):
            file = clip
            low = details.low
        case .bookmark:
            file = RecordingsAutoPlay.recording(for: bookmark, in: camera.files)
            low = file.flatMap { camera.details[$0.id]?.low }
        }
        return PlayableRecording(
            bookmark: bookmark, id: item.id, cameraName: item.camera.label,
            url: BookmarkAutoDownloader.localFileURL(for: bookmark), file: file, low: low,
            detections: item.detections.isEmpty ? nil : item.detections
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
        tellOthers(about: bookmark)
        Task {
            let outcome = await BookmarkAutoDownloader.shared.enqueueIfMissing(bookmark: bookmark, session: session)
            say(outcome == .notLoggedIn ? "Bookmarked." : "Bookmarked — downloading…")
        }
    }

    /// Asks first.
    func confirmRemoval(of bookmarks: [RecordingBookmark]) { removing = bookmarks }

    /// Gone from the screen at once, and back if that failed.
    func remove(_ chosen: [RecordingBookmark]) {
        removing = []
        let ids = Set(chosen.map(\.id))
        removed.formUnion(ids)
        bookmarks.removeAll { ids.contains($0.id) }
        Task {
            for bookmark in chosen {
                if await removeBookmark(bookmark) {
                    tellOthers(about: bookmark)
                    continue
                }
                removed.remove(bookmark.id)
                bookmarks.append(bookmark)
                say(Self.removeFailed)
            }
        }
    }

    // MARK: - Sharing

    /// To share or to drag out. Nil until the clip is on this device.
    func shareable(_ item: RecordingItem, in files: [SearchFile]) -> BookmarkClipTransferable? {
        bookmarks(of: item, in: files).first { onDevice.contains($0.id) }.map {
            BookmarkClipTransferable(bookmark: $0, cameraName: item.camera.label)
        }
    }

    // MARK: - Saving

    /// Cuts the clip to the bookmark, then hands it to Photos or a save panel.
    private func save(_ item: RecordingItem, camera: Camera) {
        // Two saves would write the same cut copy.
        guard saveTask == nil, let bookmark = bookmarks(of: item, in: camera.files).first else { return }
        let file: SearchFile?
        switch RecordingsAutoPlay.source(
            for: bookmark, in: camera.files, loadedDay: camera.loadedDay,
            hasOfflineCopy: BookmarkAutoDownloader.hasLocalClip(for: bookmark)
        ) {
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
                // Recent ones may still be shared or dragged. Those go later, or at the next launch.
                ClipExportCoordinator.pruneStaging()
            }
            do {
                let clip = try await cut(bookmark, file: file, camera: camera)
                try Task.checkCancellation()
                try await handOver(clip)
            } catch {
                // Checked on the task, because cutting a clip reports a cancellation as its own error.
                if Task.isCancelled {
                    say(nil)
                } else {
                    let failure = error as? SaveFailed
                    log.error("Couldn't save a clip: \(ConnectErrorDetail.codes(for: failure?.cause ?? error), privacy: .public)")
                    say(failure?.text ?? ClipExportCoordinatorError.sentence)
                }
            }
        }
    }

    /// - Parameter file: The bookmark's recording, if it is known.
    private func cut(_ bookmark: RecordingBookmark, file: SearchFile?, camera: Camera) async throws -> URL {
        var source = BookmarkAutoDownloader.localFileURL(for: bookmark)
        if !BookmarkAutoDownloader.hasLocalClip(for: bookmark), let name = file?.name ?? bookmark.sourceFileName {
            guard let session = camera.session else { throw SaveFailed(text: "Export failed: \(Self.notConnected)") }
            let url: URL
            do {
                url = try await session.recordingURL(source: name, length: file?.durationSeconds ?? bookmark.duration)
            } catch {
                throw SaveFailed(text: "Export failed: \(ConnectFailureMessage.text(for: error))", cause: error)
            }
            do {
                source = try await PlayableRecordingTransferable.fullDownload(from: url, camera: bookmark.cameraID)
            } catch {
                throw SaveFailed(text: ClipMessage.notLoaded, cause: error)
            }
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
        say(ClipMessage.text(for: await ClipPhotosSaver.save(videoFileURL: clip)))
    }

    fileprivate func savePanelClosed(_ result: Result<URL, any Error>?) {
        savePanelClip = nil   // It holds the whole clip.
        switch result {
        case .success: say(ClipMessage.saved)
        case .failure(let error):
            log.error("Couldn't write a clip: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            say(ClipMessage.notSaved)
        case nil: break
        }
    }

    /// When the screen goes.
    func cancelSaving() { saveTask?.cancel() }

    /// What went wrong, in our own words. The system's can name the file, and with it the
    /// camera, or quote the camera's address.
    private struct SaveFailed: Error {
        let text: String
        /// Only for the log.
        var cause: (any Error)?
    }

    // MARK: - Messages

    private static let opening = "Opening…"
    private static let removeFailed = "Couldn't remove the bookmark."
    private static let goneFromCamera = "This recording is no longer on the camera."
    nonisolated static let notConnected = "Camera not connected — open it once, then try again."

    /// Also reads it to VoiceOver, which doesn't notice it by itself.
    func say(_ text: String?, stays: Bool = false) {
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
    /// - Parameters:
    ///   - neighbors: The clips on the screen, in their order.
    ///   - handlers: What they can do.
    func recordingActions(
        _ actions: RecordingActions, neighbors: [RecordingItem], handlers: RecordingHandlers
    ) -> some View {
        modifier(RecordingActionsPresenter(actions: actions, neighbors: neighbors, handlers: handlers))
    }

    /// Only the messages, and the question before a bookmark is removed.
    /// - Parameter isInFront: False while a clip covers this view, because two views can't ask at once.
    func recordingMessages(_ actions: RecordingActions, isInFront: Bool = true) -> some View {
        modifier(RecordingMessages(actions: actions, isInFront: isInFront))
    }
}

/// Why a clip can't be had, when no request failed.
enum ClipProblem: Error {
    /// Its copy is gone, and it isn't known which clip on the camera it was.
    case notOnDevice
    case notConnected

    var text: String {
        switch self {
        case .notOnDevice: "This clip is no longer on this device."
        case .notConnected: RecordingActions.notConnected
        }
    }
}

/// What is said about a clip that is saved or shared. The system's own texts can name the
/// file, and with it the camera, or quote the camera's address.
enum ClipMessage {
    static let saved = "Saved."
    static let notLoaded = "Couldn't get the clip. Check the connection and this device's free space, then try again."
    static let notSaved = "Couldn't save the clip there. Check the free space or choose another folder."

    static func text(for result: ClipPhotosSaver.Result) -> String {
        switch result {
        case .saved: "Saved to Photos."
        case .denied: "Photos access denied. Enable it in Settings to save clips."
        case .unsupported: "Save to Photos isn't supported on this platform."
        case .noFile: "Couldn't prepare the clip file."
        case .failed: ClipPhotosSaver.failed
        }
    }
}

private struct RecordingActionsPresenter: ViewModifier {
    @Bindable var actions: RecordingActions
    let neighbors: [RecordingItem]
    let handlers: RecordingHandlers

    func body(content: Content) -> some View {
        content
            // Only iPhone and iPad play over this view.
            .recordingMessages(actions, isInFront: actions.nowPlaying == nil)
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
            .onDisappear {
                actions.cancelPlaying()
                actions.cancelSaving()
            }
            #if os(macOS)
            .clipWindows(actions)
            #else
            .clipPlayer(
                Binding { actions.nowPlaying } set: { if let clip = $0 { actions.nowPlaying = clip } else { actions.clipClosed() } },
                neighbors: neighbors, handlers: handlers
            )
            #endif
            // The clip over this view shows this screen's messages, and changes its bookmarks.
            .environment(actions)
    }
}

private struct RecordingMessages: ViewModifier {
    let actions: RecordingActions
    let isInFront: Bool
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
            .confirmationDialog(
                "Remove bookmark?",
                isPresented: Binding { isInFront && !actions.removing.isEmpty } set: { if !$0 { actions.removing = [] } },
                presenting: actions.removing
            ) { bookmarks in
                Button("Remove bookmark", role: .destructive) { actions.remove(bookmarks) }
                Button("Cancel", role: .cancel) {}
            } message: { bookmarks in
                if bookmarks.contains(where: { actions.onDevice.contains($0.id) }) {
                    Text("Removes the bookmark and the downloaded clip from this device. The original recording on the camera isn't affected.")
                } else {
                    Text("Removes the bookmark. The original recording on the camera isn't affected.")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: BookmarkAutoDownloader.didSaveClip)) { note in
                if let bookmark = note.object as? UUID { actions.clipSaved(bookmark) }
            }
    }
}
