import SwiftUI
import ReolinkAPI
import ReolinkStreaming

/// One camera: live video with its controls, its recordings and its settings.
///
/// Everything this view remembers belongs to one camera. Give it a new `id`
/// where the camera can change under it.
///
/// The controls are over the video and fade out, or below it where the picture is
/// small. That depends on the size alone, so it is the same on every device. On a
/// folded iPhone, the video has one half and the controls the other.
///
/// Platform differences: only iPhone and iPad have Picture in Picture, because
/// the Mac's version can't show this kind of video. The Live, Recordings and
/// Settings picker is in the toolbar of a Mac window. A Mac sheet has no
/// toolbar on top, and on iPhone and iPad it would take the place of the
/// camera's name, so there it is above the content.
struct ChannelDetailView: View {
    private enum Pane: String, CaseIterable {
        case live = "Live", recordings = "Recordings", settings = "Settings"
    }

    private let session: CameraSession
    private let channel: ChannelStatus

    @Environment(CameraStore.self) private var store
    @Environment(\.opensAlerts) private var opensAlerts
    @Environment(\.isInSheet) private var isInSheet
    @Environment(\.isInFullscreenWindow) private var isInFullscreenWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var pane: Pane
    /// The recording an alert is about, until `RecordingsView` has taken it.
    @State private var recordingTarget: Date?
    @State private var isFullscreen = false
    /// Also while fullscreen closes.
    @State private var isCovered = false
    @State private var showsControls = true
    @State private var controlsHeight: CGFloat = 0
    @State private var fade = ControlsFade()
    #if os(iOS)
    @State private var player: LiveVideoPlayer?
    @State private var pip: PiPObservable?
    #endif

