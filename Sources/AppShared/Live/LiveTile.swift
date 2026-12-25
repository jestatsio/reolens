import SwiftUI
import ReolinkAPI
import ReolinkStreaming
#if os(macOS)
import AppKit
#endif

/// One camera's live picture, in a grid or on its own.
///
/// - In a grid (`onTap` set) a tap opens the camera. On its own, a tap
///   wakes a sleeping camera.
/// - A battery camera is woken for live video only when it is opened,
///   never because it is in a grid. Waking costs battery.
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
    private let onTap: (() -> Void)?
    private let paused: Bool
    private let onPlayerChanged: ((LiveVideoPlayer?) -> Void)?
    private let preferPreview: Bool
    private let centerCropPreview: Bool
    private let forcesNameBadge: Bool

    @Environment(CameraStore.self) private var store
    @State private var player: LiveVideoPlayer?
    /// The start this tile is waiting on or showing. Stopping cancels it, so
    /// a start nobody wants any more gives up its turn. `preferPreview` and
    /// `paused` can't tell it: it holds the values from when it began.
    @State private var startTask: Task<Void, Never>?
    /// Saves the picture for the grid and the widget.
    @State private var previewTask: Task<Void, Never>?
    @State private var isVisible = false
    @State private var snapshotMessage: SnapshotMessage?

    /// - Parameters:
    ///   - paused: Stops the stream. Set while the same camera is open
    ///     elsewhere: a hub drops one of two streams to a channel.
    ///   - onPlayerChanged: Called when the player is made or goes away.
    ///     Picture in Picture needs it.
    ///   - preferPreview: Shows a saved still and never opens a stream.
    ///   - centerCropPreview: Fills the cell and cuts off the sides. For
    ///     wide dual-lens pictures in 16:9 cells. Others show in full.
    ///   - forcesNameBadge: Shows the camera name whatever the setting
    ///     says. Grids need it to tell tiles apart.
    public init(session: CameraSession, channel: ChannelStatus, stream: StreamKind,
                onTap: (() -> Void)? = nil, paused: Bool = false,
                onPlayerChanged: ((LiveVideoPlayer?) -> Void)? = nil,
                preferPreview: Bool = false, centerCropPreview: Bool = false, forcesNameBadge: Bool = false) {
        self.session = session
        self.channel = channel
        self.stream = stream
        self.onTap = onTap
        self.paused = paused
        self.onPlayerChanged = onPlayerChanged
        self.preferPreview = preferPreview
        self.centerCropPreview = centerCropPreview
        self.forcesNameBadge = forcesNameBadge
    }

    public var body: some View {
        // Read here so the tile lays out again when the first frame arrives.
        let rotation = LiveTileRules.rotation(user: userRotation, turn: player?.uprightTurn ?? 0)
        let isBatteryIdle = needsWake && player == nil

        ZStack(alignment: .topLeading) {
            Color.black
            if preferPreview {
                still(prepareForFetch: { @MainActor in
                    // A sleeping camera answers a still request with an old
                    // picture or nothing.
                    guard session.isBatteryPoweredOrAsleep(channel: channel.channel) else { return }
                    await wakeCamera(context: "liveTile.still")
                })
            } else if isBatteryIdle {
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
                        .accessibilityLabel("Live video, \(channel.title)")
                    if player.state == .connecting {
                        spinner
                    }
                }
            } else {
                spinner
            }
            if forcesNameBadge || !store.isAppBadgeHidden(deviceID: session.entry.id, channel: channel.channel) {
                nameBadge
            }
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08)))
        .contentShape(.rect)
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
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: snapshotMessage)
        .onAppear {
            isVisible = true
        }
        .task(id: channel.channel) { resume() }
        .onChange(of: rotation) { _, newValue in
            player?.rotationDegrees = newValue
            // The saved picture is turned the way the video was.
            if player?.naturalSize != nil { capturePreviewWhenReady() }
        }
        // A new layout can keep the tile and its player.
        .onChange(of: centerCropPreview) { _, crops in
            player?.displayLayer.videoGravity = crops ? .resizeAspectFill : .resizeAspect
        }
        .onChange(of: player?.naturalSize) { _, size in
            guard let size, size.width > 0, size.height > 0 else { return }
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
            } else if onTap != nil, player == nil {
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
            player?.displayLayer.videoGravity = centerCropPreview ? .resizeAspectFill : .resizeAspect
            onPlayerChanged?(player)
        }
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
        // As the stills do.
        newPlayer.displayLayer.videoGravity = centerCropPreview ? .resizeAspectFill : .resizeAspect
        newPlayer.waitForTurn = { _ = await LivePlayerStartGate.shared.acquire() }
        player = newPlayer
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
        store.rotation(for: session.entry.id, channel: channel.channel, stream: stream)
    }

    private var spinner: some View {
        ProgressView().tint(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func still(prepareForFetch: (@Sendable () async -> Void)? = nil) -> some View {
        if let sample = session.sample {
            SampleStill(file: sample.still(channel.channel))
        } else {
            CameraPreviewImage(
                cameraID: session.entry.id,
                cameraName: session.entry.displayName,
                channel: channel.channel,
                snapshotURLProvider: { [session, channelID = channel.channel] in
                    await session.snapshotURL(channel: channelID)
                },
                prepareForFetch: prepareForFetch,
                centerCrop: centerCropPreview
            )
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button {
            Task { await saveSnapshot() }
        } label: {
            Label("Save Snapshot", systemImage: "camera.fill")
        }
        // The demo saves nothing outside itself.
        .disabled(player == nil || session.sample != nil)
        Divider()
        Button {
            store.rotateClockwise(deviceID: session.entry.id, channel: channel.channel, stream: stream)
        } label: {
            Label("Rotate \(streamLabel) feed (\(userRotation)°)", systemImage: "rotate.right")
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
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
                Text(LiveTileRules.sleepingHint(battery: isBattery, opensOnTap: onTap != nil))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var nameBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: channel.isAsleep ? "moon.zzz" : "video.fill")
            Text(channel.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Spacer()
            if session.motionState[channel.channel] == true {
                Image(systemName: "figure.walk.motion").foregroundStyle(.yellow)
            }
            if session.aiTriggered[channel.channel] == true {
                Image(systemName: "sparkles").foregroundStyle(.green)
            }
        }
        .foregroundStyle(.primary)
        .reolensGlassBadge()
        .padding(8)
        .accessibilityElement()
        .accessibilityLabel(channel.title)
        .accessibilityValue(state)
    }

    private var state: String {
        var failure: String?
        if case .failed(let message) = player?.state {
            failure = LiveTileRules.failureTitle(message, stage: session.connectionStage)
        }
        return LiveTileRules.state(
            isOnline: channel.isOnline, isAsleep: channel.isAsleep, failure: failure,
            motion: session.motionState[channel.channel] == true,
            detection: session.aiTriggered[channel.channel] == true
        )
    }

    private var streamLabel: String {
        switch stream {
        case .main: "main"
        case .sub: "preview"
        case .ext: "ext"
        }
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
        let cameraName: String = {
            let channelName = (channel.name?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 }
            return channelName ?? session.entry.displayName
        }()
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            for attempt in 1...5 {
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000)
                if Task.isCancelled { return }
                guard let cgImage = player?.currentSnapshot() else { continue }
                Task.detached(priority: .utility) {
                    await CameraPreviewService.shared.storeFromLiveAndPublishToWidget(
                        cgImage: cgImage,
                        cameraID: cameraID,
                        channel: channelID,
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
        snapshotMessage = SnapshotMessage(result: result)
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

    nonisolated private static func read(_ file: URL) async -> Data? {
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

    static func sleepingHint(battery: Bool, opensOnTap: Bool) -> String {
        if opensOnTap {
            return battery ? "\(Pointer.tap) to open & wake." : "\(Pointer.tap) to open."
        }
        return battery ? "\(Pointer.tap) to wake & connect." : "\(Pointer.tap) to connect."
    }

    private static func mentions(_ words: [String], in text: String) -> Bool {
        let lowered = text.lowercased()
        return words.contains { lowered.contains($0) }
    }
}
