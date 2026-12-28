import SwiftUI
import ReolinkAPI
import ReolinkStreaming
#if os(macOS)
import AppKit
#endif

/// One camera's live picture, in a grid or on its own.
///
/// - In a grid (`onTap` set) a tap opens the camera, and a camera without live
///   video shows its last picture. On its own, a tap wakes a sleeping camera.
/// - A battery camera is woken only when it is opened, never because it is in a
///   grid, and not for a picture either. Waking costs battery.
/// - Main and sub streams can have different native orientations, so the
///   portrait fix is worked out from this tile's own frames and never
///   saved.
///
/// Platform difference: a saved snapshot is shown in Finder on the Mac.
/// iPhone and iPad save to Photos, which has no such file to show.
public struct LiveTile: View {
    private let session: CameraSession
    private let channel: ChannelStatus
    private let stream: StreamKind
    private let title: String
    private let onTap: (() -> Void)?
    private let paused: Bool
    private let onPlayerChanged: ((LiveVideoPlayer?) -> Void)?
    private let preferPreview: Bool
    private let showsWholePicture: Bool
    private let forcesNameBadge: Bool

    @Environment(CameraStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player: LiveVideoPlayer?
    /// The start this tile is waiting on or showing. Stopping cancels it, so
    /// a start nobody wants any more gives up its turn. `preferPreview` and
    /// `paused` can't tell it: it holds the values from when it began.
    @State private var startTask: Task<Void, Never>?
    /// Saves the picture for the grid and the widget.
    @State private var previewTask: Task<Void, Never>?
    @State private var isVisible = false
    @State private var snapshotMessage: SnapshotMessage?
    /// When the still on screen was taken.
    @State private var stillDate: Date?

    /// - Parameters:
    ///   - title: The name to show. The one that the hub knows, unless given.
    ///   - paused: Stops the stream. Set while the same camera is open
    ///     elsewhere: a hub drops one of two streams to a channel.
    ///   - onPlayerChanged: Called when the player is made or goes away.
    ///     Picture in Picture needs it.
    ///   - preferPreview: Shows a saved still and never opens a stream.
    ///   - showsWholePicture: Never cuts anything off. In a grid, pictures
    ///     otherwise fill their cell, unless they are higher than wide.
    ///   - forcesNameBadge: Shows the camera name whatever the setting
    ///     says. Grids need it to tell tiles apart.
    public init(session: CameraSession, channel: ChannelStatus, stream: StreamKind, title: String? = nil,
                onTap: (() -> Void)? = nil, paused: Bool = false,
                onPlayerChanged: ((LiveVideoPlayer?) -> Void)? = nil,
                preferPreview: Bool = false, showsWholePicture: Bool = false, forcesNameBadge: Bool = false) {
        self.session = session
        self.channel = channel
        self.stream = stream
        self.title = title ?? channel.title
        self.onTap = onTap
        self.paused = paused
        self.onPlayerChanged = onPlayerChanged
        self.preferPreview = preferPreview
        self.showsWholePicture = showsWholePicture
        self.forcesNameBadge = forcesNameBadge
    }

    public var body: some View {
        // Read here so the tile lays out again when the first frame arrives.
        let rotation = LiveTileRules.rotation(user: userRotation, turn: player?.uprightTurn ?? 0)
        let isBatteryIdle = needsWake && player == nil

        ZStack {
            Color.black
            if preferPreview || (isBatteryIdle && isInGrid) {
                still(isDimmed: caption != nil)
            } else if isBatteryIdle {
                still(isDimmed: true)
                sleepingOverlay
            } else if let player {
                if case .failed(let message) = player.state {
                    // Usually the hub has too many streams open. A recent
                    // still says more than an error over a black tile.
                    still()
                    liveUnavailableOverlay(message)
                } else {
                    LiveVideoView(player: player, rotationDegrees: rotation)
                        // Without a name, VoiceOver has nothing to land on and zoom.
                        .accessibilityElement()
                        .accessibilityLabel("Live video, \(title)")
                    if player.state == .connecting {
                        spinner
                    }
                }
            } else {
                spinner
            }
            labels
        }
        .clipShape(.rect(cornerRadius: ReolensGlass.pictureRadius))
        .overlay(RoundedRectangle(cornerRadius: ReolensGlass.pictureRadius).strokeBorder(.white.opacity(0.08)))
        .contentShape(.rect)
        .preference(key: PictureRatioKey.self, value: LiveTileRules.ratio(player?.naturalSize, isSideways: rotation % 180 != 0))
        .onTapGesture {
            if let onTap {
                onTap()
            } else if isBatteryIdle {
                startPlayer(mayWake: true)
            }
        }
        .contextMenu { menu }
        .accessibilityActions { moveButtons }
        .overlay(alignment: .bottom) {
            if let snapshotMessage {
                Text(snapshotMessage.text)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular.tint(snapshotMessage.tint.opacity(0.55)), in: .capsule)
                    .padding(.bottom, 16)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: snapshotMessage)
        .onAppear {
            isVisible = true
        }
        .task(id: channel.channel) { resume() }
        .onChange(of: rotation) { _, newValue in
            player?.rotationDegrees = newValue
            fitVideo()
            // The saved picture is turned the way the video was.
            if player?.naturalSize != nil { capturePreviewWhenReady() }
        }
        // A new layout can keep the tile and its player.
        .onChange(of: showsWholePicture) { fitVideo() }
        .onChange(of: player?.naturalSize) { _, size in
            guard let size, size.width > 0, size.height > 0 else { return }
            fitVideo()
            capturePreviewWhenReady()
            // Some paired cameras (Argus 4 Pro) don't report two lenses, but
            // their frames give it away.
            if LiveTileRules.isDualLens(size), !session.isDualLens(channel: channel.channel) {
                store.recordDualLens(deviceID: session.entry.id, channel: channel.channel)
            }
        }
        .onChange(of: paused) { _, isPaused in
            if isPaused {
                stopPlayer()
            } else {
                resume(afterPause: true)
            }
        }
        // `.task` doesn't run again when only the Stills/Live switch changes.
        .onChange(of: preferPreview) { _, showsStill in
            if showsStill {
                stopPlayer()
            } else {
                resume()
            }
        }
        // The camera woke up by itself, or a tile in a grid learned that its
        // camera sleeps and gives up its turn.
        .onChange(of: needsWake) { _, needsWake in
            if !needsWake {
                resume()
            } else if isInGrid, player == nil {
                stopPlayer()
            }
        }
        .onDisappear {
            isVisible = false
            stopPlayer()
            onPlayerChanged?(nil)
        }
        .onChange(of: player == nil) { _, _ in
            // The layout can change while the tile waits for its turn.
            fitVideo()
            onPlayerChanged?(player)
        }
    }

    private var isInGrid: Bool { onTap != nil }

    /// Fills the cell, or shows the whole picture.
    private func fitVideo() {
        guard let player else { return }
        let turn = LiveTileRules.rotation(user: userRotation, turn: player.uprightTurn)
        let fills = isInGrid && !showsWholePicture
            && LiveTileRules.fillsCell(player.naturalSize, isSideways: turn % 180 != 0)
        player.displayLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
    }

    // MARK: - Starting and stopping

    private var needsWake: Bool {
        channel.isAsleep || session.isBatteryPowered(channel: channel.channel)
    }

    private func stopPlayer() {
        startTask?.cancel()
        startTask = nil
        player?.stop()
        player = nil
    }

    /// When the tile appears, after a pause, and after a switch from stills to
    /// live. An open camera is woken, also when it comes back from fullscreen.
    /// One in a grid never is.
    private func resume(afterPause: Bool = false) {
        guard LiveTileRules.startsOnItsOwn(
            showsStill: preferPreview, paused: paused, needsWake: needsWake, opensOnTap: onTap != nil
        ) else { return }
        startPlayer(mayWake: onTap == nil, afterPause: afterPause)
    }

    /// - Parameter mayWake: False in a grid. A tile can learn that its camera
    ///   runs on a battery while it waits its turn.
    private func startPlayer(mayWake: Bool, afterPause: Bool = false) {
        // A tile that shows a still or is off screen must not open a stream.
        if preferPreview || !isVisible { return }
        guard startTask == nil else { return }
        startTask = Task {
            // shortcut: 0.1 s for the stream this one takes over from to end at
            // the hub, drop it when `LiveVideoPlayer.stop()` can be awaited.
            // A camera on its own always takes over, from a tile or the last screen.
            if afterPause || onTap == nil { try? await Task.sleep(for: .milliseconds(100)) }
            await openStream(mayWake: mayWake)
        }
    }

    /// Runs in `startTask` only. Whoever cancels it also clears it.
    private func openStream(mayWake: Bool) async {
        // A hub drops streams when too many open at once, so tiles take turns.
        guard await LivePlayerStartGate.shared.acquire() else { return }
        if Task.isCancelled || preferPreview || !isVisible { return }
        // A sleeping camera is off the network and doesn't answer RTSP.
        if needsWake {
            guard mayWake else {
                startTask = nil
                return
            }
            await wakeCamera(context: "liveTile.startPlayer")
        }
        let newPlayer = await session.makePlayer(channel: channel.channel, stream: stream, rotationDegrees: userRotation)
        // Waking took seconds, so ask again.
        if Task.isCancelled || preferPreview || !isVisible { return }
        newPlayer.waitForTurn = { _ = await LivePlayerStartGate.shared.acquire() }
        player = newPlayer
        fitVideo()
        newPlayer.start()
    }

    private func wakeCamera(context: String) async {
        guard let baichuan = session.baichuanClient else { return }
        do {
            _ = try await baichuan.wakeBatteryCamera(channelID: UInt8(channel.channel))
        } catch {
            // Stopping the tile ends the wait early, which isn't a failure.
            if Task.isCancelled { return }
            // The raw error can hold the camera's address. The category can't.
            AppErrorRecorder.recordAsync(AppError.categorizeBaichuanFailure(error), context: context)
        }
    }

    // MARK: - Pieces

    private var userRotation: Int {
        store.rotation(for: session.entry.id, channel: channel.channel)
    }

    private var spinner: some View {
        ProgressView().tint(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Nil for a camera that can sleep. It would answer with an old picture or nothing.
    private var snapshotURL: (@Sendable () async -> URL?)? {
        let session = session, number = channel.channel
        guard !session.isBatteryPoweredOrAsleep(channel: number) else { return nil }
        return { await session.snapshotURL(channel: number) }
    }

    /// The last picture.
    @ViewBuilder
    private func still(isDimmed: Bool = false) -> some View {
        Group {
            if let sample = session.sample {
                SampleStill(file: sample.still(channel.channel))
            } else {
                CameraPreviewImage(
                    cameraID: session.entry.id,
                    channel: channel.channel,
                    rotation: userRotation,
                    snapshotURL: snapshotURL,
                    showsWhole: showsWholePicture || !isInGrid,
                    takenAt: $stillDate
                )
            }
        }
        .overlay(.black.opacity(isDimmed ? 0.55 : 0))
    }

    @ViewBuilder
    private var menu: some View {
        Button {
            Task { await saveSnapshot() }
        } label: {
            Label("Save Snapshot", systemImage: "camera.fill")
        }
        .disabled(player == nil)
        Divider()
        Button {
            store.rotateClockwise(deviceID: session.entry.id, channel: channel.channel)
        } label: {
            Label("Rotate Video (\(userRotation)°)", systemImage: "rotate.right")
        }
        if store.primaryChannel(for: session.entry.id) != channel.channel {
            Button {
                store.setPrimary(
                    deviceID: session.entry.id,
                    channel: channel.channel,
                    allChannels: session.liveChannels
                )
            } label: {
                Label("Make primary", systemImage: "star.fill")
            }
        }
        moveButtons
        Divider()
        Button {
            // Builds a new session. For a camera stuck on "Connecting…".
            store.reconnect(session.entry.id)
        } label: {
            Label("Reconnect", systemImage: "arrow.clockwise.circle")
        }
    }

    /// For people who can't drag a tile in the grid.
    @ViewBuilder
    private var moveButtons: some View {
        if onTap != nil {
            let order = store.orderedChannels(for: session.entry.id, channels: session.liveChannels)
                .map(\.channel)
            let (earlier, later) = LiveTileRules.neighbors(of: channel.channel, in: order)
            // VoiceOver offers these also where they are disabled.
            Button("Move Earlier", systemImage: "arrow.left") {
                if let earlier { move(channel.channel, before: earlier) }
            }
            .disabled(earlier == nil)
            Button("Move Later", systemImage: "arrow.right") {
                if let later { move(later, before: channel.channel) }
            }
            .disabled(later == nil)
        }
    }

    private func move(_ source: Int, before target: Int) {
        store.reorder(deviceID: session.entry.id, source: source, before: target, allChannels: session.liveChannels)
    }

    private func liveUnavailableOverlay(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(LiveTileRules.failureTitle(message, stage: session.connectionStage))
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
            Button {
                stopPlayer()
                startPlayer(mayWake: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .help(message)
            .accessibilityLabel("Retry live stream")
            // After `help`, which would read out the error and any camera
            // address in it.
            .accessibilityHint("Connects to the camera again.")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .padding(8)
        // In a grid, the name is at the bottom.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isInGrid ? .center : .bottom)
    }

    private var sleepingOverlay: some View {
        let isBattery = session.isBatteryPowered(channel: channel.channel)
        return VStack(spacing: 10) {
            if startTask != nil {
                // Waking takes seconds. Without a sign of it, people tap again.
                ProgressView().tint(.white)
                Text("Waking…")
                    .font(.caption.weight(.medium))
            } else {
                Image(systemName: isBattery ? "battery.50" : "moon.zzz.fill").font(.title2)
                Text(isBattery ? "Battery camera" : "Sleeping")
                    .font(.caption.weight(.medium))
                Text(LiveTileRules.sleepingHint(battery: isBattery))
                    .font(.caption2)
                    .opacity(0.8)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The name, and in a grid what the picture is. On its own, the bottom of the
    /// video belongs to the camera's controls.
    private var labels: some View {
        HStack(spacing: 8) {
            if forcesNameBadge || !store.isAppBadgeHidden(deviceID: session.entry.id, channel: channel.channel) {
                nameBadge
            }
            Spacer(minLength: 0)
            Group {
                if isInGrid, let caption {
                    Text(caption).onPicture()
                } else if let stillDate, showsStill {
                    // Counts on while the picture stays.
                    TimelineView(.everyMinute) { _ in
                        Text(LiveTileRules.age(of: stillDate, now: .now)).onPicture()
                    }
                }
            }
            .lineLimit(1)
            .layoutPriority(1)
            // The name's value says it.
            .accessibilityHidden(true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isInGrid ? .bottom : .top)
    }

    /// Whether a still is on screen, in place of live video.
    private var showsStill: Bool {
        if case .failed = player?.state { return true }
        return player == nil && (preferPreview || needsWake)
    }

    private var isReachable: Bool {
        if case .error = session.status { false } else { true }
    }

    private var caption: String? {
        LiveTileRules.caption(isOnline: isReachable && channel.isOnline, isAsleep: isReachable && channel.isAsleep)
    }

    private var nameBadge: some View {
        HStack(spacing: 6) {
            if channel.isAsleep { Image(systemName: "moon.fill") }
            Text(title)
                .fontWeight(.semibold)
                .lineLimit(1)
            if session.motionState[channel.channel] == true {
                Image(systemName: "figure.walk.motion").foregroundStyle(.yellow)
            }
            if session.aiTriggered[channel.channel] == true {
                Image(systemName: "sparkles").foregroundStyle(.green)
            }
        }
        .font(.caption)
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .reolensCameraControl(isOverVideo: true, in: .capsule)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(state)
    }

    private var state: String {
        var failure: String?
        if case .failed(let message) = player?.state {
            failure = LiveTileRules.failureTitle(message, stage: session.connectionStage)
        }
        return LiveTileRules.state(
            isOnline: isReachable && channel.isOnline, isAsleep: channel.isAsleep, failure: failure,
            motion: session.motionState[channel.channel] == true,
            detection: session.aiTriggered[channel.channel] == true
        )
    }

    // MARK: - Snapshots

    /// Save a still from the live video for the grid and the widgets. The
    /// first picture is ready a moment after the frame size is, so try a
    /// few times.
    private func capturePreviewWhenReady() {
        // Those pictures are in the user's own folders.
        guard session.sample == nil else { return }
        let cameraID = session.entry.id
        let channelID = channel.channel
        let cameraName = session.name(of: channel)
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            for attempt in 1...5 {
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000)
                if Task.isCancelled { return }
                guard let cgImage = player?.currentSnapshot() else { continue }
                let turn = userRotation
                Task.detached(priority: .utility) {
                    await CameraPreviewService.shared.storeFromLiveAndPublishToWidget(
                        cgImage: cgImage,
                        cameraID: cameraID,
                        channel: channelID,
                        turn: turn,
                        cameraName: cameraName
                    )
                }
                return
            }
        }
    }

    private func saveSnapshot() async {
        guard let player else { return }
        let name = "\(session.entry.displayName)-ch\(channel.channel + 1)"
        let result = await SnapshotSaver.save(player.currentSnapshot(), cameraName: name)
        let message = SnapshotMessage(result: result)
        snapshotMessage = message
        AccessibilityNotification.Announcement(message.text).post()
        #if os(macOS)
        if case .saved(let url?) = result {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        #endif
        try? await Task.sleep(for: .seconds(2))
        snapshotMessage = nil
    }
}

/// The picture of a demo camera. It comes with the app.
struct SampleStill: View {
    let file: URL
    @State private var jpeg: Data?

    var body: some View {
        // Clear, so that the space it takes doesn't change when the picture comes.
        Color.clear
            .overlay {
                if let jpeg, let image = Image(jpegData: jpeg) {
                    image.resizable().scaledToFill()
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .task(id: file) { jpeg = await Self.read(file) }
    }

    nonisolated static func read(_ file: URL) async -> Data? {
        // safe: without its picture, the tile stays black until the video starts.
        try? Data(contentsOf: file)
    }
}

/// Shown over the tile for two seconds after saving a snapshot.
private struct SnapshotMessage: Equatable {
    let text: String
    let tint: Color

    init(result: SnapshotSaver.Result) {
        switch result {
        case .saved(let file):
            // The Mac saves a file. iPhone and iPad save to Photos.
            text = file == nil ? "Saved to Photos" : "Saved to Pictures"
            tint = .green
        case .denied:
            text = "Photos access denied"
            tint = .orange
        case .noFrame:
            text = "Camera still connecting"
            tint = .gray
        case .failed(let message):
            text = "Save failed: \(message)"
            tint = .red
        }
    }
}

extension ChannelStatus {
    /// The camera's name, or its place on the hub when it has none.
    var title: String {
        let name = (name ?? "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Channel \(channel + 1)" : name
    }
}

/// The live tile's decisions, apart from the view so they can be tested.
enum LiveTileRules {
    /// The user's rotation, plus the turn that puts the video upright.
    static func rotation(user: Int, turn: Int) -> Int {
        ((user + turn) % 360 + 360) % 360
    }

    static func neighbors(of channel: Int, in order: [Int]) -> (earlier: Int?, later: Int?) {
        guard let place = order.firstIndex(of: channel) else { return (nil, nil) }
        return (order.prefix(place).last, order.dropFirst(place + 1).first)
    }

    /// Two lenses side by side make a frame near 32:9. One lens makes 16:9.
    static func isDualLens(_ frame: CGSize) -> Bool {
        let shortSide = min(frame.width, frame.height)
        return shortSide > 0 && max(frame.width, frame.height) / shortSide >= 2
    }

    /// Whether a tile opens its stream when it appears. A tile that opens
    /// the camera on tap is in a grid, and a grid never wakes a camera.
    static func startsOnItsOwn(showsStill: Bool, paused: Bool, needsWake: Bool, opensOnTap: Bool) -> Bool {
        !showsStill && !paused && !(needsWake && opensOnTap)
    }

    static func failureTitle(_ message: String, stage: ConnectionStage) -> String {
        if case .failed(let reason) = stage, mentions(["auth", "password"], in: reason) {
            return "Check password"
        }
        return mentions(["auth", "401", "unauthorized", "password"], in: message) ? "Check password" : "Live unavailable"
    }

    /// What VoiceOver says after the camera's name.
    static func state(isOnline: Bool, isAsleep: Bool, failure: String?, motion: Bool, detection: Bool) -> String {
        [
            isOnline ? nil : "Offline", isAsleep ? "Asleep" : nil, failure,
            motion ? "Motion" : nil, detection ? "Detection" : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    static func sleepingHint(battery: Bool) -> String {
        battery ? "\(Pointer.tap) to wake & connect." : "\(Pointer.tap) to connect."
    }

    /// Why a tile in a grid has no new picture. Nil when it can have one.
    static func caption(isOnline: Bool, isAsleep: Bool) -> String? {
        // A sleeping camera can count as offline.
        isAsleep ? "Asleep" : isOnline ? nil : "Offline"
    }

    /// Width by height of a picture as it is shown. Nil before its size is known.
    static func ratio(_ picture: CGSize?, isSideways: Bool) -> CGFloat? {
        guard let picture, picture.width > 0, picture.height > 0 else { return nil }
        return isSideways ? picture.height / picture.width : picture.width / picture.height
    }

    /// Whether a picture fills a 16:9 cell. One that is higher than wide would
    /// lose most of itself. Before its size is known, it fills.
    static func fillsCell(_ picture: CGSize?, isSideways: Bool = false) -> Bool {
        guard let picture, picture.width > 0, picture.height > 0, picture.width != picture.height else { return true }
        return (picture.width > picture.height) != isSideways
    }

    /// "5 min. ago", and "now" for a new picture, also with a clock that is off.
    static func age(of date: Date, now: Date, locale: Locale = .current) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .named
        formatter.locale = locale
        return formatter.localizedString(for: now.timeIntervalSince(date) < 60 ? now : date, relativeTo: now)
    }

    private static func mentions(_ words: [String], in text: String) -> Bool {
        let lowered = text.lowercased()
        return words.contains { lowered.contains($0) }
    }
}
