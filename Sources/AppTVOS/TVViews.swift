import CloudKit
import SwiftUI
import ReolinkAPI
import ReolinkStreaming

/// 0.7.0 — Apple TV "living-room viewer" UI. Live view only (no
/// recordings / PTZ / settings). Cross-platform SwiftUI so the library
/// also compiles under `swift build` for CI verification; the focus
/// engine drives navigation on the actual tvOS app.

/// Root: a focusable camera grid that pushes a fullscreen live view.
public struct TVRootView: View {
    @State private var store = TVCameraStore()
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        NavigationStack {
            TVCameraGridView(store: store)
                .navigationTitle("Reolens")
                .navigationDestination(for: TVTile.self) { tile in
                    TVLiveFullscreenView(tile: tile, store: store)
                }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged).map({ _ in }) {
                // Not awaited: a second change can't wait for slow cameras.
                Task { await store.accountChanged() }
            }
        }
        // Also while a picture is open. Control Center makes the app inactive,
        // and must not end this: a new start asks every camera again.
        .task(id: scenePhase == .background) {
            if scenePhase != .background { await store.keepLooking() }
        }
    }
}

struct TVCameraGridView: View {
    let store: TVCameraStore

    private let columns = [GridItem(.adaptive(minimum: 340), spacing: 48)]

    var body: some View {
        switch store.state {
        case .loading:
            ProgressView("Loading cameras…")
                .controlSize(.large)
        case .noAccount:
            problem(
                "Sign in to iCloud", icon: "person.crop.circle.badge.exclamationmark",
                "On this Apple TV, open Settings > Profiles and Accounts and sign in with the Apple Account you use on your iPhone."
            )
        case .unavailable:
            problem(
                "Can't reach iCloud", icon: "icloud.slash",
                "iCloud isn't available on this Apple TV right now. Try again in a few minutes."
            )
        case .restricted:
            // No setting to name: tvOS 27.3 lists nothing about iCloud under
            // Restrictions, and a device management profile can do it too.
            problem(
                "iCloud is restricted", icon: "icloud.slash",
                "This Apple TV doesn't let Reolens use iCloud."
            )
        case .nothingShared:
            problem(
                "No cameras yet", icon: "video.slash",
                "On your iPhone or Mac, open Reolens and go to Settings > iCloud & Passwords. Turn on Share camera passwords. Your cameras appear here within a minute."
            )
        case .failed:
            problem(
                "Can't reach iCloud", icon: "icloud.slash",
                "Check this Apple TV's internet connection."
            )
        case .ready:
            ScrollView {
                LazyVGrid(columns: columns, spacing: 48) {
                    ForEach(store.tiles) { tile in
                        NavigationLink(value: tile) {
                            TVCameraCard(name: tile.name)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(60)
            }
        }
    }

    private func problem(_ title: String, icon: String, _ text: String) -> some View {
        // Never disabled: the button would lose the remote's focus.
        TVProblemView(title: title, icon: icon, text: text, button: "Check Again") {
            Task { await store.checkAgain() }
        }
    }
}

/// Says what went wrong and what to do, with one button to try again.
struct TVProblemView: View {
    let title: String
    let icon: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(text)
        } actions: {
            Button(button, action: action)
                // VoiceOver starts here, not on the text above.
                .accessibilityHint("\(title). \(text)")
        }
    }
}

/// A camera tile. tvOS lacks per-camera snapshots (those live in each
/// device's local App Group, not iCloud), so the card is name + icon.
struct TVCameraCard: View {
    let name: String

    @Environment(\.isFocused) private var isFocused
    /// Room for two lines of the name at every text size.
    @ScaledMetric(relativeTo: .headline) private var nameHeight = 96

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "video.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(name)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .frame(height: 144 + nameHeight)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        // In light appearance the focused tile is white, like the others.
        .overlay {
            if isFocused { RoundedRectangle(cornerRadius: 24).strokeBorder(.primary, lineWidth: 6) }
        }
    }
}

/// What the live view shows for a player's state.
enum TVLiveStatus: Hashable {
    case connecting, playing, refused, failed

    /// `details` is the camera's `connection`, and `refused` the one a camera
    /// last refused. Without a player, a refused password stays refused.
    init(_ state: LivePlayerState?, details: Int? = nil, refused: Int? = nil) {
        switch state {
        case nil where refused != nil && refused == details: self = .refused
        case .playing: self = .playing
        case .failed(let text):
            // The player gives only a text, with the error of every address
            // it tried. So ask the errors for their own words.
            let refusals: [RTSPError] = [.authenticationFailed, .status(401)]
            self = refusals.contains { text.contains($0.description) } ? .refused : .failed
        default: self = .connecting
        }
    }

