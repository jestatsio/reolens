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
    /// Failed too, but starting over sends the login again.
    case unanswered

    /// `details` is the camera's `connection`. Without a player, the camera's
    /// last answer to these details still holds.
    init(_ state: LivePlayerState?, details: Int? = nil, memory: TVLoginMemory = TVLoginMemory()) {
        switch state {
        case nil: self = memory.answer(for: details) ?? .connecting
        case .playing: self = .playing
        case let state? where state.isPasswordRefused: self = .refused
        case let state? where state.isLoginUnanswered: self = .unanswered
        case .failed: self = .failed
        default: self = .connecting
        }
    }

    /// Starts over 10 seconds after a failure. A login without an answer gets
    /// one more try, a minute later: a hub can be slow while it starts. A
    /// refused password gets none, because cameras lock an account after a few.
    @MainActor
    func startOver(
        inFront: Bool,
        triedAgain: Bool = false,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        _ restart: () -> Void
    ) async {
        let pause: Duration? = switch self {
        case .failed: .seconds(10)
        case .unanswered where !triedAgain: .seconds(60)
        default: nil
        }
        guard let pause, inFront, (try? await sleep(pause)) != nil, !Task.isCancelled else { return }
        restart()
    }
}

/// What a camera did with the login, for the starts that nobody asked for. It
/// outlives the player, which stops when the person leaves or iCloud reports
/// another account.
struct TVLoginMemory {
    /// New details start afresh.
    private var details: Int?
    /// `.refused` or `.unanswered`, if that was the last thing it did.
    private var answer: TVLiveStatus?
    /// The one more try of an unanswered login has begun. Holds until there is
    /// a picture, new details or a press of Try Again.
    private(set) var triedAgain = false

    func answer(for details: Int?) -> TVLiveStatus? {
        details == self.details ? answer : nil
    }

    /// Takes every change of the status.
    mutating func note(_ status: TVLiveStatus, details: Int?) {
        guard let details else { return }
        if details != self.details || status == .playing { self = TVLoginMemory(details: details) }
        switch status {
        case .refused, .unanswered: answer = status
        // The answer stays, so that leaving during the try doesn't earn a third.
        case .connecting where answer == .unanswered: triedAgain = true
        case .failed: answer = nil
        case .connecting, .playing: break
        }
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
    @State private var memory = TVLoginMemory()

    private var details: Int? { store.credential(for: tile.cameraID)?.connection }
    private var status: TVLiveStatus { TVLiveStatus(player?.state, details: details, memory: memory) }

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
            } else if status == .failed || status == .unanswered {
                // The text inside `.failed` is technical, so it isn't shown.
                problem(
                    "Can't reach this camera", icon: "video.slash",
                    "Check that the camera is on, and that this Apple TV is on the same network."
                )
            } else {
                if let player {
                    LiveVideoView(
                        player: player,
                        rotationDegrees: player.naturalSize.map(StreamKind.main.uprightTurn) ?? 0
                    )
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
                startUnlessResting()
            }
        }
        .onChange(of: details) {
            stop()
            startUnlessResting()
        }
        .onChange(of: status) { memory.note(status, details: details) }
        .onChange(of: status == .playing) { _, hasPicture in
            setIdleTimerDisabled(hasPicture)
        }
        .task(id: [starts, status, scenePhase] as [AnyHashable]) {
            await status.startOver(inFront: scenePhase == .active, triedAgain: memory.triedAgain) { restart() }
        }
    }

    private func problem(_ title: String, icon: String, _ text: String) -> some View {
        TVProblemView(title: title, icon: icon, text: text, button: "Try Again") {
            memory = TVLoginMemory()
            restart()
            // The password or address may have changed on the iPhone.
            Task { await store.load() }
        }
    }

    /// For starts without a press, and without a player.
    private func startUnlessResting() {
        if status == .connecting { restart() }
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
        newPlayer.keepsSnapshots = false
        newPlayer.start()
        player = newPlayer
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
