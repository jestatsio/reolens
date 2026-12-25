import SwiftUI
import OSLog
import ReolinkAPI
import ReolinkStreaming

private let log = Logger(subsystem: "com.reolens.app", category: "recordings")

/// One camera's recordings for one day, on Mac, iPhone and iPad. Pick the
/// day, then play, filter or bookmark its clips.
///
/// Network state lives in `RecordingsLoader`. This view holds what is on
/// screen: the filter, the sheets, and the alert that opened it.
///
/// Mac and iPhone differ on purpose in one place here: only the Mac gives the
/// raw reply's sheet a minimum size, which would not fit an iPhone. Saving a
/// bookmark differs too, and `BookmarksSheet` says how.
public struct RecordingsView: View {
    private let session: CameraSession
    private let channel: ChannelStatus
    /// The time of the alert that opened this screen, if one did.
    private let scrollTarget: Date?

    @Environment(CameraStore.self) private var store
    @State private var loader: RecordingsLoader
    /// The alert whose clip still has to be opened.
    @State private var pendingTarget: Date?
    /// The alert that had no clip.
    @State private var missedTarget: Date?
    @State private var nowPlaying: PlayableRecording?
    @State private var aiFilter: Set<DetectionType> = []
    @State private var showingRawResponse = false
    @State private var measuringPictures = false
    @State private var bookmarkFailed = false

    @State private var bookmarks: [RecordingBookmark] = []
    @State private var showingBookmarks = false
    /// Shown at the bottom of the bookmarks sheet.
    @State private var bookmarksStatus: String?
    /// The bookmark save that is running. Closing the sheet cancels it.
    @State private var saveTask: Task<Void, Never>?
    @State private var savePanelClip: ExportedClipDocument?
    @State private var showingSavePanel = false

    public init(session: CameraSession, channel: ChannelStatus, scrollTarget: Date? = nil) {
        self.session = session
        self.channel = channel
        self.scrollTarget = scrollTarget
        self._pendingTarget = State(wrappedValue: RecordingsAutoPlay.alert(at: scrollTarget))
        self._loader = State(wrappedValue: RecordingsLoader(
            source: session,
            channel: channel.channel,
            channelUID: channel.uid,
            initialDate: scrollTarget ?? Date(),
            cameraID: session.entry.id,
            cameraName: session.entry.displayName,
            index: RecordingIndex.shared
        ))
    }