    /// Starts over 10 seconds after a failure. Never after a refused password:
    /// cameras lock an account after a few.
    @MainActor
    func startOver(
        inFront: Bool,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        _ restart: () -> Void
    ) async {
        guard self == .failed, inFront, (try? await sleep(.seconds(10))) != nil, !Task.isCancelled else { return }
        restart()
    }
}

/// Fullscreen live view. Builds an RTSP `LiveVideoPlayer` directly from
/// the shared camera and its password — no `CameraSession` needed.
struct TVLiveFullscreenView: View {
    let tile: TVTile
    let store: TVCameraStore

    @Environment(\.scenePhase) private var scenePhase
    @State private var player: LiveVideoPlayer?
    /// Goes up with every start, so each failure gets its own wait.
    @State private var starts = 0
    /// The details the camera refused. They outlive the player, which stops
    /// when the person leaves or iCloud reports another account.
    @State private var refused: Int?

    private var details: Int? { store.credential(for: tile.cameraID)?.connection }
    private var status: TVLiveStatus { TVLiveStatus(player?.state, details: details, refused: refused) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if details == nil {
                if store.state == .ready || store.state == .nothingShared {
                    ContentUnavailableView(
                        "This camera was removed", systemImage: "video.slash",
                        description: Text("Press Back to see your other cameras.")
                    )
                } else {
                    // The list itself is missing, and the grid says why.
                    TVCameraGridView(store: store)
                }
            } else if status == .refused {
                problem(
                    "The camera refuses the password", icon: "lock",
                    "Correct it in Reolens on your iPhone or Mac. The picture starts here by itself."
                )
            } else if status == .failed {
                // The text inside `.failed` is technical, so it isn't shown.
                problem(
                    "Can't reach this camera", icon: "video.slash",
                    "Check that the camera is on, and that this Apple TV is on the same network."
                )
            } else {
                if let player {
                    LiveVideoView(player: player)
                        .ignoresSafeArea()
                        .accessibilityElement()
                        .accessibilityLabel(tile.name)
                        .accessibilityHidden(status != .playing)
                }
                if status != .playing {
                    ProgressView("Connecting…")
                        .controlSize(.large)
                }
            }
        }
        // Not `.navigationTitle`: tvOS draws that in gray, or in black in
        // light appearance, and this background is always black.
        .overlay(alignment: .top) {
            if status != .playing {
                Text(tile.name)
                    .font(.title2.bold())
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        // The background is always black, so the text has to be light.
        .environment(\.colorScheme, .dark)
        .onAppear { restart() }
        .onDisappear {
            stop()
            setIdleTimerDisabled(false)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                stop()
            } else if phase == .active, player == nil {
                startUnlessRefused()
            }
        }
        .onChange(of: details) {
            stop()
            startUnlessRefused()
        }
        .onChange(of: status) {
            if status == .refused { refused = details }
        }
        // The player says "playing" before it has a picture.
        .onChange(of: status == .playing && player?.naturalSize != nil) { _, hasPicture in
            setIdleTimerDisabled(hasPicture)
        }
        .task(id: [starts, status, scenePhase] as [AnyHashable]) {
            await status.startOver(inFront: scenePhase == .active) { restart() }
        }
    }

    private func problem(_ title: String, icon: String, _ text: String) -> some View {
        TVProblemView(title: title, icon: icon, text: text, button: "Try Again") {
            restart()
            // The password or address may have changed on the iPhone.
            Task { await store.load() }
        }
    }

    /// For starts without a press.
    private func startUnlessRefused() {
        if status != .refused { restart() }
    }

    /// Starts over with the camera's current address and password.
    private func restart() {
        stop()
        guard scenePhase != .background,
              let credential = store.credential(for: tile.cameraID),
              let camera = credential.camera
        else { return }
        let creds = CameraCredentials(
            host: camera.host,
            port: camera.port,
            username: camera.username,
            password: credential.password,
            useHTTPS: camera.useHTTPS
        )
        // Fullscreen single view → main stream (AGENTS.md §10: sub in
        // grids, main when expanded). candidatesForLive falls back to
        // ext/sub if main doesn't respond.
        let urls = StreamURLs(credentials: creds).candidatesForLive(
            channel: tile.channel,
            stream: .main,
            preferredCodec: camera.preferredCodec
        )
        let newPlayer = LiveVideoPlayer(urls: urls, username: camera.username, password: credential.password)
        // The whole picture, also of a doorbell or a camera with two lenses.
        newPlayer.displayLayer.videoGravity = .resizeAspect
        newPlayer.start()
        player = newPlayer
        refused = nil
        starts += 1
    }

    private func stop() {
        player?.stop()
        player = nil
    }

    /// Keep the screensaver from interrupting a live stream. Our custom
    /// `AVSampleBufferDisplayLayer` doesn't auto-suppress idle the way
    /// `AVPlayerViewController` does. tvOS only — no idle timer on macOS.
    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if os(tvOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }
}

#if os(tvOS)
import UIKit
#endif
