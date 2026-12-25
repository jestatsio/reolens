import ReolinkAPI
import SwiftUI

/// The recordings of all cameras for one day, and the search across days.
///
/// Mac and the others differ on purpose: the search field is in the Mac's toolbar, and
/// under the title on iPhone and iPad. What else differs is in `RecordingGrid` and
/// `RecordingsBar`.
public struct AllRecordingsView: View {
    /// The cameras and hubs whose recordings show.
    public let sessions: [CameraSession]

    @Environment(CameraStore.self) private var store
    @State private var model: AllRecordingsModel
    @State private var actions = RecordingActions()
    @State private var search: RecordingSearch
    @State private var day = Date()
    @State private var filter = RecordingFilter()
    @State private var searchText = ""
    @State private var following: FollowRequest?
    @State private var shelf = Remembered<ShelfInput, [RecordingShelf.Section]>()

    /// - Parameter places: Where the home of these cameras keeps things.
    public init(sessions: [CameraSession], places: HomePlaces) {
        self.sessions = sessions
        let isUsersHome = places.sample == nil
        let descriptions: @MainActor () async -> [EventDescription] = {
            guard isUsersHome else { return [] }
            return await EventDescriptions.shared.all()
        }
        self._model = State(wrappedValue: AllRecordingsModel(
            cache: places.recordingLists, index: places.recordings, descriptions: descriptions
        ))
        self._search = State(wrappedValue: RecordingSearch(
            index: places.recordings, history: places.searches, descriptions: descriptions
        ))
    }

    public var body: some View {
        screen
            .searchable(
                text: $searchText, placement: searchPlacement, prompt: "Search Recordings"
            )
            .onSubmit(of: .search) { search.remember(searchText) }
            .onAppear { model.appeared() }
            .task(id: scope.reloadKey(day: day)) { await model.reload(scope, day: day) }
            .task(id: sessions.map(\.entry.id)) { await loadBookmarks() }
            .task(id: searchText) { await search.run(searchText, cameras: searchHints) }
            .task(id: sessions.map(\.entry.id)) {
                guard isUsersHome else { return }
                for await _ in NotificationCenter.default.notifications(named: EventDescriptions.didChange) {
                    await model.descriptionsChanged(scope)
                    await search.run(searchText, cameras: searchHints)
                }
            }
            .onActive { if isUsersHome { Task { await LateDescriptions.shared.fetch() } } }
            // Back after it hadn't answered. One whose cameras weren't known changes the
            // reload key instead.
            .onChange(of: connected) { before, now in
                guard now.subtracting(before).contains(where: { model.isMissing($0) }) else { return }
                Task { await model.reload(scope, day: day) }
            }
            .onDisappear { model.disappeared() }
    }

    private var screen: some View {
        let cameras = cameras
        let bookmarks = bookmarkItems(cameras)
        let sections = sections(cameras: cameras, bookmarks: bookmarks)
        let shown = sections.reduce(0) { $0 + $1.items.count }
        // Clips of all days come from this device, so nothing is loading there.
        let isLoading = !showsAllDays && model.isLoading(with: askedSessions.map(\.expectedStatus))
        let missing = missing(cameras).text, unsearchable = unsearchable(cameras)
        let state = RecordingsState(
            shown: shown, hasClips: !model.rows.isEmpty, filter: filter, isLoading: isLoading,
            isLoadingDetails: model.isLoadingDetails, hasLoadedBookmarks: actions.hasLoadedBookmarks, missing: missing,
            cannotSearch: unsearchable.reason
        )
        let described = isSearching ? search.described.filter(filter.allows) : []
        return Group {
            if isSearching {
                RecordingSearchResults(
                    search: search, text: $searchText, sections: sections, described: described, cameras: cameras,
                    handlers: handlers, showAll: showAll, showDay: showDay
                )
            } else {
                RecordingsShelfView(
                    state: state, day: day, note: unsearchable.note, sections: sections, showsCamera: true,
                    handlers: handlers, showAll: showAll, refresh: refresh
                ) {
                    if !filter.bookmarksOnly {
                        if let missing {
                            MissingClipsRow(text: missing, isLoading: isLoading) { Task { await refresh() } }
                        }
                        if let digest = model.digest { TodayDigestRow(digest: digest) }
                    }
                }
            }
        }
        .modifier(RecordingsBar(
            day: $day, filter: $filter, cameras: cameras, bookmarks: bookmarks.count,
            // Descriptions aren't clips.
            subtitle: shown == 0 && !described.isEmpty ? "" : state.subtitle(shown: shown, isLoading: isLoading),
            picksDay: !showsAllDays,
            daysWithClips: daysWithClips, refresh: refresh
        ) {
            EmptyView()
        })
        .toolbar {
            let request = followRequest(cameras)
            // Only for one day.
            if !showsAllDays, !request.cameras.isEmpty {
                ToolbarItem { FollowButton { following = request } }
            }
        }
        .followScreen($following)
        .recordingActions(actions, neighbors: sections.flatMap(\.items), handlers: handlers)
    }

