import SwiftUI
import ReolinkAPI

/// One camera's recordings of one day, on Mac, iPhone and iPad.
///
/// Network state lives in `RecordingsLoader`, and playing, bookmarking and saving in
/// `RecordingActions`. This view holds the filter and the alert that opened it.
///
/// Mac and iPhone differ on purpose in one place here: only the Mac gives the
/// raw reply's sheet a minimum size, which would not fit an iPhone. What else
/// differs is in `RecordingGrid` and `RecordingsBar`.
public struct RecordingsView: View {
    private let session: CameraSession
    private let channel: ChannelStatus
    /// The time of the alert that opened this screen, if one did.
    private let scrollTarget: Date?
    private let camera: CameraChannelKey

    @Environment(CameraStore.self) private var store
    @State private var loader: RecordingsLoader
    @State private var actions = RecordingActions()
    @State private var alert: RecordingsAlert
    @State private var filter = RecordingFilter()
    @State private var shelf = Remembered<ShelfInput, [RecordingShelf.Section]>()
    @State private var showingRawResponse = false
    @State private var measuringPictures = false
    @State private var isOnScreen = true

    /// - Parameters:
    ///   - scrollTarget: The time of the alert that opens this screen.
    ///   - places: Where the home of this camera keeps things.
    public init(session: CameraSession, channel: ChannelStatus, places: HomePlaces, scrollTarget: Date? = nil) {
        self.session = session
        self.channel = channel
        self.scrollTarget = scrollTarget
        self.camera = CameraChannelKey(deviceID: session.entry.id, channel: channel.channel, label: channel.title)
        self._alert = State(wrappedValue: RecordingsAlert(at: scrollTarget))
        self._loader = State(wrappedValue: RecordingsLoader(
            source: session,
            channel: channel.channel,
            channelUID: channel.uid,
            initialDate: scrollTarget ?? Date(),
            cameraID: session.entry.id,
            cameraName: session.entry.displayName,
            index: places.recordings
        ))
    }

