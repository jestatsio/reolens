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
        // Keep looking while there are no cameras, so they appear by
        // themselves after sharing is turned on.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await store.load()
            while (try? await Task.sleep(for: .seconds(10))) != nil {
                if store.state != .ready { await store.load() }
            }
        }
    }
}

struct TVCameraGridView: View {
    let store: TVCameraStore

    /// Only for a check the user started. The 10 second repeat must not take
    /// the remote's focus from the only button.
    @State private var isChecking = false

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
            problem(
                "Can't reach iCloud", icon: "icloud.slash",
                "iCloud is restricted on this Apple TV. Check Settings > Profiles and Accounts."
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
        TVProblemView(title: title, icon: icon, text: text, button: "Check Again") {
            isChecking = true
            Task {
                await store.load()
                isChecking = false
            }
        }
        .disabled(isChecking)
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
        }
    }
}

/// A camera tile. tvOS lacks per-camera snapshots (those live in each
/// device's local App Group, not iCloud), so the card is name + icon.
struct TVCameraCard: View {
    let name: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "video.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(name)
                .font(.headline)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
    }
}

/// Fullscreen live view. Builds an RTSP `LiveVideoPlayer` directly from
/// the shared camera and its password — no `CameraSession` needed.
struct TVLiveFullscreenView: View {
    let tile: TVTile
    let store: TVCameraStore

    @Environment(\.scenePhase) private var scenePhase
    @State private var player: LiveVideoPlayer?

    var body: some View {
        let credential = store.credential(for: tile.cameraID)
        ZStack {
            Color.black.ignoresSafeArea()
            if credential == nil {
                if store.state == .ready || store.state == .nothingShared {
                    ContentUnavailableView("This camera was removed", systemImage: "video.slash")
                } else {
                    // The list itself is missing, and the grid says why.
                    TVCameraGridView(store: store)
                }
            } else if case .failed = player?.state {
                // The text inside `.failed` lists addresses, so it isn't shown.
                TVProblemView(
                    title: "Can't reach this camera", icon: "video.slash",
                    text: "Check that the camera is on, and that this Apple TV is on the same network.",
                    button: "Try Again"
                ) {
                    restart()
                    // The password or address may have changed on the iPhone.
                    Task { await store.load() }
                }
            } else {
                if let player {
                    LiveVideoView(player: player)
                        .ignoresSafeArea()
                }
                if player?.state != .playing {
                    ProgressView("Connecting…")
                        .controlSize(.large)
                }
            }
        }
        // The background is always black, so the text has to be light.
        .environment(\.colorScheme, .dark)
        .navigationTitle(tile.name)
        .onAppear { restart() }
        .onDisappear {
            stop()
            setIdleTimerDisabled(false)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                stop()
            } else if phase == .active, player == nil {
                restart()
            }
        }
        .onChange(of: credential) { restart() }
        .onChange(of: player?.state == .playing) { _, isPlaying in
            setIdleTimerDisabled(isPlaying)
        }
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
        newPlayer.start()
        player = newPlayer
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