    private var searchPlacement: SearchFieldPlacement {
        #if os(iOS)
        .navigationBarDrawer(displayMode: .always)
        #else
        .toolbar
        #endif
    }

    // MARK: - Cameras

    /// Those that can be asked for their clips. The others still have their bookmarks here.
    private var askedSessions: [CameraSession] { sessions.filter { !$0.hasNoWebAPI } }

    private var cameras: [CameraChannelKey] {
        sessions.flatMap { session in
            CameraChannelKey.all(
                of: session.liveChannels, on: session.entry.id, named: session.entry.displayName,
                isOnlyDevice: sessions.count == 1
            )
        }
    }

    private var scope: AllRecordingsModel.Scope {
        let sessions = askedSessions
        let asked = cameras.compactMap { camera in
            sessions.first { $0.entry.id == camera.deviceID }.map { (session: $0, camera: camera) }
        }
        let sources = asked.map { session, camera in
            AllRecordingsLoader.ChannelSource(
                source: session, camera: camera,
                channelUID: session.liveChannels.first { $0.channel == camera.channel }?.uid
            )
        }
        return AllRecordingsModel.Scope(
            hubs: Set(sessions.map(\.entry.id)),
            cameras: asked.map(\.camera),
            sources: sources,
            clips: { AllRecordingsLoader.clipsStream(from: sources, day: $0) }
        )
    }

    private var connected: Set<UUID> { Set(sessions.filter { $0.status == .connected }.map(\.entry.id)) }

    private func missing(_ cameras: [CameraChannelKey]) -> MissingClips {
        MissingClips(devices: devices(askedSessions, cameras), unanswered: model.unanswered, filter: filter)
    }

    private func unsearchable(_ cameras: [CameraChannelKey]) -> UnsearchableCameras {
        UnsearchableCameras(
            devices: devices(sessions.filter(\.hasNoWebAPI), cameras), others: devices(askedSessions, cameras), filter: filter
        )
    }

    private func devices(_ sessions: [CameraSession], _ cameras: [CameraChannelKey]) -> [MissingClips.Device] {
        sessions.map { session in
            MissingClips.Device(
                name: session.entry.displayName, id: session.entry.id, status: session.expectedStatus,
                cameras: cameras.filter { $0.deviceID == session.entry.id }
            )
        }
    }

    /// This day, on the cameras that were chosen in the filter, or all.
    private func followRequest(_ cameras: [CameraChannelKey]) -> FollowRequest {
        let sessions = askedSessions, devices = Set(sessions.map(\.entry.id))
        return FollowRequest(sessions: sessions, cameras: cameras.filter {
            devices.contains($0.deviceID) && (filter.cameras.isEmpty || filter.shows($0))
        }, day: day)
    }

    private func session(of camera: CameraChannelKey) -> CameraSession? {
        sessions.first { $0.entry.id == camera.deviceID }
    }

    /// For cameras that were chosen in the filter, or all.
    private func daysWithClips(in month: Date) async -> Set<Int> {
        let sources = scope.sources.filter { filter.cameras.isEmpty || filter.shows($0.camera) }
        return await AllRecordingsLoader.daysWithClips(in: month, from: sources)
    }

    // MARK: - Loading

    private func refresh() async {
        ClipPictures.shared.retryShown()
        connectAgain()
        await model.refresh({ scope }, day: { day }, after: { await loadBookmarks() })
    }

    /// Not awaited, because a device that is gone takes long to give up on. One that refused its
    /// password isn't asked again by this, and one without a web API has nothing to search.
    private func connectAgain() {
        for session in askedSessions {
            switch session.status {
            case .disconnected, .error: Task { await session.connect() }
            case .connecting, .connected: break
            }
        }
    }

    /// The demo has no descriptions or bookmarks, and must not touch the user's.
    private var isUsersHome: Bool { store.places.sample == nil }

    private func loadBookmarks() async {
        guard isUsersHome else { return }
        await actions.loadBookmarks(of: sessions.map(\.entry.id))
    }

    // MARK: - Clips

    private var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var showsAllDays: Bool { isSearching || filter.bookmarksOnly }

    private var searchHints: [RecordingNLSearcher.CameraHint] {
        sessions.map { RecordingNLSearcher.CameraHint(cameraID: $0.entry.id, name: $0.entry.displayName) }
    }

    private func showAll() { filter = RecordingFilter() }

    /// All clips of the day that a description is from.
    private func showDay(_ day: Date) {
        self.day = day
        filter = RecordingFilter()
        searchText = ""
    }

