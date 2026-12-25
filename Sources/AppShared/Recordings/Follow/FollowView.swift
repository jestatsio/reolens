import AVFoundation
import ReolinkAPI
import SwiftUI

/// One large video that goes to whichever camera saw motion next, above a timeline with a
/// row for each camera. `FollowPlayer` does the work.
struct FollowView: View {
    /// The alert to start with.
    struct Alert: Hashable {
        let camera: CameraChannelKey
        let time: Date
    }

    private let sources: [FollowDay.Source]
    /// The whole day, also with 23 or 25 hours.
    private let day: DateInterval
    private let quality: RecordingQuality

    @Environment(CameraStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var heightClass
    #endif
    @State private var player: FollowPlayer
    @State private var ending: FollowEnding
    @State private var window = FollowWindow.tenMinutes
    @State private var descriptions: [EventDescription] = []
    /// Goes up with Try Again.
    @State private var attempt = 0
    @State private var isInBackground = false
    /// A jump takes long enough to say so.
    @State private var isSlow = false

    /// - Parameters:
    ///   - sessions: Those of `cameras`. All of them must be able to search.
    ///   - quality: The one chosen in Settings.
    ///   - ending: For whoever shows this, to end it once it has gone.
    init(
        sessions: [CameraSession], cameras: [CameraChannelKey], day: Date, alert: Alert? = nil, quality: RecordingQuality,
        ending: FollowEnding
    ) {
        let whole = Calendar.current.dateInterval(of: .day, for: day) ?? DateInterval(start: day, duration: 86_400)
        let sessions = Dictionary(sessions.map { ($0.entry.id, $0) }, uniquingKeysWith: { first, _ in first })
        var sources = cameras.compactMap { camera in
            sessions[camera.deviceID].map { session in
                FollowDay.Source(
                    camera: camera, uid: session.liveChannels.first { $0.channel == camera.channel }?.uid, session: session
                )
            }
        }
        // A hub is asked about one camera after another, so the alert's goes first.
        if let alert, let index = sources.firstIndex(where: { $0.camera == alert.camera }) {
            sources.insert(sources.remove(at: index), at: 0)
        }
        self.sources = sources
        self.day = whole
        self.quality = quality
        _ending = State(wrappedValue: ending)
        _player = State(wrappedValue: FollowPlayer(
            cameras: cameras.filter { sessions[$0.deviceID] != nil }, at: alert?.time ?? whole.start, alertCamera: alert?.camera
        ) { stop in
            RecordingClip(stop, cameraName: stop.camera.label, quality: quality) {
                guard let session = sessions[stop.camera.deviceID] else { throw ClipProblem.notConnected }
                return try await session.recordingURL(of: stop.file)
            }
        })
    }

    /// For previews: with what this player has, and without asking a camera.
    init(day: DateInterval, player: FollowPlayer) {
        sources = []
        self.day = day
        quality = .high
        _ending = State(wrappedValue: FollowEnding())
        _player = State(wrappedValue: player)
    }

    var body: some View {
        NavigationStack {
            content
                #if os(macOS)
                // The date is right above the picture there.
                .padding(.top, 8)
                #endif
                .navigationTitle(FollowWords.title)
                .navigationSubtitle(day.start.formatted(date: .abbreviated, time: .omitted))
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 900, idealWidth: 1100, minHeight: 640, idealHeight: 780)
        #endif
        .background { shortcuts }
        .task {
            while !Task.isCancelled {
                player.tick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .task(id: attempt) { await keepLoading() }
        .task {
            guard store.places.sample == nil else { return }
            let changes = NotificationCenter.default.notifications(named: EventDescriptions.didChange)
            descriptions = await EventDescriptions.shared.all()
            for await _ in changes { descriptions = await EventDescriptions.shared.all() }
        }
        .task(id: player.isWaiting) {
            isSlow = false
            guard player.isWaiting else { return }
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { isSlow = true }
        }
        .onChange(of: clipID) {
            if let stop = player.current?.stop { AccessibilityNotification.Announcement(FollowWords.spoken(stop)).post() }
        }
        .onChange(of: scenePhase, initial: true) {
            isInBackground = scenePhase == .background
            // Nobody watches.
            if isInBackground { player.rest() }
        }
        // The pictures of the list behind it wait, because a hub limits its connections.
        .onAppear { ending.begin(player) }
        .onDisappear { ending.end() }
    }

    // MARK: - Loading

    private var isToday: Bool { Calendar.current.isDateInToday(day.start) }

    /// Asks the cameras, and today again every minute once everything has played.
    private func keepLoading() async {
        await load()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled, isToday, player.isFinished, !isInBackground { await load() }
        }
    }

    private func load() async {
        let records = await store.places.alerts.load() ?? []
        if Task.isCancelled { return }
        var alerts: [CameraChannelKey: [MotionTimes.Alert]] = [:]
        for record in records where day.contains(record.timestamp) && record.detectionTag != "test" {
            guard record.source == .local || record.source == .cloudKitSilentPush,
                  let camera = sources.first(where: { $0.camera.isCamera(record.cameraID, channel: record.channel) })?.camera
            else { continue }
            let detection = record.detectionTag.flatMap { DetectionType(rawValue: $0) ?? DetectionType.fromReolinkString($0) }
            alerts[camera, default: []].append(MotionTimes.Alert(time: record.timestamp, detection: detection))
        }
        await FollowDay.load(sources, day: day, until: Date(), quality: quality, alerts: alerts) { player.update($0) }
    }

    private func tryAgain() {
        for row in player.rows where row.state == .failed { player.update(FollowRow(camera: row.camera)) }
        attempt += 1
    }

    // MARK: - Layout

    private var clipID: ObjectIdentifier? { player.current.map { ObjectIdentifier($0.clip) } }

    /// An iPhone on its side.
    private var isLow: Bool {
        #if os(iOS)
        heightClass == .compact
        #else
        false
        #endif
    }

    private var content: some View {
        // The same views either way, so that turning an iPhone doesn't start the video over.
        let layout = isLow ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            stage
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: isLow ? .infinity : nil)
                // Not behind the title, which would be black on black.
                .background(.black, ignoresSafeAreaEdges: isLow ? [.leading, .bottom] : [])
                .layoutPriority(1)
            // Where there is little room, everything scrolls.
            if typeSize.isAccessibilitySize || isLow {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        caption
                        controls
                        timeline
                    }
                    .padding(16)
                }
                .frame(minWidth: isLow ? 320 : 0, minHeight: isLow ? 0 : 280)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    caption
                    controls
                    ScrollView { timeline }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .padding([.horizontal, .top], 16)
                .frame(minHeight: 280)
            }
        }
    }

    // MARK: - The picture

    private var stage: some View {
        ZStack {
            Color.black
            // The next one is there already, below, so that a jump is only a cut.
            ForEach([player.next, player.current].compactMap(\.self), id: \.surfaceID) { loaded in
                if let video = (loaded.clip as? RecordingClip)?.player {
                    AVPlayerSurface(player: video, showsControls: false)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .zIndex(loaded.surfaceID == clipID ? 1 : 0)
                }
            }
            overlay.zIndex(2)
        }
        .clipped()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var overlay: some View {
        if player.current == nil, player.next == nil, let empty = FollowWords.empty(player.rows) {
            ViewThatFits(in: .vertical) {
                message(empty)
                ScrollView { message(empty) }
            }
        } else if player.isFinished {
            VStack(spacing: 12) {
                Text(endText).multilineTextAlignment(.center)
                Button("Start Over") { startOver() }.buttonStyle(.bordered).tint(.white)
            }
            .padding(16)
            .background(.black.opacity(0.65), in: .rect(cornerRadius: 16))
            .padding(16)
        } else if player.isPaused, player.next == nil, player.current == nil || player.isWaiting {
            // Back from the background: nothing loads until somebody asks for it.
            Button("Play", systemImage: "play.fill") { player.togglePause() }
                .buttonStyle(.bordered)
                .controlSize(.large)
        } else if player.current == nil {
            ProgressView(loadingText)
        } else if player.isWaiting {
            if isSlow { note { ProgressView().controlSize(.small); Text(loadingText) } }
        } else if let skipped = player.skipped {
            note { Text("Skipped a clip from \(skipped.label). It didn't load.") }
        }
    }

    private var loadingText: String { player.next.map { "Loading \($0.stop.camera.label)…" } ?? "Loading…" }

    /// At the bottom of the picture, which stays.
    private func note(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) { content() }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.65), in: .capsule)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var endText: String {
        if !player.isFollowing { return "No more recordings from this camera on this day." }
        return isToday ? "That's all so far. New motion plays by itself." : "No more motion on this day."
    }

    private func startOver() {
        // Also with the cameras whose clips didn't load.
        if player.isFollowing { player.follow() }
        player.seek(to: day.start)
    }

    @ViewBuilder
    private func message(_ empty: FollowWords.Empty) -> some View {
        switch empty {
        case .looking(let answered, let count):
            ProgressView {
                VStack(spacing: 4) {
                    Text("Looking for motion…")
                    Text("\(answered) of \(count) cameras").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(16)
        case .noMotion:
            ContentUnavailableView(
                "No Motion", systemImage: "moon.zzz",
                description: Text(isToday ? "No motion so far today." : "None of these cameras saw motion on this day.")
            )
        case .noTimes:
            ContentUnavailableView(
                "No Motion Times", systemImage: "clock.badge.questionmark",
                description: Text("These cameras record all day but didn't say when something moved. Tap a camera to watch its recording.")
            )
        case .noAnswer:
            ContentUnavailableView {
                Label("Can't Reach Your Cameras", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check that they're on and connected, then try again.")
            } actions: {
                Button("Try Again", action: tryAgain)
            }
        }
    }

    // MARK: - Below the picture

    private var caption: some View {
        let stop = player.current?.stop
        return VStack(alignment: .leading, spacing: 2) {
            // A space keeps the line, so that nothing below it moves.
            Text(stop?.camera.label ?? " ").font(.headline)
            Text(stop.map { [FollowWords.kinds($0), player.time.formatted(date: .omitted, time: .standard)].compactMap(\.self).joined(separator: " · ") } ?? " ")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if !descriptions.isEmpty {
                let sentence = stop.flatMap(sentence)
                Label(sentence ?? " ", systemImage: "sparkles")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .opacity(sentence == nil ? 0 : 1)
                    .accessibilityLabel("AI description: \(sentence ?? "")")
                    .accessibilityHidden(sentence == nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sentence(for stop: FollowStop) -> String? {
        guard let start = stop.span?.start ?? stop.file.startDate, let end = stop.span?.end ?? stop.file.endDate else { return nil }
        return descriptions.text(cameraID: stop.camera.deviceID, channel: stop.camera.channel, from: start, to: end)
    }

    private var controls: some View {
        // One line where it fits, also with large text.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                playControls
                following
                Spacer(minLength: 0)
                lengths.pickerStyle(.segmented).fixedSize()
            }
            HStack(spacing: 16) {
                playControls
                following
                Spacer(minLength: 0)
                lengths.pickerStyle(.menu).fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                playControls
                following
                lengths.pickerStyle(.menu)
            }
        }
    }

    private var playControls: some View {
        HStack(spacing: 12) {
            Button("Previous Motion", systemImage: "backward.end.fill") { player.previousMotion() }
                .help("Previous Motion")
            Button(player.isPaused ? "Play" : "Pause", systemImage: player.isPaused ? "play.fill" : "pause.fill") { player.togglePause() }
                .disabled(player.isFinished)
                .help(player.isPaused ? "Play" : "Pause")
            Button("Next Motion", systemImage: "forward.end.fill") { player.nextMotion() }
                .help("Next Motion")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    @ViewBuilder
    private var following: some View {
        if player.isFollowing {
            Label("Following", systemImage: FollowWords.icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            Button("Resume Following", systemImage: FollowWords.icon) { player.follow() }
        }
    }

    private var lengths: some View {
        Picker("Timeline Length", selection: $window) {
            ForEach(FollowWindow.allCases) { Text($0.label).tag($0) }
        }
        .labelsHidden()
    }

    private var timeline: some View {
        FollowTimeline(
            rows: player.rows, day: day, time: player.time, window: window, onScreen: player.current?.stop.camera,
            stay: { player.stay(on: $0, at: $1) }, seek: { player.seek(to: $0) },
            step: { $0 ? player.nextMotion() : player.previousMotion() }
        )
    }

    // MARK: - Keyboard

    /// Not on the buttons themselves, because `controls` has them in several layouts.
    /// ↑ and ↓ stay on the camera above or below.
    private var shortcuts: some View {
        Group {
            Button("Play or Pause") { player.togglePause() }.keyboardShortcut(.space, modifiers: [])
            Button("Previous Motion") { player.previousMotion() }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next Motion") { player.nextMotion() }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Resume Following") { player.follow() }.keyboardShortcut("f", modifiers: []).disabled(player.isFollowing)
            Button("Camera Above") { stay(by: -1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("Camera Below") { stay(by: 1) }.keyboardShortcut(.downArrow, modifiers: [])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func stay(by step: Int) {
        let rows = player.rows
        // Where a jump that still loads goes, so that pressing it twice moves two rows.
        let shown = player.isWaiting ? player.next ?? player.current : player.current
        let now = shown.flatMap { shown in rows.firstIndex { $0.camera == shown.stop.camera } }
        var index = now.map { $0 + step } ?? 0
        while rows.indices.contains(index) {
            // One without a recording from then on has nothing to stay on.
            if rows[index].recorded.contains(where: { $0.end > player.time }) {
                return player.stay(on: rows[index].camera, at: player.time)
            }
            index += step
        }
    }
}

private extension FollowPlayer.Loaded {
    var surfaceID: ObjectIdentifier { ObjectIdentifier(clip) }
}

// MARK: - Opening it

/// Closes the player once, whichever way out SwiftUI reports: it can leave out `onDisappear`
/// or `onDismiss`.
@MainActor
final class FollowEnding {
    private var player: FollowPlayer?
    private static let playingID = "follow"

    func begin(_ player: FollowPlayer) {
        guard self.player !== player else { return }
        end()
        self.player = player
        ClipPictures.shared.setPlaying(Self.playingID, true)
    }

    func end() {
        guard let player else { return }
        self.player = nil
        ClipPictures.shared.setPlaying(Self.playingID, false)
        player.close()
    }
}

/// What to follow.
struct FollowRequest: Identifiable {
    let id = UUID()
    let sessions: [CameraSession]
    let cameras: [CameraChannelKey]
    let day: Date
    var alert: FollowView.Alert?
}

extension View {
    /// Mac and the others differ on purpose: a sheet on the Mac, the whole screen elsewhere.
    func followScreen(_ request: Binding<FollowRequest?>) -> some View { modifier(FollowPresenter(request: request)) }
}

private struct FollowPresenter: ViewModifier {
    @Binding var request: FollowRequest?
    @State private var ending = FollowEnding()
    @Environment(CameraStore.self) private var store

    func body(content: Content) -> some View {
        #if os(macOS)
        content.sheet(item: $request, onDismiss: { ending.end() }) { screen($0) }
        #else
        content.fullScreenCover(item: $request, onDismiss: { ending.end() }) { screen($0) }
        #endif
    }

    private func screen(_ request: FollowRequest) -> some View {
        FollowView(
            sessions: request.sessions, cameras: request.cameras, day: request.day, alert: request.alert,
            quality: store.preferences.defaultRecordingQuality, ending: ending
        )
        .cameraListSaveAlert(for: store)
    }
}

/// Opens Follow the Action, by its icon.
struct FollowButton: View {
    let action: () -> Void

    var body: some View {
        Button(FollowWords.title, systemImage: FollowWords.icon, action: action).help(FollowWords.title)
    }
}
