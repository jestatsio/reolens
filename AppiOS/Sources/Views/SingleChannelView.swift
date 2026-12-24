import SwiftUI
import ReolinkAPI
import ReolinkStreaming
import AppShared

/// Full-screen single-channel view. Two tabs mirror the macOS app's
/// per-channel detail: Live and Recordings.
///
/// The Live tab supports:
/// - **Pinch-to-zoom + drag-to-pan** for digital zoom on still frames.
///   Double-tap to reset. Purely visual; for optical PTZ on supported
///   cameras, the PTZ control panel below is the right surface.
/// - **Toggleable PTZ / Talkback panel** — power users keep them
///   visible; most users with fixed cameras can hide them to give the
///   live tile more breathing room. Toggle from the toolbar.
/// - **Picture-in-Picture** (iOS 15+) so the user can keep an eye on a
///   camera while using another app. PiP routes through
///   `LiveVideoPiP` against the player's existing
///   `AVSampleBufferDisplayLayer` — same layer the inline view uses,
///   so entering PiP is a smooth handoff with no extra decode.
/// - **Fullscreen** — covers the entire screen with the camera feed,
///   no chrome. Pinch-zoom and pan work in fullscreen too. The inline
///   tile is paused while fullscreen is open so the hub only has one
///   active RTSP session per channel (Reolink hubs cap concurrent
///   sessions and silently drop one when both are running).
struct SingleChannelView: View {
    let session: CameraSession
    let channel: ChannelStatus

    /// The most recent `LiveVideoPlayer` produced by the inline tile.
    /// We hold a reference so the PiP button can construct an
    /// `AVPictureInPictureController` against its display layer on
    /// demand — but we do NOT construct one eagerly. Constructing
    /// PiP against an `AVSampleBufferDisplayLayer` during a SwiftUI
    /// render pass (before the layer is in a window) hangs the main
    /// thread on iPad. Lazy construction sidesteps the issue entirely.
    @State private var currentPlayer: LiveVideoPlayer?
    @State private var pipController: LiveVideoPiP?
    @State private var pipObservable: PiPObservable?
    @State private var controlsVisible: Bool = true
    @State private var showingFullscreen: Bool = false
    @State private var selectedTab: Int = 0
    @State private var pendingRecordingScroll: Date?
    @Environment(CameraStore.self) private var store

    var body: some View {
        TabView(selection: $selectedTab) {
            LiveTab(
                session: session,
                channel: channel,
                onPlayerChanged: { newPlayer in
                    currentPlayer = newPlayer
                    // If the player went away, discard the PiP
                    // controller and observable so we don't hold a
                    // dangling reference to a destroyed display layer.
                    if newPlayer == nil {
                        pipController = nil
                        pipObservable = nil
                    }
                },
                controlsVisible: $controlsVisible,
                pausedForFullscreen: showingFullscreen
            )
            .tabItem { Label("Live", systemImage: "play.rectangle.fill") }
            .tag(0)
            RecordingsView(
                session: session,
                channel: channel,
                scrollTarget: pendingRecordingScroll
            )
            .tabItem { Label("Recordings", systemImage: "clock.arrow.circlepath") }
            .tag(1)
            ChannelSettingsView(session: session, channel: channel)
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(2)
        }
        // Recording-aged notification taps land here pre-routed by
        // the shell's selection-handler; flip to the Recordings tab
        // and pass the timestamp down so the inner RecordingsView
        // auto-plays the clip.
        .onAppear { consumeRecordingScrollIfAny() }
        .onChange(of: channel.channel) { _, _ in
            consumeRecordingScrollIfAny()
        }
        // Back in Recordings later, the alert must not play again.
        .onChange(of: selectedTab) { _, tab in
            if tab != 1 { pendingRecordingScroll = nil }
        }
        .navigationTitle(channel.name ?? "Channel \(channel.channel + 1)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingFullscreen = true
                } label: {
                    Label("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel("Fullscreen")

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        controlsVisible.toggle()
                    }
                } label: {
                    Label(
                        controlsVisible ? "Hide Controls" : "Show Controls",
                        systemImage: "slider.horizontal.3"
                    )
                    .symbolVariant(controlsVisible ? .fill : .none)
                }
                .accessibilityLabel(controlsVisible ? "Hide controls" : "Show controls")

                pipToolbar
            }
        }
        .fullscreenVideo(isPresented: $showingFullscreen) {
            FullscreenLiveView(session: session, channel: channel)
                .cameraListSaveAlert(for: store)
        }
        // Continuity / Handoff so the user can pick this camera up
        // on the Mac (or another iPhone/iPad). Only the UUID and
        // channel travel — no hostnames or credentials per AGENTS.md
        // §11.
        .reolensCameraActivity(
            cameraID: session.entry.id,
            cameraName: session.entry.displayName,
            channelID: channel.channel
        )
    }

    /// If a notification tap has stashed a recording target for this
    /// channel, flip to the Recordings tab and propagate the
    /// timestamp into the inner `RecordingsView`.
    private func consumeRecordingScrollIfAny() {
        // Nil too, so an alert that was already handled doesn't stay around.
        pendingRecordingScroll = store.consumePendingRecordingScroll(
            deviceID: session.entry.id,
            channel: channel.channel
        )
        if pendingRecordingScroll != nil { selectedTab = 1 }
    }


    /// Lazily-constructed PiP toolbar. While no controller exists, the
    /// button is a plain "Start Picture-in-Picture" that constructs
    /// the controller on first tap. After that, hands off to
    /// `PiPToolbarButton` which observes the controller's state.
    @ViewBuilder
    private var pipToolbar: some View {
        if let observable = pipObservable {
            PiPToolbarButton(observable: observable)
        } else if currentPlayer != nil {
            Button {
                startPiPLazily()
            } label: {
                Label("Start Picture-in-Picture", systemImage: "pip.enter")
            }
            .accessibilityLabel("Start Picture-in-Picture")
        }
    }

    private func startPiPLazily() {
        guard let player = currentPlayer else { return }
        guard let controller = LiveVideoPiP(player: player) else { return }
        let observable = PiPObservable(controller: controller)
        pipController = controller
        pipObservable = observable
        // `isPictureInPicturePossible` flips to true asynchronously
        // shortly after construction — the system needs a moment to
        // verify the display layer is windowed, has decoded frames,
        // and that screen recording / other PiP isn't already running.
        // Calling `start()` while still false is a silent no-op, so
        // poll for up to 2 seconds before giving up.
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(2.0)
            while !observable.isPossible && Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if observable.isPossible {
                controller.start()
            } else {
                // PiP genuinely isn't available right now (screen
                // recording in progress, another PiP active, etc.).
                // The toolbar button remains visible so the user can
                // try again — it'll observe `isPossible` flipping via
                // KVO once whatever's blocking finishes.
            }
        }
    }
}