    /// Also those of a camera that isn't connected, under the name of its device.
    private func bookmarkItems(_ cameras: [CameraChannelKey]) -> [RecordingItem] {
        actions.bookmarks.compactMap { bookmark in
            if let camera = cameras.first(where: { $0.isCamera(bookmark.cameraID, channel: bookmark.channel) }) {
                return RecordingItem(bookmark, camera: camera)
            }
            return sessions.first { $0.entry.id == bookmark.cameraID }.map { session in
                RecordingItem(bookmark, camera: CameraChannelKey(
                    deviceID: bookmark.cameraID, channel: bookmark.channel, label: session.entry.displayName
                ))
            }
        }
    }

    /// Everything that `makeSections` reads. What is typed isn't here, only what it found.
    private struct ShelfInput: Equatable {
        let cameras: [CameraChannelKey]
        let bookmarks: [RecordingItem]
        let saved: [RecordingBookmark]
        let rows: [ScopedRecording]
        let details: [CameraChannelKey: [SearchFile.ID: ClipDetails]]
        let shownDay: Date?
        let day: Date
        let filter: RecordingFilter
        /// Nil without a search.
        let hits: [RecordingIndex.IndexedRecording]?
    }

    private func sections(cameras: [CameraChannelKey], bookmarks: [RecordingItem]) -> [RecordingShelf.Section] {
        let input = ShelfInput(
            cameras: cameras, bookmarks: bookmarks, saved: actions.bookmarks, rows: model.rows, details: model.details,
            shownDay: model.shownDay, day: day, filter: filter, hits: isSearching ? search.hits : nil
        )
        return shelf.output(for: input) { makeSections(cameras: cameras, bookmarks: bookmarks) }
    }

    private func makeSections(cameras: [CameraChannelKey], bookmarks: [RecordingItem]) -> [RecordingShelf.Section] {
        if filter.bookmarksOnly, !isSearching { return RecordingShelf.byDay(bookmarks, filter: filter) }
        let clips = RecordingItem.clips(model.rows, details: model.details, bookmarks: actions.bookmarks)
        if isSearching {
            let found = search.items(loaded: clips, cameras: cameras, bookmarks: actions.bookmarks)
            return RecordingShelf.byDay(found, filter: filter)
        }
        // The clips can still be those of the day before.
        guard model.shownDay == Calendar.current.startOfDay(for: day) else { return [] }
        return RecordingShelf.day(clips, day: day, filter: filter)
    }

    // MARK: - One clip

    private var handlers: RecordingHandlers {
        RecordingHandlers(
            open: { actions.play($0, in: store.preferences.defaultRecordingQuality, camera: actionCamera(of: $0.camera)) },
            perform: { actions.perform($0, on: $1, camera: actionCamera(of: $1.camera)) },
            picture: { picture(of: $0) },
            hasLow: { RecordingActions.hasLow($0, camera: actionCamera(of: $1)) },
            share: { actions.shareable($0, in: files(of: $0.camera)) }
        )
    }

    private func files(of camera: CameraChannelKey) -> [SearchFile] {
        model.rows.lazy
            .filter { $0.cameraKey.isCamera(camera.deviceID, channel: camera.channel) }
            .map(\.file)
    }

    private func details(of camera: CameraChannelKey) -> [SearchFile.ID: ClipDetails] {
        model.details.first { $0.key.isCamera(camera.deviceID, channel: camera.channel) }?.value ?? [:]
    }

    private func actionCamera(of camera: CameraChannelKey) -> RecordingActions.Camera {
        let files = files(of: camera)
        return RecordingActions.Camera(
            session: session(of: camera), files: files,
            // Without a clip, the camera may not have been asked yet.
            loadedDay: files.isEmpty || model.isLoading || !model.hasAnswered(camera) ? nil : model.shownDay,
            details: details(of: camera), name: camera.label
        )
    }

    private func picture(of item: RecordingItem) -> ClipPictures.Source? {
        guard let session = session(of: item.camera) else { return nil }
        // Until then it isn't known whether the clip has a Low one. A clip of another
        // day, from a search, gets a picture only if this device has one.
        if case .clip(let file, _) = item.content, let start = item.start, let shownDay = model.shownDay,
           Calendar.current.isDate(start, inSameDayAs: shownDay), details(of: item.camera)[file.id] == nil { return nil }
        let source = RecordingPictureSource(session: session, channel: item.camera.channel, store: store)
        let bookmarks = actions.bookmarks(of: item, in: files(of: item.camera))
        return { await source.url(of: item, bookmarks: bookmarks) }
    }
}

extension CameraChannelKey {
    /// The cameras of one device. With several devices each says where it is, as in
    /// "Home Hub · Driveway", or has one name when both are the same.
    static func all(
        of channels: [ChannelStatus], on device: UUID, named deviceName: String, isOnlyDevice: Bool
    ) -> [CameraChannelKey] {
        channels.map { channel in
            let name = channel.title
            let label = isOnlyDevice || name == deviceName ? name : "\(deviceName) · \(name)"
            return CameraChannelKey(deviceID: device, channel: channel.channel, label: label)
        }
    }
}