    public var body: some View {
        VStack(spacing: 0) {
            dayPicker
            RecordingsScreenHeader(
                loader: loader,
                aiFilter: $aiFilter,
                filteredFiles: filteredFiles,
                onTapTimelineSegment: { play($0) }
            )
            Divider()
            content
            footer
        }
        .toolbar {
            // Default placement on purpose. A Mac sheet, which is how the grid
            // opens a camera, hides `.primaryAction` and `.secondaryAction`.
            ToolbarItem {
                Button {
                    bookmarksStatus = nil
                    showingBookmarks = true
                } label: {
                    // The badge shows in a window's toolbar, the text in a sheet.
                    Label("Bookmarks (\(bookmarkCount))", systemImage: "bookmark")
                }
                .badge(bookmarkCount)
                .help("Show this camera's saved clip bookmarks.")
            }
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await reload() }
                }
                .help("Load this day's recordings again.")
            }
            if store.developerMode, loader.lastRawResponse?.isEmpty == false {
                ToolbarItem {
                    Button("Raw JSON", systemImage: "curlybraces") { showingRawResponse = true }
                        .help("Show the raw JSON response from the camera. Useful for diagnosing why detection icons don't match.")
                }
            }
            if store.developerMode, !loader.files.isEmpty {
                ToolbarItem {
                    let whyOff = ClipPictureCheck.whyOff(on: session, channel: channel.channel, isLoading: loader.isLoading || loader.subFilesLoading)
                    Button("Measure Clip Pictures", systemImage: "gauge.with.needle") { measuringPictures = true }
                        .disabled(whyOff != nil)
                        .help(whyOff ?? "Take a picture from the newest clips of this day, and show how long it took and how much was loaded.")
                }
            }
        }
        .task(id: loader.selectedDate) { await reload() }
        .task { await loadBookmarks() }
        // SwiftUI cancels only the load in `task`, not one from a button.
        .onDisappear { loader.cancel() }
        // An alert about the camera whose recordings are on screen already.
        .onChange(of: scrollTarget) { _, target in
            guard let target else { return }
            pendingTarget = RecordingsAutoPlay.alert(at: target)
            missedTarget = nil
            // The same alert again: with the same day, nothing would load, and
            // the clip would not play. It may also have been saved only now.
            if loader.selectedDate == target, !loader.isLoading { Task { await reload() } }
            loader.selectedDate = target
        }
        .onChange(of: loader.selectedDate) { _, day in
            // Another day was picked, so the alert no longer applies.
            if let target = pendingTarget ?? missedTarget, !Calendar.current.isDate(target, inSameDayAs: day) {
                pendingTarget = nil
                missedTarget = nil
            }
        }
        .sheet(item: $nowPlaying) { RecordingPlayerSheet(recording: $0) }
        .sheet(isPresented: $showingRawResponse) {
            RawResponseView(text: loader.lastRawResponse ?? "")
        }
        .sheet(isPresented: $measuringPictures) { ClipPictureCheckSheet(session: session, loader: loader) }
        .sheet(isPresented: $showingBookmarks) {
            bookmarksSheet
                .onDisappear { saveTask?.cancel() }
        }
    }

    // MARK: - Loading

    private func reload() async {
        bookmarkFailed = false
        loader.captureRawResponses = store.developerMode
        await loader.reload()
        playPendingTarget()
    }

    /// Keeps the target until a load succeeds, so Try Again still opens the clip.
    private func playPendingTarget() {
        guard loader.phase == .ready, let target = pendingTarget else { return }
        pendingTarget = nil
        if let clip = RecordingsAutoPlay.bestMatch(for: target, in: loader.files) { play(clip) } else { missedTarget = target }
    }

    // MARK: - Day picker and list

    private var dayPicker: some View {
        HStack(spacing: 12) {
            DatePicker("Day", selection: $loader.selectedDate, in: ...Date(), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
                .fixedSize()
                .accessibilityLabel("Day picker")
                .accessibilityHint("Selects which day's recordings to show.")
            Spacer()
            // With no list to keep on screen, `content` shows the progress.
            if loader.isLoading, !loader.files.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading recordings")
            }
        }
        .padding(12)
        .reolensGlassToolbar()
    }

    private var filteredFiles: [SearchFile] { loader.filtered(by: aiFilter) }

    @ViewBuilder
    private var content: some View {
        if let errorMessage = loader.errorMessage {
            topPinned {
                ContentUnavailableView {
                    Label("Couldn't load recordings", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage).textSelection(.enabled)
                } actions: {
                    Button("Try Again") { Task { await reload() } }
                }
            }
        } else if loader.files.isEmpty, loader.phase != .ready {
            ProgressView("Loading recordings…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if loader.files.isEmpty {
            topPinned {
                ContentUnavailableView(
                    "No recordings",
                    systemImage: "moon.zzz",
                    description: Text("Nothing recorded on \(loader.selectedDate.formatted(date: .abbreviated, time: .omitted)).")
                )
            }
        } else if filteredFiles.isEmpty {
            topPinned {
                ContentUnavailableView(
                    "No matching recordings",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("No recordings match the selected AI filter. Turn off a filter above to see more.")
                )
            }
        } else {
            List {
                // A refresh can bring in a clip that was still being saved.
                if let missedTarget, RecordingsAutoPlay.bestMatch(for: missedTarget, in: loader.files) == nil {
                    Label(
                        "No clip found around \(missedTarget.formatted(date: .omitted, time: .shortened)). Here is the rest of the day.",
                        systemImage: "info.circle"
                    )
                    .foregroundStyle(.secondary)
                }
                ForEach(filteredFiles) { row(for: $0) }
            }
            .listStyle(.plain)
        }
    }

    /// Centered in the leftover space, a message leaves a gap under the header
    /// that looks like a broken window.
    private func topPinned(@ViewBuilder _ message: () -> some View) -> some View {
        VStack(spacing: 0) {
            message().padding(.top, 32)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func row(for file: SearchFile) -> some View {
        let sub = loader.subFileMatch(for: file)
        return Button {
            play(file)
        } label: {
            RecordingRow(file: file, subFile: sub, detections: loader.effectiveDetections(for: file))
                // The gaps in the row are part of the button too.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            // Rows are high quality recordings, so only the low one can be missing.
            Button("Play in Low Quality", systemImage: "play.circle") { play(file, in: .low) }
                .disabled(sub == nil)
            Button("Play in High Quality", systemImage: "play.circle.fill") { play(file, in: .high) }
            Divider()
            Button("Bookmark this clip", systemImage: "bookmark") { bookmark(file) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Bookmark", systemImage: "bookmark.fill") { bookmark(file) }
                .tint(.accentColor)
        }
    }

    // MARK: - Notes under the list

    @ViewBuilder
    private var footer: some View {
        if bookmarkFailed {
            Divider()
            note("Couldn't save the bookmark.", systemImage: "exclamationmark.triangle")
        }
        if !loader.files.isEmpty {
            if !loader.alarmVideoEntries.isEmpty || !session.aiEventLog.isEmpty {
                Divider()
                detectionSourceNote
            } else if loader.eventsUnsupported, !loader.alarmVideoLoading,
                      loader.files.allSatisfy({ loader.effectiveDetections(for: $0).isEmpty }) {
                Divider()
                note("AI tags aren't being delivered from this camera. CGI Search doesn't expose them, and the Baichuan event channel hasn't reported any events yet for this session — tags will appear here as new motion/AI events are pushed by the hub.", systemImage: "info.circle")
            }
        }
    }

    private func note(_ text: LocalizedStringKey, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .foregroundStyle(.secondary)
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .reolensGlassToolbar()
    }

    private var detectionSourceNote: some View {
        let tagged = Set(loader.alarmVideoEntries.map(\.fileName)).count
        let live = session.aiEventLog.count
        return HStack(spacing: 8) {
            Label {
                Text("AI tags from Reolink Baichuan: \(tagged) tagged recording\(tagged == 1 ? "" : "s"), \(live) live event\(live == 1 ? "" : "s") this session.")
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(.green)
            }
            .font(.caption)
            Spacer()
            if loader.alarmVideoLoading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading detections")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .reolensGlassToolbar()
    }

    // MARK: - Playing

    /// Plays in the quality chosen in Settings unless one is given.
    private func play(_ file: SearchFile, in quality: RecordingQuality? = nil) {
        let subFile = loader.subFileMatch(for: file)
        let detections = loader.effectiveDetections(for: file)
        let quality = quality ?? store.preferences.defaultRecordingQuality
        Task {
            // Both are signed up front, so the player can switch between them.
            guard let url = try? await session.recordingURL(of: file) else {
                // The list has the same problem and shows it.
                await loader.reload()
                return
            }
            let high = PlayableRecording.Variant(url: url, file: file)
            var low: PlayableRecording.Variant?
            if let subFile, let url = try? await session.recordingURL(of: subFile) {
                low = .init(url: url, file: subFile)
            }
            log.info("Play channel=\(channel.channel) quality=\(quality.rawValue, privacy: .public) hasSub=\(subFile != nil)")
            nowPlaying = PlayableRecording(
                id: "\(channel.channel):\(file.name)",
                displayName: file.name,
                cameraID: session.entry.id,
                cameraName: channel.title,
                channel: channel.channel,
                startDate: file.startDate,
                endDate: file.endDate,
                detections: detections,
                highQuality: high,
                lowQuality: low,
                initialQuality: quality
            )
        }
    }

    // MARK: - Bookmarks

    /// This channel's, to match the sheet. A hub has one list for all channels.
    private var bookmarkCount: Int {
        bookmarks.count { $0.channel == channel.channel }
    }

    /// "Driveway · Home Hub", or one name when they are the same.
    private var cameraScopedName: String {
        let hub = session.entry.displayName
        let name = channel.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty || name == hub ? hub : "\(name) · \(hub)"
    }

    /// Off the main thread, because iCloud Drive can be slow to answer.
    private func loadBookmarks() async {
        let cameraID = session.entry.id
        bookmarks = await Task.detached(priority: .userInitiated) {
            RecordingBookmarkStore.read(cameraID: cameraID)
        }.value
    }

    /// Saves the bookmark and starts downloading its clip, to have it offline.
    private func bookmark(_ file: SearchFile) {
        guard let bookmark = RecordingBookmark(
            file: file,
            cameraID: session.entry.id,
            channel: channel.channel,
            detections: loader.effectiveDetections(for: file)
        ) else {
            reportBookmarkFailure()
            return
        }
        do {
            try RecordingBookmarkStore.add(bookmark)
            bookmarkFailed = false
            bookmarks = RecordingBookmarkStore.read(cameraID: session.entry.id)
            Task { await BookmarkAutoDownloader.shared.enqueueIfMissing(bookmark: bookmark, session: session) }
        } catch {
            log.warning("Couldn't save bookmark: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
            reportBookmarkFailure()
        }
    }

    private func reportBookmarkFailure() {
        bookmarkFailed = true
        AccessibilityNotification.Announcement("Couldn't save the bookmark.").post()
    }

    private var bookmarksSheet: some View {
        BookmarksSheet(
            cameraID: session.entry.id,
            cameraName: cameraScopedName,
            channel: channel.channel,
            bookmarks: $bookmarks,
            onPlay: { bookmark in
                switch source(for: bookmark) {
                case .recording(let file):
                    showingBookmarks = false
                    play(file)
                case .offlineCopy:
                    showingBookmarks = false
                    nowPlaying = PlayableRecording(
                        bookmark: bookmark,
                        cameraName: channel.title,
                        url: BookmarkAutoDownloader.localFileURL(for: bookmark)
                    )
                case .goneFromCamera: bookmarksStatus = Self.goneFromCamera
                case .dayNotOpen: bookmarksStatus = "Open this recording's day to play it."
                }
            },
            onExport: { save($0, to: $1) },
            transferable: { BookmarkClipTransferable.make(bookmark: $0, cameraName: channel.title) },
            exportStatus: $bookmarksStatus
        )
        .fileExporter(
            isPresented: $showingSavePanel,
            document: savePanelClip,
            contentTypes: [.mpeg4Movie],
            defaultFilename: savePanelClip?.suggestedFilename
        ) { result in
            savePanelClip = nil   // It holds the whole clip.
            switch result {
            case .success: bookmarksStatus = "Saved."
            case .failure(let error): bookmarksStatus = "Couldn't save: \(error.localizedDescription)"
            }
        } onCancellation: {
            savePanelClip = nil
        }
    }

    private static let goneFromCamera = "This recording is no longer on the camera."

    private func source(for bookmark: RecordingBookmark) -> RecordingsAutoPlay.BookmarkSource {
        RecordingsAutoPlay.source(
            for: bookmark,
            in: loader.files,
            loadedDay: loader.phase == .ready ? loader.selectedDate : nil,
            hasOfflineCopy: BookmarkAutoDownloader.hasLocalClip(for: bookmark)
        )
    }

    /// Cuts the clip to the bookmark, then hands it to Photos or a save panel.
    private func save(_ bookmark: RecordingBookmark, to destination: ClipExportDestination) {
        // Two saves would write the same cut copy.
        guard saveTask == nil else { return }
        let file: SearchFile?
        switch source(for: bookmark) {
        case .recording(let found): file = found
        case .offlineCopy: file = nil
        case .goneFromCamera:
            bookmarksStatus = Self.goneFromCamera
            return
        case .dayNotOpen:
            bookmarksStatus = "Open this recording's day in Recordings to export."
            return
        }
        // A bookmark covers its whole recording, so without the file they start together.
        let fileStart = file?.startDate ?? bookmark.startDate
        bookmarksStatus = "Preparing clip…"
        saveTask = Task {
            defer {
                saveTask = nil
                // Nothing else clears the cut copies. Recent ones may still be in use.
                ClipExportCoordinator.pruneStaging(olderThan: 30)
            }
            do {
                var source = BookmarkAutoDownloader.localFileURL(for: bookmark)
                if let file, !BookmarkAutoDownloader.hasLocalClip(for: bookmark) {
                    let url: URL
                    do {
                        url = try await session.recordingURL(of: file)
                    } catch {
                        // The system's text for a failed login can quote the camera's address.
                        if !Task.isCancelled { bookmarksStatus = "Export failed: \(ConnectFailureMessage.text(for: error))" }
                        return
                    }
                    source = try await PlayableRecordingTransferable.fullDownload(from: url, camera: session.entry.id)
                }
                let from = max(0, bookmark.startDate.timeIntervalSince(fileStart))
                let to = max(from, bookmark.endDate.timeIntervalSince(fileStart))
                let clip = try await ClipExportCoordinator.stage(ClipExportRequest(
                    sources: [.init(url: source, range: from...to)],
                    suggestedFilename: ClipExportCoordinator.suggestedFilename(
                        cameraName: cameraScopedName,
                        start: bookmark.startDate,
                        timeZone: .current
                    )
                )).stagedURL
                try Task.checkCancellation()
                switch destination {
                case .photos:
                    bookmarksStatus = switch await ClipPhotosSaver.save(videoFileURL: clip) {
                    case .saved: "Saved to Photos."
                    case .denied: "Photos access denied. Enable it in Settings to save clips."
                    case .unsupported: "Save to Photos isn't supported on this platform."
                    case .noFile: "Couldn't prepare the clip file."
                    case .failed(let message): "Couldn't save: \(message)"
                    }
                case .savePanel:
                    savePanelClip = ExportedClipDocument(
                        data: try Data(contentsOf: clip),
                        suggestedFilename: clip.lastPathComponent
                    )
                    bookmarksStatus = nil
                    showingSavePanel = true
                case .shareSheet, .dragOut:
                    log.warning("Unsupported export destination: \(destination.rawValue, privacy: .public)")
                }
            } catch {
                // Checked on the task, because cutting a clip reports a cancellation as its own error.
                if !Task.isCancelled { bookmarksStatus = "Export failed: \(error.localizedDescription)" }
            }
        }
    }
}

// MARK: - Row

private struct RecordingRow: View {
    let file: SearchFile
    let subFile: SearchFile?
    let detections: [DetectionType]

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.rectangle.fill")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(timeLabel).font(.body.monospacedDigit())
                if !metaLabel.isEmpty {
                    Text(metaLabel).font(.caption).foregroundStyle(.secondary)
                }
                if !detections.isEmpty {
                    // Under the time, because beside it they don't fit an iPhone.
                    HStack(spacing: 6) {
                        ForEach(detections, id: \.self) { tag(for: $0) }
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                if let size = file.sizeMB { sizeLabel("HD", size, tint: .blue) }
                if let size = subFile?.sizeMB { sizeLabel("SD", size, tint: .secondary) }
            }
            .help(sizeHelp)
        }
        .padding(.vertical, 4)
    }

    private func tag(for detection: DetectionType) -> some View {
        Label(detection.label, systemImage: detection.systemImage)
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint(for: detection))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint(for: detection).opacity(0.15), in: .capsule)
            .help(detection.label)
    }

    private func sizeLabel(_ quality: String, _ size: Double, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(quality)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(tint.opacity(0.15), in: .capsule)
                .foregroundStyle(tint)
            Text("\(size, specifier: "%.1f") MB")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var sizeHelp: String {
        switch (file.sizeMB, subFile?.sizeMB) {
        case (let high?, let low?):
            String(format: "High quality (HD) %.1f MB · Low quality (SD) %.1f MB — sub is %.0f%% the size of main", high, low, low / high * 100)
        case (let high?, nil):
            String(format: "High quality (HD) %.1f MB — this camera doesn't record a low-quality stream", high)
        case (nil, let low?):
            String(format: "Low quality (SD) %.1f MB", low)
        case (nil, nil):
            "Size unknown"
        }
    }

    private var timeLabel: String {
        guard let start = file.startDate else { return file.name }
        let time = start.formatted(date: .omitted, time: .standard)
        guard let duration = file.durationSeconds else { return time }
        return "\(time)  ·  \(Int(duration) / 60)m \(Int(duration) % 60)s"
    }

    private var metaLabel: String {
        var parts: [String] = []
        if let type = file.type { parts.append(type.capitalized) }
        // Hubs send zeros.
        if let width = file.width, let height = file.height, width > 0, height > 0 { parts.append("\(width)×\(height)") }
        if let rate = file.frameRate, rate > 0 { parts.append("\(rate) fps") }
        return parts.joined(separator: " · ")
    }

    private func tint(for detection: DetectionType) -> Color {
        switch detection {
        case .motion: .yellow
        case .person: .green
        case .vehicle: .blue
        case .pet: .orange
        case .face: .pink
        case .packageDelivery: .brown
        case .visitor: .indigo
        case .other: .secondary
        }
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
