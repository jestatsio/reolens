import SwiftUI
import OSLog
import ReolinkAPI
import ReolinkStreaming

private let log = Logger(subsystem: "com.reolens.app", category: "all-recordings-view")

/// 0.5.1 — Hub-scoped All Recordings view. Fans out a `Search` across
/// every channel on the given session, merges into one chronological
/// feed, and shows a camera-name pill on each row alongside the
/// existing AI-event detection chips.
///
/// Why a separate view rather than a flag on the existing per-camera
/// `RecordingsView`? The per-camera view is dense (calendar density,
/// timeline strip, dual-stream pairing, Baichuan alarm-video matching).
/// Folding cross-camera scope into that mass would make the code worse
/// for both code paths. Instead, the new view focuses on the cross-
/// camera UX — pills + simple chronological list — and the per-camera
/// view stays the place for deep single-camera browsing.
public struct AllRecordingsView: View {
    /// 0.5.1 — Sessions to aggregate across. Single-element for the
    /// hub-scoped path; multiple elements for cross-hub. The two
    /// initializers below pick the right value for each call site.
    public let sessions: [CameraSession]
    /// Optional initial camera filter — set by the sidebar when a
    /// specific camera is selected, so the user lands on the filtered
    /// list rather than the full feed.
    public let initiallySelectedCameras: Set<CameraFilterBar.CameraChannelKey>

    @Environment(CameraStore.self) private var store
    @State private var selectedDate: Date = Date()
    @State private var rows: [ScopedRecording] = []
    @State private var bookmarks: [RecordingBookmark] = []
    @State private var isLoading = false
    @State private var isStreaming = false
    /// The day that `rows` belong to.
    @State private var shownDay: Date?
    @State private var errorMessage: String?
    @State private var aiFilter: Set<DetectionType> = []
    @State private var cameraFilter: Set<CameraFilterBar.CameraChannelKey> = []
    @State private var nowPlaying: PlayableRecording?
    @State private var bookmarkToast: String?
    /// 0.5.1 — `EventSummarizer`-produced digest of the day's events.
    /// Recomputed after every reload.
    @State private var digest: EventSummarizer.DailyDigest?
    /// 0.5.1 — Feed mode toggle. When `false` (the default), the
    /// list shows recordings for the selected day. When `true`, the
    /// list switches to "bookmarks only" — every saved bookmark
    /// across all days. Default flipped from `true` → `false` in a
    /// fix after the additive→mode-switch refactor: a fresh open
    /// was landing in bookmarks-only mode and hiding all recordings
    /// until the user tapped the toggle off.
    @State private var showBookmarks = false
    /// 0.5.1 — Bumped on every fresh reload so a slow in-flight
    /// stream from a previous date/filter selection doesn't write
    /// stale results into `rows` after the user moved on.
    @State private var loadGeneration = 0
    /// 0.5.1 — When non-nil, the view renders the cache hit
    /// immediately and runs a background refresh; the date label
    /// surfaces "Refreshing…" so the user knows fresh data is coming.
    @State private var cachedAt: Date?
    /// 0.6.0 Slice 11 — cross-day search. When `searchQuery` is non-
    /// empty, the feed switches from "this day's rows" to results
    /// queried out of `RecordingIndex`. The natural-language prompt is
    /// translated by `RecordingNLSearcher` into a structured query.
    @State private var searchQuery: String = ""
    @State private var indexedResults: [RecordingIndex.IndexedRecording] = []
    @State private var isSearching: Bool = false

    /// Convenience: shorthand to the first session (when present) so
    /// the bookmark/preview path can still reach a `CGIClient` for
    /// URL signing. Bookmark URLs are scoped to a single session, so
    /// callers pass the session via the `ScopedRecording.cameraKey`'s
    /// `deviceID` and we look up the matching session.
    private func session(for cameraKey: CameraFilterBar.CameraChannelKey) -> CameraSession? {
        sessions.first(where: { $0.entry.id == cameraKey.deviceID })
    }

    /// 0.5.1 — Unified row type so bookmarks and recordings share one
    /// chronological feed. Each variant carries enough info to render
    /// the row + execute the row's primary action without crossing a
    /// type boundary in the body.
    fileprivate enum FeedItem: Identifiable, Hashable {
        case recording(ScopedRecording)
        case bookmark(RecordingBookmark, cameraKey: CameraFilterBar.CameraChannelKey)

        var id: String {
            switch self {
            case .recording(let r): return "rec:\(r.id)"
            case .bookmark(let b, _): return "bm:\(b.id.uuidString)"
            }
        }

        var startEpoch: TimeInterval {
            switch self {
            case .recording(let r): return r.file.startDate?.timeIntervalSince1970 ?? 0
            case .bookmark(let b, _): return b.startEpoch
            }
        }

        var cameraKey: CameraFilterBar.CameraChannelKey {
            switch self {
            case .recording(let r): return r.cameraKey
            case .bookmark(_, let key): return key
            }
        }

        var triggers: [DetectionType] {
            switch self {
            case .recording(let r): return r.file.triggers
            case .bookmark(let b, _):
                return b.aiTagsAtMark.compactMap { DetectionType(rawValue: $0) }
            }
        }
    }