    public var body: some View {
        screen
            .task(id: LoadKey(day: loader.selectedDate, canSearch: canSearch)) { await reload() }
            .task { await loadBookmarks() }
            .onActive { if store.places.sample == nil { Task { await LateDescriptions.shared.fetch() } } }
            // SwiftUI cancels only the load in `task`, not one from a button.
            .onAppear { isOnScreen = true }
            .onDisappear {
                isOnScreen = false
                loader.cancel()
            }
            // An alert about the camera whose recordings are on screen already.
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                alert.arrive(at: target, filter: &filter)
                // The same alert again: with the same day, nothing would load, and
                // the clip would not play. It may also have been saved only now.
                if loader.selectedDate == target, !loader.isLoading { Task { await reload() } }
                loader.selectedDate = target
            }
            .onChange(of: loader.selectedDate) { _, day in alert.show(day) }
            .sheet(isPresented: $showingRawResponse) {
                RawResponseView(text: loader.lastRawResponse ?? "")
            }
            .sheet(isPresented: $measuringPictures) { ClipPictureCheckSheet(session: session, loader: loader) }
    }

    private var screen: some View {
        let bookmarks = ownBookmarks
        let sections = sections(bookmarks: bookmarks)
        let shown = sections.reduce(0) { $0 + $1.items.count }
        let state = RecordingsState(
            shown: shown, hasClips: !loader.files.isEmpty, filter: filter, isLoading: isLoading,
            isLoadingDetails: loader.isLoadingDetails, hasLoadedBookmarks: actions.hasLoadedBookmarks,
            error: loader.errorMessage,
            cannotSearch: canSearch ? nil : UnsearchableCameras(names: [channel.title]).reason
        )
        return RecordingsShelfView(
            state: state, day: loader.selectedDate, sections: sections, showsCamera: false, handlers: handlers,
            showAll: { filter = RecordingFilter() }, refresh: refresh
        ) {
            header
        }
        .modifier(RecordingsBar(
            day: $loader.selectedDate, filter: $filter, cameras: [], bookmarks: bookmarks.count,
            subtitle: state.subtitle(shown: shown, isLoading: isLoading && !filter.bookmarksOnly),
            picksDay: !filter.bookmarksOnly,
            daysWithClips: { await canSearch ? session.days(withClipsIn: $0, channel: channel.channel) : [] },
            refresh: refresh
        ) {
            if store.developerMode { developerItems }
        })
        .recordingActions(actions, neighbors: sections.flatMap(\.items), handlers: handlers)
    }

    // MARK: - Loading

    private struct LoadKey: Equatable {
        let day: Date
        /// Known for sure only once the camera has connected.
        let canSearch: Bool
    }

    private var canSearch: Bool { !session.hasNoWebAPI }

    private func reload() async {
        guard canSearch else { return }
        loader.captureRawResponses = store.developerMode
        await loader.reload()
        playAlert()
    }

    private func refresh() async {
        ClipPictures.shared.retryShown()
        await loadBookmarks()
        guard isOnScreen else { return }
        await reload()
    }

    private func loadBookmarks() async {
        guard store.places.sample == nil else { return }
        await actions.loadBookmarks(of: [camera.deviceID])
    }

    private func playAlert() {
        guard loader.phase == .ready, let clip = alert.takeClip(from: loader.files) else { return }
        play(RecordingItem(ScopedRecording(file: clip, cameraKey: camera), details: details(of: clip)))
    }

    // MARK: - Clips

    /// Whether the loader's clips are those of the picked day. The last day's stay until
    /// the new ones are there.
    private var isPickedDayLoaded: Bool {
        loader.filesDay.map { Calendar.current.isDate($0, inSameDayAs: loader.selectedDate) } ?? false
    }

    private var isLoading: Bool { loader.isLoading || !isPickedDayLoaded }

    /// A hub has one list for all of its cameras.
    private var ownBookmarks: [RecordingBookmark] {
        actions.bookmarks.filter { camera.isCamera($0.cameraID, channel: $0.channel) }
    }

    /// Everything that `makeSections` reads.
    private struct ShelfInput: Equatable {
        let camera: CameraChannelKey
        let files: [SearchFile]
        let details: [SearchFile.ID: ClipDetails]
        let day: Date
        let isDayLoaded: Bool
        let bookmarks: [RecordingBookmark]
        let filter: RecordingFilter
    }

    private func sections(bookmarks: [RecordingBookmark]) -> [RecordingShelf.Section] {
        let input = ShelfInput(
            camera: camera, files: loader.files, details: loader.details, day: loader.selectedDate,
            isDayLoaded: isPickedDayLoaded, bookmarks: bookmarks, filter: filter
        )
        return shelf.output(for: input) { makeSections(bookmarks: bookmarks) }
    }

    private func makeSections(bookmarks: [RecordingBookmark]) -> [RecordingShelf.Section] {
        if filter.bookmarksOnly {
            return RecordingShelf.byDay(bookmarks.map { RecordingItem($0, camera: camera) }, filter: filter)
        }
        guard isPickedDayLoaded else { return [] }
        let items = RecordingItem.clips(
            loader.files.map { ScopedRecording(file: $0, cameraKey: camera) },
            details: [camera: loader.details], bookmarks: bookmarks
        )
        return RecordingShelf.day(items, day: loader.selectedDate, filter: filter)
    }

    /// Also right after a load, when `loader.details` isn't there yet.
    private func details(of file: SearchFile) -> ClipDetails {
        loader.details[file.id]
            ?? ClipDetails(low: loader.subFileMatch(for: file), detections: loader.effectiveDetections(for: file))
    }

    private var actionCamera: RecordingActions.Camera {
        RecordingActions.Camera(
            session: session, files: loader.files, loadedDay: loader.phase == .ready ? loader.filesDay : nil,
            details: loader.details, name: cameraScopedName,
            // The list has the same problem, and shows it.
            loginFailed: { if canSearch { await loader.reload() } }
        )
    }

    private var handlers: RecordingHandlers {
        RecordingHandlers(
            open: { play($0) },
            perform: { actions.perform($0, on: $1, camera: actionCamera) },
            picture: { picture(of: $0) },
            hasLow: { bookmark, _ in RecordingActions.hasLow(bookmark, camera: actionCamera) },
            share: { actions.shareable($0, in: loader.files) }
        )
    }

    /// Plays in the quality chosen in Settings.
    private func play(_ item: RecordingItem) {
        actions.play(item, in: store.preferences.defaultRecordingQuality, camera: actionCamera)
    }

    private func picture(of item: RecordingItem) -> ClipPictures.Source? {
        // Until then it isn't known whether the clip has a Low one.
        if case .clip(let file, _) = item.content, loader.details[file.id] == nil { return nil }
        let source = RecordingPictureSource(session: session, channel: channel.channel, store: store)
        let bookmarks = actions.bookmarks(of: item, in: loader.files)
        return { await source.url(of: item, bookmarks: bookmarks) }
    }

    /// "Driveway · Home Hub", or one name when they are the same.
    private var cameraScopedName: String {
        let hub = session.entry.displayName
        let name = channel.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty || name == hub ? hub : "\(name) · \(hub)"
    }

    // MARK: - Above the clips

    @ViewBuilder
    private var header: some View {
        // A refresh can bring in a clip that was still being saved.
        if let missed = alert.missed, !filter.bookmarksOnly, RecordingsAutoPlay.bestMatch(for: missed, in: loader.files) == nil {
            Label(
                "No clip found around \(missed.formatted(date: .omitted, time: .shortened)). Here is the rest of the day.",
                systemImage: "info.circle"
            )
            .foregroundStyle(.secondary)
        }
        if store.developerMode, !filter.bookmarksOnly { kindsNote }
    }

    // MARK: - Developer Mode

    @ViewBuilder
    private var developerItems: some View {
        let whyOff = ClipPictureCheck.whyOff(
            on: session, channel: channel.channel, isLoading: loader.isLoading || loader.subFilesLoading
        )
        Section {
            if loader.lastRawResponse?.isEmpty == false {
                Button("Raw JSON", systemImage: "curlybraces") { showingRawResponse = true }
                    .help("Show the raw JSON response from the camera. Useful for diagnosing why detection icons don't match.")
            }
            if !loader.files.isEmpty {
                Button("Measure Clip Pictures", systemImage: "gauge.with.needle") { measuringPictures = true }
                    .disabled(whyOff != nil)
                    .help(whyOff ?? "Take a picture from the newest clips of this day, and show how long it took and how much was loaded.")
            }
        }
    }

    /// Where the kinds come from, or why there are none.
    @ViewBuilder
    private var kindsNote: some View {
        if !loader.alarmVideoEntries.isEmpty || !session.aiEventLog.isEmpty {
            let tagged = Set(loader.alarmVideoEntries.map(\.fileName)).count
            let live = session.aiEventLog.count
            note(
                "AI tags from Reolink Baichuan: \(tagged) tagged recording\(tagged == 1 ? "" : "s"), \(live) live event\(live == 1 ? "" : "s") this session.",
                systemImage: "antenna.radiowaves.left.and.right"
            )
        } else if loader.eventsUnsupported, !loader.alarmVideoLoading,
                  loader.files.allSatisfy({ loader.effectiveDetections(for: $0).isEmpty }) {
            note("AI tags aren't being delivered from this camera. CGI Search doesn't expose them, and the Baichuan event channel hasn't reported any events yet for this session — tags will appear here as new motion/AI events are pushed by the hub.", systemImage: "info.circle")
        }
    }

    private func note(_ text: LocalizedStringKey, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .foregroundStyle(.secondary)
            .font(.caption)
    }
}

// MARK: - Raw reply

/// The camera's reply to the last search, for finding out why detections don't
/// match. Developer mode only. It holds hardware ids, so it is never logged.
private struct RawResponseView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .focusable()
            .copyable([text])
            .navigationTitle("Raw Search Response")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem { ShareLink(item: text) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 480)
        #endif
    }
}