    /// - Parameter recordingAt: Opens Recordings and plays the clip from
    ///   around this time. Read once, when the view is made.
    init(session: CameraSession, channel: ChannelStatus, recordingAt: Date? = nil) {
        self.session = session
        self.channel = channel
        _pane = State(initialValue: recordingAt == nil ? .live : .recordings)
        _recordingTarget = State(initialValue: recordingAt)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !picksInToolbar {
                panePicker.padding(.horizontal, 12).padding(.vertical, 8)
            }
            switch pane {
            case .live:
                live.navigationSubtitle(deviceName)
            case .recordings:
                RecordingsView(session: session, channel: channel, places: store.places, scrollTarget: recordingTarget)
                    // It has its own copy by now. Kept here, the alert would
                    // play again each time the user comes back to Recordings,
                    // and a second tap on it would change nothing.
                    .task(id: recordingTarget) {
                        guard recordingTarget != nil else { return }
                        recordingTarget = nil
                        if opensAlerts == .all {
                            _ = store.consumePendingRecordingScroll(
                                deviceID: session.entry.id, channel: channel.channel
                            )
                        }
                    }
            case .settings:
                if session.sample == nil {
                    ChannelSettingsView(session: session, channel: channel).navigationSubtitle(deviceName)
                } else {
                    DemoNotice("This camera is part of the demo, so it has no settings.")
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .navigationTitle(channel.title)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if picksInToolbar {
                ToolbarItem(placement: .principal) { panePicker }
            }
            if pane == .live { liveToolbar }
        }
        .fullscreenVideo(isPresented: $isFullscreen, isCovered: $isCovered) {
            FullscreenLiveView(session: session, channel: channel)
                .cameraListSaveAlert(for: store)
        }
        // Also when this camera was on screen already. The alert stays in the
        // store until `RecordingsView` has it, because the app may be about to
        // replace this screen with a new one for the same camera.
        .onChange(of: store.pendingRecordingScroll, initial: true) {
            guard opensAlerts == .all, let alert = store.pendingRecordingScroll,
                  alert.deviceID == session.entry.id, alert.channel == channel.channel else { return }
            isFullscreen = false
            recordingTarget = alert.at
            pane = .recordings
        }
        // A live alert for the camera that is chosen already.
        .onChange(of: store.liveAlertCount) {
            guard opensAlerts != .none, let chosen = store.selection, chosen.deviceID == session.entry.id,
                  // A device without a channel is a camera without a hub.
                  chosen.channel == nil || chosen.channel == channel.channel else { return }
            pane = .live
        }
        // Handoff carries the camera's id and channel, never its address.
        .reolensCameraActivity(
            cameraID: session.entry.id,
            cameraName: session.entry.displayName,
            channelID: channel.channel,
            isActive: session.sample == nil
        )
    }

    /// Not for Recordings, which has its own subtitle.
    private var deviceName: String { session.channels.count > 1 ? session.entry.displayName : "" }

    private var picksInToolbar: Bool {
        #if os(macOS)
        !isInSheet
        #else
        false
        #endif
    }

    private var panePicker: some View {
        Picker("Show", selection: $pane) {
            // Words, because VoiceOver reads the names of the symbols on the Mac.
            ForEach(Pane.allCases, id: \.self) { Text($0.rawValue) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    // MARK: - Live

    private var live: some View {
        GeometryReader { proxy in
            let isDualLens = session.isDualLens(channel: channel.channel)
            let fold = proxy.foldedScreen
            let isOver = fold == nil && Self.putsControlsOverVideo(
                in: proxy.size, isDualLens: isDualLens, hasNote: session.sample != nil)
            let size = Self.videoSize(
                in: fold?.video.size ?? proxy.size,
                controlsHeight: showsControls && !isOver && fold == nil ? controlsHeight : 0,
                isDualLens: isDualLens
            )
            // One structure for all three. A second one would make a new tile, which starts
            // its stream again.
            let layout = fold?.isBook == true
                ? AnyLayout(HStackLayout(alignment: .top, spacing: fold?.gap))
                : AnyLayout(VStackLayout(spacing: fold?.gap ?? Self.spacing))
            ScrollView {
                layout {
                    tile
                        .frame(width: size.width, height: size.height)
                        // On top of the tile's own tap, which wakes a battery camera.
                        .simultaneousGesture(TapGesture().onEnded { fade.tap() }, isEnabled: isOver && showsControls)
                        // For Voice Control and a keyboard, which can't tap the video.
                        .accessibilityActions {
                            if isOver, showsControls, !fade.isShown, !keepsControls { Button("Show Controls") { fade.show() } }
                        }
                        .overlay(alignment: .bottom) {
                            if isOver, showsControls, fade.isShown || keepsControls {
                                // Wider than a small picture, such as on an iPhone on its side.
                                controls(.overVideo(width: max(size.width, min(proxy.size.width - 2 * Self.spacing, 640))))
                                    .transition(.opacity)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: fade.isShown)
                        .onContinuousHover { phase in
                            if case .active = phase {
                                fade.hasPointer = true
                                fade.show()
                            } else {
                                fade.hasPointer = false
                            }
                        }
                        .frame(width: fold?.video.width, height: fold?.video.height)
                    if showsControls, !isOver {
                        controls(.belowVideo)
                            // As high as the text needs. Without this, a full half cuts it off.
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
                            .padding(fold == nil ? 0 : Self.spacing)
                            .frame(width: fold?.controls.width)
                            // Taller than its half with the largest text. Then the screen scrolls.
                            .frame(minHeight: fold?.controls.height, alignment: .top)
                            .transition(.opacity)
                    }
                }
                .padding(fold == nil ? Self.spacing : 0)
                // With the controls hidden, the video still stays off the bend.
                .frame(maxWidth: .infinity, alignment: fold == nil ? .center : .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background {
                if isOver, !reduceTransparency { VideoBackdrop(session: session, channel: channel.channel) }
            }
            .task(id: [isOver, showsControls, keepsControls, fade.isShown, fade.isInUse]) {
                guard isOver, showsControls, !keepsControls else { return }
                await fade.hideWhenUnused()
            }
        }
        .task(id: session.status == .connected) { await session.loadAbility() }
    }

    /// They can't find controls that have gone.
    private var keepsControls: Bool { voiceOver || switchControl }

    /// Below the video where it is too small for them, as on an upright iPhone.
    /// The round pad and its margins are 156 high.
    /// - Parameter hasNote: The demo has a line of text below them.
    static func putsControlsOverVideo(in space: CGSize, isDualLens: Bool, hasNote: Bool = false) -> Bool {
        space.width >= 480
            && videoSize(in: space, controlsHeight: 0, isDualLens: isDualLens).height >= (hasNote ? 204 : 156)
    }

    private static let spacing: CGFloat = 12

    /// The largest picture that leaves room for the controls. When that would
    /// be too small to watch, it takes the whole height, and the controls are a
    /// scroll away.
    static func videoSize(in space: CGSize, controlsHeight: CGFloat, isDualLens: Bool) -> CGSize {
        let ratio: CGFloat = isDualLens ? 32.0 / 9.0 : 16.0 / 9.0
        let full = max(0, space.height - 2 * spacing)
        let left = controlsHeight > 0 ? full - controlsHeight - spacing : full
        let width = max(0, space.width - 2 * spacing)
        let height = min(width / ratio, left >= 200 ? left : full)
        return CGSize(width: height * ratio, height: height)
    }

    private var tile: some View {
        LiveTile(
            session: session, channel: channel, stream: .main,
            // A hub drops one of two streams to the same camera.
            paused: isFullscreen || isCovered,
            onPlayerChanged: playerChanged
        )
        // The tile keeps its stream as long as it keeps its identity.
        .id(channel.channel)
        .zoomable()
        .clipShape(.rect(cornerRadius: 10))
    }

    private func controls(_ place: CameraControls.Place) -> some View {
        VStack(spacing: 8) {
            CameraControls(session: session, channel: channel.channel, place: place, fade: fade)
                .disabled(session.sample != nil)
                // They draw themselves, so nothing else shows that they are off.
                .opacity(session.sample == nil ? 1 : 0.5)
            if session.sample != nil { demoNote(isOverVideo: place != .belowVideo) }
        }
    }

    @ViewBuilder
    private func demoNote(isOverVideo: Bool) -> some View {
        let note = Text("Talk, pan and tilt need a real camera.").font(.footnote)
        if isOverVideo {
            note.padding(.horizontal, 12)
                .padding(.vertical, 6)
                .reolensCameraControl(isOverVideo: true, in: .capsule)
                .environment(\.colorScheme, .dark)
                .padding(.bottom, 8)
        } else {
            note.foregroundStyle(.secondary)
        }
    }

    private var rotation: Int {
        store.rotation(for: session.entry.id, channel: channel.channel, stream: .main)
    }

    // Default placement on purpose. A Mac sheet, which is how the grid opens a
    // camera, hides `.primaryAction` and `.secondaryAction`.
    @ToolbarContentBuilder
    private var liveToolbar: some ToolbarContent {
        if !isInFullscreenWindow {
            ToolbarItem {
                Button("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right") { isFullscreen = true }
                    .help("Show this camera feed fullscreen. Press Esc to exit.")
                    .keyboardShortcut("f", modifiers: [.command, .control])
            }
        }
        #if os(iOS)
        if let pip {
            ToolbarItem { PiPButton(pip: pip) }
        } else if player != nil {
            ToolbarItem {
                Button("Start Picture in Picture", systemImage: "pip.enter", action: startPiP)
            }
        }
        #endif
        ToolbarItem {
            Menu("More", systemImage: "ellipsis") {
                Button(showsControls ? "Hide Controls" : "Show Controls", systemImage: "slider.horizontal.3") {
                    fade.show()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsControls.toggle() }
                }
                Button("Rotate Video (\(rotation)°)", systemImage: "rotate.right") {
                    store.rotateClockwise(deviceID: session.entry.id, channel: channel.channel, stream: .main)
                }
            }
            .menuIndicator(.hidden)
            .help("Hide the controls or rotate the video.")
        }
    }

    // MARK: - Picture in Picture

    private func playerChanged(_ player: LiveVideoPlayer?) {
        #if os(iOS)
        self.player = player
        // The controller holds on to a video layer that has gone.
        if player == nil { pip = nil }
        #endif
    }

    #if os(iOS)
    /// Makes the controller on the first tap, never earlier. Made during a
    /// render, before its video layer is in a window, it froze the iPad.
    private func startPiP() {
        guard let player, let controller = LiveVideoPiP(player: player) else { return }
        let pip = PiPObservable(controller: controller)
        self.pip = pip
        Task {
            // It takes a moment to become possible, and until then `start()`
            // does nothing. After two seconds the button is there to try again.
            let deadline = Date.now.addingTimeInterval(2)
            while !pip.isPossible, Date.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if pip.isPossible { controller.start() }
        }
    }
    #endif
}

/// The camera's last picture, blurred, behind the video and under the bars.
///
/// A still and not the video. `backgroundExtensionEffect` draws copies of its
/// content, and a video layer can only be in one place.
private struct VideoBackdrop: View {
    let session: CameraSession
    let channel: Int

    var body: some View {
        Group {
            if let sample = session.sample {
                SampleStill(file: sample.still(channel))
            } else {
                CameraPreviewImage(
                    cameraID: session.entry.id, channel: channel, snapshotURL: nil, showsWhole: false,
                    takenAt: .constant(nil), saysWhenMissing: false)
            }
        }
        .blur(radius: 40, opaque: true)
        // The toolbar's text has to read on it, in light and dark.
        .overlay(.background.opacity(0.6))
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

public extension EnvironmentValues {
    /// Which alerts about its camera a camera screen opens when the user taps
    /// them. Two screens must not open the same one: they would search the
    /// camera or play its video at once, and it refuses the second.
    @Entry var opensAlerts = OpenedAlerts.all
}

public enum OpenedAlerts: Sendable {
    /// In a camera opened from the grid, which closes when the alert's camera
    /// is chosen, and in a camera in its own window.
    case none
    /// In a camera without a hub, where an alert with a recording opens a new screen.
    case live
    case all
}

extension EnvironmentValues {
    /// Whether this is in a Mac sheet, which has no toolbar on top.
    /// `isPresented` can't tell: it is also true in a camera's own window.
    @Entry var isInSheet = false
}

#if os(iOS)
/// Gets a finished `PiPObservable`. Made here, there was a new one for each
/// render, and all of them together froze the iPad.
private struct PiPButton: View {
    @ObservedObject var pip: PiPObservable

    var body: some View {
        Button(
            pip.isActive ? "Stop Picture in Picture" : "Start Picture in Picture",
            systemImage: pip.isActive ? "pip.exit" : "pip.enter"
        ) {
            pip.isActive ? pip.controller.stop() : pip.controller.start()
        }
        .disabled(!pip.isPossible)
    }
}

/// Lets SwiftUI follow `LiveVideoPiP`, which reports its state the older way.
@MainActor
final class PiPObservable: ObservableObject {
    let controller: LiveVideoPiP
    @Published var isActive = false
    @Published var isPossible = false

    private var observations: [NSKeyValueObservation] = []

    init(controller: LiveVideoPiP) {
        self.controller = controller
        observations = [
            controller.observe(\.isActive, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                Task { @MainActor [weak self] in self?.isActive = value }
            },
            controller.observe(\.isPossible, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                Task { @MainActor [weak self] in self?.isPossible = value }
            },
        ]
    }

    deinit {
        for observation in observations { observation.invalidate() }
    }
}
#endif