    /// Hub-scoped — convenience for single-session callers.
    public init(
        session: CameraSession,
        initiallySelectedCameras: Set<CameraFilterBar.CameraChannelKey> = []
    ) {
        self.sessions = [session]
        self.initiallySelectedCameras = initiallySelectedCameras
    }

    /// Cross-hub — fan out across every supplied session. Each
    /// session keeps its own client + credentials; the loader bounds
    /// concurrency globally so multi-hub setups don't stampede the
    /// network.
    public init(
        sessions: [CameraSession],
        initiallySelectedCameras: Set<CameraFilterBar.CameraChannelKey> = []
    ) {
        self.sessions = sessions
        self.initiallySelectedCameras = initiallySelectedCameras
    }

    public var body: some View {
        VStack(spacing: 0) {
            controls
                .reolensGlassToolbar()
            if Calendar.current.isDateInToday(selectedDate), let digest {
                TodayDigestRow(digest: digest)
                    .reolensGlassToolbar()
            }
            AIEventFilterBar(selected: $aiFilter)
                .reolensGlassToolbar()
            CameraFilterBar(selected: $cameraFilter, cameras: availableCameras)
                .reolensGlassToolbar()
            Divider()
            content
        }
        .overlay(alignment: .bottom) {
            if let bookmarkToast {
                Text(bookmarkToast)
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular.tint(.accentColor.opacity(0.55)), in: .capsule)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: bookmarkToast)
        .onAppear {
            if cameraFilter.isEmpty, !initiallySelectedCameras.isEmpty {
                cameraFilter = initiallySelectedCameras
            }
        }
        .task(id: reloadKey) {
            // The same day again: a camera has connected. More may follow at once.
            if shownDay == Calendar.current.startOfDay(for: selectedDate) {
                loadGeneration += 1
                let generation = loadGeneration
                isLoading = true
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled || generation != loadGeneration { return }
            }
            await reload()
        }
        .searchable(
            text: $searchQuery,
            placement: searchFieldPlacement,
            prompt: "Search recordings — e.g. \"packages this week\""
        )
        .task(id: searchQuery) {
            await runIndexSearch()
        }
        .sheet(item: $nowPlaying) { recording in
            RecordingPlayerSheet(recording: recording)
        }
    }

    // MARK: - Subviews