/// Toolbar button that toggles Picture-in-Picture. Greyed out until the
/// system signals that PiP is possible (display layer attached to a
/// window, screen recording not in progress, etc.).
///
/// Receives an *already-constructed* `PiPObservable` from the parent
/// view — does NOT build its own in `init`. Building one here per
/// re-render leaked KVO observers on the underlying controller
/// (multiplied by every pinch-zoom or toolbar update), saturating the
/// main actor with queued notification dispatches and freezing the
/// app on iPad after a few interactions.
private struct PiPToolbarButton: View {
    @ObservedObject var observable: PiPObservable

    var body: some View {
        Button {
            if observable.isActive {
                observable.controller.stop()
            } else {
                observable.controller.start()
            }
        } label: {
            Label(
                observable.isActive ? "Stop Picture-in-Picture" : "Start Picture-in-Picture",
                systemImage: observable.isActive
                    ? "pip.exit"
                    : "pip.enter"
            )
        }
        .disabled(!observable.isPossible)
        .accessibilityLabel(observable.isActive ? "Stop Picture-in-Picture" : "Start Picture-in-Picture")
    }
}

/// Bridges `LiveVideoPiP`'s KVO-tracked `isActive` / `isPossible` into
/// SwiftUI's ObservableObject world so the button updates without
/// requiring the @Observable macro on a class that needs to inherit
/// from NSObject for KVO.
@MainActor
final class PiPObservable: ObservableObject {
    let controller: LiveVideoPiP
    @Published var isActive: Bool = false
    @Published var isPossible: Bool = false

    private var observations: [NSKeyValueObservation] = []

    init(controller: LiveVideoPiP) {
        self.controller = controller
        self.isActive = controller.isActive
        self.isPossible = controller.isPossible
        observations.append(
            controller.observe(\.isActive, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                Task { @MainActor [weak self] in
                    self?.isActive = value
                }
            }
        )
        observations.append(
            controller.observe(\.isPossible, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                Task { @MainActor [weak self] in
                    self?.isPossible = value
                }
            }
        )
    }

    deinit {
        for obs in observations { obs.invalidate() }
    }
}

/// "Live" tab: the main-stream tile + optional PTZ / Talkback panel.
/// Pulled into its own struct so the parent TabView gets a clean child.
private struct LiveTab: View {
    let session: CameraSession
    let channel: ChannelStatus
    /// Bubbled up to `SingleChannelView` so the parent can manage the
    /// `LiveVideoPiP` controller lifecycle in one place.
    let onPlayerChanged: (LiveVideoPlayer?) -> Void
    @Binding var controlsVisible: Bool
    /// True when `FullscreenLiveView` is presented over this view, so
    /// the inline tile pauses its RTSP session. Reolink hubs cap
    /// concurrent sessions and silently drop one if both run.
    let pausedForFullscreen: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                zoomableTile

                if controlsVisible {
                    PTZControls(session: session, channel: channel.channel)
                        .transition(.move(edge: .bottom).combined(with: .opacity))

                    TalkButton(
                        session: session,
                        channel: channel.channel
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
        }
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private var zoomableTile: some View {
        LiveTile(
            session: session,
            channel: channel,
            stream: .main,
            paused: pausedForFullscreen,
            onPlayerChanged: onPlayerChanged
        )
        .aspectRatio(channel.isDualLens ? 32.0 / 9.0 : 16.0 / 9.0, contentMode: .fit)
        .zoomable()
        .clipShape(.rect(cornerRadius: 10))
        .accessibilityHint("Pinch to zoom, drag to pan, double-tap to reset.")
    }
}