    private var controls: some View {
        HStack(spacing: 12) {
            DatePicker("Day", selection: $selectedDate, in: ...Date(), displayedComponents: .date)
                .labelsHidden()
            if isBusy {
                ProgressView().controlSize(.small)
                if cachedAt != nil {
                    Text("Refreshing…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle(isOn: $showBookmarks) {
                HStack(spacing: 4) {
                    Image(systemName: "bookmark.fill")
                    Text("\(bookmarks.count)")
                        .font(.caption.monospacedDigit())
                }
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .disabled(bookmarks.isEmpty)
            .help(bookmarksToggleHelp)
            .accessibilityLabel(showBookmarks ? "Hide bookmarks" : "Show bookmarks")
            Button {
                Task { await reload(force: true) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .controlSize(.small)
            .keyboardShortcut("r", modifiers: .command)
            .disabled(isStreaming)
            .help("Refresh — drops the cache and refetches from every hub.")
            Text("\(filteredItems.count) item\(filteredItems.count == 1 ? "" : "s")")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        if !searchQuery.isEmpty {
            indexedSearchContent
        } else if let errorMessage {
            ContentUnavailableView {
                Label("Couldn't load recordings", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage).font(.caption).textSelection(.enabled)
            } actions: {
                Button("Retry") { Task { await reload(force: true) } }
            }
        } else if showBookmarks, bookmarks.isEmpty, !isBusy {
            ContentUnavailableView(
                "No bookmarks",
                systemImage: "bookmark.slash",
                description: Text("\(Pointer.openMenu) a recording and choose Bookmark this clip to save it for later. Toggle Bookmarks off to see recordings instead.")
            )
        } else if !showBookmarks, rows.isEmpty, !isBusy {
            ContentUnavailableView(
                "No recordings",
                systemImage: "tray",
                description: Text("No recordings on this hub for \(selectedDate, format: .dateTime.day().month().year()).")
            )
        } else if filteredItems.isEmpty, !isBusy {
            ContentUnavailableView(
                "No matching items",
                systemImage: "line.3.horizontal.decrease.circle",
                description: Text("Nothing matches the selected filters. Turn off a filter to see more.")
            )
        } else {
            List(filteredItems) { item in
                feedRow(item)
                    .contentShape(.rect)
                    .onTapGesture { activate(item) }
                    .contextMenu { contextMenu(for: item) }
                #if !os(macOS)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        switch item {
                        case .recording(let row):
                            Button {
                                bookmark(row)
                            } label: {
                                Label("Bookmark", systemImage: "bookmark.fill")
                            }
                            .tint(.accentColor)
                        case .bookmark(let bm, _):
                            Button(role: .destructive) {
                                removeBookmark(bm)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                #endif
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private func feedRow(_ item: FeedItem) -> some View {
        switch item {
        case .recording(let row):
            recordingRow(row)
        case .bookmark(let bm, let key):
            bookmarkRow(bm, cameraKey: key)
        }
    }

    @ViewBuilder
    private func contextMenu(for item: FeedItem) -> some View {
        switch item {
        case .recording(let row):
            Button {
                preview(row)
            } label: {
                Label("Preview", systemImage: "play.circle")
            }
            Divider()
            Button {
                bookmark(row)
            } label: {
                Label("Bookmark this clip", systemImage: "bookmark")
            }
        case .bookmark(let bm, let key):
            Button {
                playBookmark(bm, cameraKey: key)
            } label: {
                Label("Play bookmarked clip", systemImage: "play.circle")
            }
            Divider()
            Button(role: .destructive) {
                removeBookmark(bm)
            } label: {
                Label("Delete bookmark", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func recordingRow(_ row: ScopedRecording) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "play.rectangle.fill")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(timeLabel(epoch: row.file.startDate?.timeIntervalSince1970)).font(.body.monospacedDigit())
                HStack(spacing: 6) {
                    Label(row.cameraKey.label, systemImage: "video.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .reolensGlassChip(selected: false)
                    if let dur = row.file.durationSeconds {
                        Text(durationLabel(seconds: dur))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            detectionTags(row.file.triggers)
            if let mb = row.file.sizeMB {
                Text(String(format: "%.1f MB", mb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var bookmarksToggleHelp: String {
        switch (bookmarks.isEmpty, showBookmarks) {
        case (true, _): return "No bookmarks yet — \(Pointer.openMenu.lowercased()) a recording to bookmark it."
        case (false, true): return "Showing bookmarks only (\(bookmarks.count)). Toggle off to see recordings."
        case (false, false): return "Show bookmarks only (\(bookmarks.count) saved). Toggle to switch the feed from recordings to bookmarks."
        }
    }

    @ViewBuilder
    private func bookmarkRow(_ bm: RecordingBookmark, cameraKey: CameraFilterBar.CameraChannelKey) -> some View {
        let onSelectedDay = Calendar.current.isDate(bm.startDate, inSameDayAs: selectedDate)
        HStack(spacing: 12) {
            Image(systemName: "bookmark.fill")
                .font(.title2)
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if !onSelectedDay {
                        // 0.5.1 — cross-day bookmarks include the date
                        // so the merged feed stays readable when the
                        // user is browsing today's recordings but
                        // showing all-time bookmarks.
                        Text(bm.startDate, format: .dateTime.month(.abbreviated).day())
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(timeLabel(epoch: bm.startEpoch)).font(.body.monospacedDigit())
                }
                HStack(spacing: 6) {
                    Label(cameraKey.label, systemImage: "video.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .reolensGlassChip(selected: false)
                    Label("Bookmarked", systemImage: "bookmark.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .reolensGlassChip(selected: true, tint: .yellow)
                    Text(durationLabel(seconds: bm.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let note = bm.note, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            detectionTags(triggers(for: bm))
            // Local-file presence indicator — bookmarked clips
            // background-download via BookmarkAutoDownloader; the
            // checkmark tells the user the file is offline-ready.
            if BookmarkAutoDownloader.hasLocalClip(for: bm) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help("Downloaded — available offline.")
                    .accessibilityLabel("Downloaded")
            }
        }
        .padding(.vertical, 4)
    }

    private func triggers(for bm: RecordingBookmark) -> [DetectionType] {
        bm.aiTagsAtMark.compactMap { DetectionType(rawValue: $0) }
    }

    @ViewBuilder
    private func detectionTags(_ triggers: [DetectionType]) -> some View {
        if !triggers.isEmpty {
            HStack(spacing: 4) {
                ForEach(triggers, id: \.self) { t in
                    Image(systemName: t.systemImage)
                        .font(.caption)
                        .foregroundStyle(.tint)
                        .help(t.label)
                }
            }
        }
    }

    // MARK: - Derived state

    private var isBusy: Bool {
        isLoading || isStreaming || sessions.contains { if case .connecting = $0.status { true } else { false } }
    }

    /// 0.5.1 — Build the camera filter bar's chip list across every
    /// session. Multi-hub setups still get a flat list, which keeps
    /// the UI consistent with the single-hub case. Labels prefix the
    /// hub name when there are multiple hubs so users can tell apart
    /// e.g. "Front Door · Driveway" vs. "Back Yard · Driveway".
    private var availableCameras: [CameraFilterBar.CameraChannelKey] {
        let needsHubPrefix = sessions.count > 1
        return sessions.flatMap { session in
            session.liveChannels.map { ch in
                let raw = ch.name ?? "Channel \(ch.channel + 1)"
                let label = needsHubPrefix ? "\(session.entry.displayName) · \(raw)" : raw
                return CameraFilterBar.CameraChannelKey(
                    deviceID: session.entry.id,
                    channel: ch.channel,
                    label: label
                )
            }
        }
    }

    /// 0.5.1 — The feed is a *mode*: either recordings-only (default)
    /// or bookmarks-only (when the Bookmarks toggle is on). The
    /// previous additive behavior (recordings + bookmarks
    /// intermixed) was confusing — selecting bookmarks just added
    /// rows rather than letting the user actually focus on saved
    /// clips. AI + camera filter pills still apply in both modes.
    fileprivate var filteredItems: [FeedItem] {
        var items: [FeedItem]
        if showBookmarks {
            // Bookmark camera keys must match the filter pill's keys
            // exactly (including the hub prefix on multi-hub setups)
            // so a camera filter narrows bookmarks correctly.
            let cameraByID = Dictionary(uniqueKeysWithValues:
                availableCameras.map { (Self.cameraIdentity($0), $0) }
            )
            items = bookmarks.compactMap { bm in
                let identity = Self.cameraIdentity(deviceID: bm.cameraID, channel: bm.channel)
                guard let key = cameraByID[identity] else { return nil }
                return .bookmark(bm, cameraKey: key)
            }
        } else {
            items = rows.map { .recording($0) }
        }
        items.sort { $0.startEpoch > $1.startEpoch }
        return items.filter { item in
            if !cameraFilter.isEmpty, !cameraFilter.contains(item.cameraKey) {
                return false
            }
            if !aiFilter.isEmpty {
                let triggers = item.triggers
                let matches = !triggers.isEmpty && triggers.contains(where: { aiFilter.contains($0) })
                if !matches { return false }
            }
            return true
        }
    }

    /// Stable identity tuple for matching bookmarks to camera filter
    /// keys without depending on the display label (which can vary
    /// across single-hub vs multi-hub mode).
    private static func cameraIdentity(_ key: CameraFilterBar.CameraChannelKey) -> String {
        cameraIdentity(deviceID: key.deviceID, channel: key.channel)
    }

    private static func cameraIdentity(deviceID: UUID, channel: Int) -> String {
        "\(deviceID.uuidString)|\(channel)"
    }

    private var sessionIDSet: Set<UUID> {
        Set(sessions.map(\.entry.id))
    }

    private var cameraIdentities: Set<String> {
        Set(availableCameras.map(Self.cameraIdentity))
    }

    private var reloadKey: String {
        let day = ISO8601DateFormatter.string(
            from: Calendar.current.startOfDay(for: selectedDate),
            timeZone: .current,
            formatOptions: [.withFullDate]
        )
        let sessionIDs = sessionIDSet.map { $0.uuidString }.sorted().joined(separator: ",")
        // A camera that connects later brings its recordings.
        let cameras = cameraIdentities.sorted().joined(separator: ",")
        return "\(sessionIDs)|\(cameras)|\(day)"
    }

    // MARK: - Actions

    /// 0.5.1 — Two-phase reload. Cache hit paints the previous result
    /// instantly so the list never starts at blank; the loader then
    /// streams fresh per-channel batches in. `force` skips the cache
    /// path entirely (Refresh button + Retry on error).
    private func reload(force: Bool = false) async {
        loadGeneration += 1
        let generation = loadGeneration
        errorMessage = nil
        isLoading = true
        isStreaming = false
        // Not from an older reload, whose place a newer one has taken.
        defer { if generation == loadGeneration { isLoading = false } }
        let day = selectedDate
        let dayStart = Calendar.current.startOfDay(for: day)
        let sessionIDs = sessionIDSet
        let cameras = availableCameras
        let identities = cameraIdentities
        // Bookmarks load synchronously off-disk (small JSON files).
        // No day filter — the Bookmarks toggle is the "show All
        // Bookmarks" gate; day filtering would defeat the feature.
        let loaded = await loadAllBookmarks()
        guard !Task.isCancelled, generation == loadGeneration else { return }
        bookmarks = loaded

        // Cache phase — paint immediately when available, otherwise
        // clear the previous day's rows so the list doesn't show
        // stale content while the fresh stream is in flight.
        let cached = force ? nil : await RecordingsCache.shared.get(sessionIDs: sessionIDs, cameras: identities, day: day)
        guard !Task.isCancelled, generation == loadGeneration else { return }
        if let cached {
            rows = cached.rows
            shownDay = dayStart
            cachedAt = cached.cachedAt
            // Stale cache still gets refreshed in the background;
            // fresh cache short-circuits the network entirely so the
            // refresh button (which sets `force: true`) is still
            // useful for explicit refetch.
            if !cached.isStale {
                refreshDigest(for: rows)
                return
            }
        } else if force || shownDay != dayStart {
            rows = []
            shownDay = dayStart
            cachedAt = nil
        }

        let sessionByID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.entry.id, $0) })
        let tasks: [AllRecordingsLoader.ChannelTask] = cameras.compactMap { cam in
            guard let session = sessionByID[cam.deviceID] else { return nil }
            return AllRecordingsLoader.ChannelTask(session: session, camera: cam)
        }

        isStreaming = true
        defer { if generation == loadGeneration { isStreaming = false } }
        var freshRows: [ScopedRecording] = []
        for await batch in AllRecordingsLoader.loadStreaming(tasks: tasks, day: day) {
            // Bail out if a newer reload has started while we were
            // streaming so we don't write stale results.
            guard !Task.isCancelled, generation == loadGeneration else { return }
            freshRows.append(contentsOf: batch)
            freshRows.sort { lhs, rhs in
                (lhs.file.startDate ?? .distantPast) > (rhs.file.startDate ?? .distantPast)
            }
            rows = freshRows
        }
        // A cancelled load ends the loop, too, with only a part of the rows.
        guard !Task.isCancelled, generation == loadGeneration else { return }
        rows = freshRows
        cachedAt = Date()
        refreshDigest(for: freshRows)
        // Nothing was asked yet, so "no recordings" isn't an answer.
        guard !tasks.isEmpty else { return }
        await RecordingsCache.shared.set(sessionIDs: sessionIDs, cameras: identities, day: day, rows: freshRows)
        // 0.6.0 Slice 11 — feed the cross-day index. Group rows by
        // (camera, channel) so each `ingest` call is camera-scoped
        // and idempotent. Side-effect only; never blocks the UI.
        ingestStreamingResults(freshRows, day: day)
    }

    private func ingestStreamingResults(_ rows: [ScopedRecording], day: Date) {
        let cameraNameByKey = Dictionary(
            uniqueKeysWithValues: availableCameras.map { ($0, $0.label) }
        )
        let grouped = Dictionary(grouping: rows, by: \.cameraKey)
        for (cameraKey, scoped) in grouped {
            let files = scoped.map(\.file)
            let cameraID = cameraKey.deviceID
            let name = cameraNameByKey[cameraKey] ?? cameraKey.label
            let channel = cameraKey.channel
            Task {
                await RecordingIndex.shared.ingest(
                    files,
                    cameraID: cameraID,
                    cameraName: name,
                    channel: channel,
                    day: day
                )
            }
        }
    }

    // MARK: - 0.6.0 Cross-day index search

    /// Available cameras as `RecordingNLSearcher.CameraHint`s so the
    /// parser can resolve camera-name tokens in prompts.
    private var cameraHintsForSearch: [RecordingNLSearcher.CameraHint] {
        sessions.map { session in
            RecordingNLSearcher.CameraHint(
                cameraID: session.entry.id,
                name: session.entry.displayName
            )
        }
    }

    /// Search-field placement adapts to platform: a toolbar field on
    /// macOS, the system navigation-bar search affordance on iOS.
    private var searchFieldPlacement: SearchFieldPlacement {
        #if os(iOS)
        return .navigationBarDrawer(displayMode: .always)
        #else
        return .toolbar
        #endif
    }

    /// Translate the prompt to a structured query and run it against
    /// `RecordingIndex`. No-op when the search field is empty.
    private func runIndexSearch() async {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            indexedResults = []
            isSearching = false
            return
        }
        let searcher = RecordingNLSearcher()
        var query = searcher.plan(
            prompt: trimmed,
            availableCameras: cameraHintsForSearch
        )
        // Merge the UI filter pills onto the parser's output so a
        // user's existing AI/camera selections compose with the NL
        // prompt rather than getting silently dropped.
        if !aiFilter.isEmpty {
            query.tagFilter = query.tagFilter.isEmpty
                ? aiFilter
                : query.tagFilter.intersection(aiFilter)
        }
        if !cameraFilter.isEmpty {
            let pillCameraIDs = Set(cameraFilter.map(\.deviceID))
            query.cameraIDs = query.cameraIDs.isEmpty
                ? pillCameraIDs
                : query.cameraIDs.intersection(pillCameraIDs)
        }
        isSearching = true
        defer { isSearching = false }
        let hits = await RecordingIndex.shared.query(query)
        indexedResults = hits
        // 0.6.1 — Record the query in local history if it produced
        // at least one result. Misses don't get recorded so the
        // suggestions list stays signal, not noise.
        if !hits.isEmpty {
            NLSearchHistory.shared.record(trimmed)
        }
    }

    @ViewBuilder
    private var indexedSearchContent: some View {
        if isSearching, indexedResults.isEmpty {
            ContentUnavailableView {
                Label("Searching", systemImage: "magnifyingglass")
            } description: {
                Text("Looking across the last 30 days…").font(.caption)
            }
        } else if indexedResults.isEmpty {
            searchEmptyState
        } else {
            List(indexedResults) { hit in
                Button {
                    playIndexedHit(hit)
                } label: {
                    indexedRow(hit)
                }
                .buttonStyle(.plain)
                .contentShape(.rect)
                .accessibilityHint("Plays this recording.")
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .top, spacing: 0) {
                searchPrivacyFooter
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.thinMaterial)
            }
        }
    }

    /// 0.6.1 — Empty / no-match state for NL search. Surfaces three
    /// concrete example prompts so the user discovers what the search
    /// understands without having to read the changelog. Mirrors the
    /// Spotlight pattern: when the search input is the focus, suggest
    /// shapes rather than leaving the screen blank.
    ///
    /// Now also surfaces personal search history (last 10 successful
    /// queries) above the static suggestions so users don't have to
    /// retype common searches.
    @ViewBuilder
    private var searchEmptyState: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "No matches",
                systemImage: "magnifyingglass",
                description: Text(
                    "Nothing in the indexed window matches \"\(searchQuery)\". Try one of these:"
                )
            )
            VStack(alignment: .leading, spacing: 12) {
                if !NLSearchHistory.shared.entries.isEmpty {
                    HStack {
                        Text("Recent")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Clear") {
                            NLSearchHistory.shared.clear()
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHint("Clears your recent search history on this device.")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(NLSearchHistory.shared.entries, id: \.self) { recent in
                            suggestionRow(prompt: recent, systemImage: "clock.arrow.circlepath")
                        }
                    }
                    Divider()
                        .padding(.vertical, 4)
                }
                Text("Try")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Self.searchSuggestions, id: \.self) { suggestion in
                        suggestionRow(prompt: suggestion, systemImage: "sparkle")
                    }
                }
            }
            .padding(.horizontal, 24)
            searchPrivacyFooter
                .padding(.horizontal, 24)
        }
    }

    @ViewBuilder
    private func suggestionRow(prompt: String, systemImage: String) -> some View {
        Button {
            searchQuery = prompt
        } label: {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
                Text(prompt)
                    .font(.body)
                Spacer()
                Image(systemName: "arrow.up.left.circle")
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Replaces your search with this suggestion.")
    }

    /// 0.6.1 — Static suggestions surfaced when search returns nothing.
    /// Keep these aligned with what `RecordingNLSearcher` actually
    /// understands: tag, date, and a camera-ish hint.
    private static let searchSuggestions: [String] = [
        "packages this week",
        "vehicles yesterday",
        "people today"
    ]

    /// 0.6.1 — One-line footer explaining where the search runs.
    /// Reinforces AGENTS.md §5 — search stays on this device.
    @ViewBuilder
    private var searchPrivacyFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "shield.lefthalf.filled")
                .foregroundStyle(.secondary)
            Text("Matches keywords, dates and camera or hub names on this device. Recordings never leave the device.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func indexedRow(_ hit: RecordingIndex.IndexedRecording) -> some View {
        HStack(spacing: 12) {
            Image(systemName: hit.hasBookmark ? "bookmark.fill" : "play.rectangle.fill")
                .font(.title2)
                .foregroundStyle(hit.hasBookmark ? Color.yellow : Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(timeLabel(epoch: hit.start.timeIntervalSince1970))
                    .font(.body.monospacedDigit())
                HStack(spacing: 6) {
                    Text(hit.start, format: .dateTime.month(.abbreviated).day())
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Label(hit.cameraName, systemImage: "video.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .reolensGlassChip(selected: false)
                }
            }
            Spacer()
            detectionTags(Array(hit.detectionTags))
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(for: hit))
    }

    /// 0.6.1 — Tapping a search hit jumps the user to the indexed
    /// recording's day in the existing per-day flow: switches
    /// `selectedDate` to the hit's day and clears the search field, so
    /// the standard list renders with the row visible. If the hit
    /// already has a bookmark (i.e. the clip is local) it could open
    /// the bookmark sheet — for 0.6.1 we keep the gesture simple and
    /// rely on the per-day list's tap-to-play to do the rest.
    private func playIndexedHit(_ hit: RecordingIndex.IndexedRecording) {
        selectedDate = Calendar.current.startOfDay(for: hit.start)
        searchQuery = ""
        indexedResults = []
    }

    private func accessibilityLabel(for hit: RecordingIndex.IndexedRecording) -> String {
        let dateFmt = DateFormatter()
        dateFmt.dateStyle = .medium
        dateFmt.timeStyle = .short
        let when = dateFmt.string(from: hit.start)
        let tags = hit.detectionTags.isEmpty
            ? ""
            : ", tags: \(hit.detectionTags.map(\.rawValue).joined(separator: ", "))"
        let bookmarkSuffix = hit.hasBookmark ? ", bookmarked" : ""
        return "\(hit.cameraName) recording at \(when)\(tags)\(bookmarkSuffix)"
    }

    private func refreshDigest(for rows: [ScopedRecording]) {
        if Calendar.current.isDateInToday(selectedDate) {
            let perCamera = perCameraSummaries(for: rows)
            Task {
                let new = await EventSummarizer.shared.summarize(
                    day: selectedDate,
                    perCamera: perCamera
                )
                await MainActor.run { digest = new }
            }
        } else {
            digest = nil
        }
    }

    /// 0.5.1 — Read every bookmark across every camera in scope, no
    /// day filter. The user's ask was an "All Bookmarks" view; a
    /// per-day filter made the Bookmarks toggle look broken because
    /// most users don't have bookmarks specifically on today's date.
    /// Day-mismatched bookmarks render with a date prefix on the row
    /// so the cross-day mix stays readable.
    private func loadAllBookmarks() async -> [RecordingBookmark] {
        let cameraIDs = sessions.map { $0.entry.id }
        return await Task.detached(priority: .userInitiated) {
            cameraIDs.flatMap { id in
                RecordingBookmarkStore.read(cameraID: id)
            }
        }.value
    }

    private func perCameraSummaries(for rows: [ScopedRecording]) -> [EventSummarizer.CameraSummary] {
        let grouped = Dictionary(grouping: rows, by: \.cameraKey)
        return availableCameras.map { cam in
            let cameraRows = grouped[cam] ?? []
            var triggers: [DetectionType: Int] = [:]
            for r in cameraRows {
                for t in r.file.triggers {
                    triggers[t, default: 0] += 1
                }
            }
            return EventSummarizer.CameraSummary(
                cameraID: cam.deviceID,
                cameraName: cam.label,
                totalClips: cameraRows.count,
                triggers: triggers
            )
        }
    }

    /// 0.5.1 — Row-tap dispatch: recordings preview live; bookmarks
    /// play their local clip when present, otherwise hit the network
    /// like a fresh preview.
    private func activate(_ item: FeedItem) {
        switch item {
        case .recording(let row): preview(row)
        case .bookmark(let bm, let key): playBookmark(bm, cameraKey: key)
        }
    }

    private func playBookmark(_ bm: RecordingBookmark, cameraKey: CameraFilterBar.CameraChannelKey) {
        // 1. Local copy wins — offline, no network, fastest start.
        if BookmarkAutoDownloader.hasLocalClip(for: bm) {
            nowPlaying = PlayableRecording(bookmark: bm, cameraName: cameraKey.label, url: BookmarkAutoDownloader.localFileURL(for: bm))
            return
        }
        // 2. No local file. Stream from the camera right away (same
        //    HTTP-progressive-download path the normal `preview()`
        //    flow uses) and kick the background download in parallel
        //    so the next play is offline. The previous behaviour
        //    just toasted "download in progress" with no video and
        //    no progress indication, which left users staring at
        //    nothing.
        guard let session = session(for: cameraKey) else {
            bookmarkToast = "Camera not connected — open it once, then try again."
            scheduleBookmarkToastDismiss()
            return
        }
        // Resolve the source filename. Newly-created bookmarks
        // persist it on the schema; legacy bookmarks may not, in
        // which case we look for a row in the currently-loaded feed
        // whose time range contains the bookmark's start.
        let resolvedFileName: String? = bm.sourceFileName
            ?? rows.first(where: { row in
                guard row.cameraKey == cameraKey,
                      let start = row.file.startDate,
                      let end = row.file.endDate else { return false }
                return start <= bm.startDate && bm.startDate <= end
            })?.file.name
        guard let fileName = resolvedFileName else {
            bookmarkToast = "Open this camera at \(bm.startDate.formatted(date: .abbreviated, time: .omitted)) to play this bookmark."
            scheduleBookmarkToastDismiss()
            return
        }
        Task { @MainActor in
            let streamURL: URL
            do {
                streamURL = try await session.recordingURL(source: fileName, length: bm.endDate.timeIntervalSince(bm.startDate))
            } catch {
                showLoginProblem(error)
                return
            }
            // Open the player immediately on the streaming URL —
            // user sees video right away.
            nowPlaying = PlayableRecording(bookmark: bm, cameraName: cameraKey.label, url: streamURL, fileName: fileName)
            // Fire-and-forget the background download for offline-
            // next-time. Idempotent via `tasksInFlight` so it's safe
            // to call on every tap.
            Task {
                _ = await BookmarkAutoDownloader.shared.enqueueIfMissing(
                    bookmark: bm,
                    session: session,
                    fallbackFileName: fileName
                )
            }
        }
    }

    private func showLoginProblem(_ error: any Error) {
        bookmarkToast = ConnectFailureMessage.text(for: error)
        scheduleBookmarkToastDismiss()
    }

    /// Also reads the toast to VoiceOver, which doesn't notice it by itself.
    private func scheduleBookmarkToastDismiss() {
        if let bookmarkToast { AccessibilityNotification.Announcement(bookmarkToast).post() }
        Task {
            try? await Task.sleep(for: .seconds(3))
            await MainActor.run { bookmarkToast = nil }
        }
    }

    private func removeBookmark(_ bm: RecordingBookmark) {
        // Optimistic UI: drop from the in-memory list immediately
        // so the row disappears without waiting on disk IO. The
        // full-cleanup helper handles the persistent side
        // (cancelling any in-flight download, deleting the local
        // clip file, removing the JSON entry).
        bookmarks.removeAll { $0.id == bm.id }
        Task {
            if await BookmarkAutoDownloader.shared.removeBookmark(bm) {
                if bookmarkToast == BookmarksSheet.removeFailed { bookmarkToast = nil }
                return
            }
            bookmarks.append(bm)
            bookmarkToast = BookmarksSheet.removeFailed
            scheduleBookmarkToastDismiss()
        }
    }

    private func preview(_ row: ScopedRecording) {
        // 0.5.1 — multi-hub: resolve the originating session by the
        // row's `deviceID` so we sign the URL with the right hub's
        // credentials. Falls through silently if the session has
        // gone away (e.g. user removed the camera mid-browse).
        guard let session = session(for: row.cameraKey) else { return }
        let file = row.file
        Task {
            let url: URL
            do {
                url = try await session.recordingURL(of: file)
            } catch {
                showLoginProblem(error)
                return
            }
            // AllRecordingsLoader fetches the main stream only, so
            // the All Recordings rows expose just `highQuality`. The
            // per-camera Recordings tab — which loads both streams —
            // is where the user gets the in-player Low/High toggle.
            // Future enhancement: have the loader fan out across
            // sub-streams too so this view has parity.
            let recording = PlayableRecording(
                id: row.id,
                displayName: file.name,
                cameraID: row.cameraKey.deviceID,
                cameraName: row.cameraKey.label,
                channel: row.cameraKey.channel,
                startDate: file.startDate,
                endDate: file.endDate,
                detections: file.triggers,
                highQuality: .init(url: url, file: file),
                lowQuality: nil,
                initialQuality: .high
            )
            nowPlaying = recording
        }
    }

    private func bookmark(_ row: ScopedRecording) {
        guard let session = session(for: row.cameraKey),
              let bookmark = RecordingBookmark(
                file: row.file,
                cameraID: session.entry.id,
                channel: row.cameraKey.channel,
                detections: row.file.triggers
              )
        else {
            bookmarkToast = "Couldn't save the bookmark."
            scheduleBookmarkToastDismiss()
            return
        }
        Task {
            do {
                try RecordingBookmarkStore.add(bookmark)
            } catch {
                log.warning("Bookmark save failed: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                bookmarkToast = "Couldn't save the bookmark."
                scheduleBookmarkToastDismiss()
                return
            }
            // 0.5.1 — auto-download so the clip is available offline.
            // BookmarkAutoDownloader gates the actual URLSession on
            // Wi-Fi reachability.
            let outcome = await BookmarkAutoDownloader.shared.enqueueIfMissing(bookmark: bookmark, session: session)
            bookmarks.append(bookmark)
            bookmarkToast = outcome == .notLoggedIn ? "Bookmarked." : "Bookmarked — downloading…"
            try? await Task.sleep(for: .seconds(2))
            bookmarkToast = nil
        }
    }

    // MARK: - Helpers

    private func timeLabel(epoch: TimeInterval?) -> String {
        guard let epoch, epoch > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: epoch)
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm:ss a"
        return formatter.string(from: date)
    }

    private func durationLabel(seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let minutes = total / 60
        let secs = total % 60
        if minutes > 0 {
            return "\(minutes)m \(secs)s"
        }
        return "\(secs)s"
    }
}

