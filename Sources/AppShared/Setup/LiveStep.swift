import ReolinkAPI
import ReolinkStreaming
import SwiftUI

/// Shows the camera's video, as the proof that everything works.
struct LiveStep: View {
    let id: CameraEntry.ID

    @Environment(AppHome.self) private var home
    @Environment(CameraStore.self) private var store
    @State private var player: LiveVideoPlayer?
    @State private var enteringPassword: CameraEntry?
    @State private var changingAddress: CameraEntry?

    private var entry: CameraEntry? { store.cameras.first { $0.id == id } }

    var body: some View {
        let session = store.session(for: id)
        let proof = proof(session)
        SetupPage(
            "Live Video",
            text: "The last check: a picture from your camera.",
            next: SetupButton(title: "Continue", isEnabled: proof == .live || proof == .nothingOnline, action: goOn),
            skip: SetupButton(title: "Skip", action: goOn)
        ) {
            if let session, session.status == .connected, let channel = Self.channel(of: session) {
                Section {
                    LiveTile(session: session, channel: channel, stream: .sub, onPlayerChanged: { player = $0 })
                        .id(channel.channel)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .listRowInsets(EdgeInsets())
                }
            }
            Section {
                state(proof, session: session)
            }
        }
        // Try Again and a new password make a new session.
        .task(id: session.map(ObjectIdentifier.init)) { await session?.connect() }
        .sheet(item: $enteringPassword) { EnterPasswordSheet(entry: $0) }
        .sheet(item: $changingAddress) { ChangeAddressSheet(entry: $0) }
        .onChange(of: proof) {
            guard let text = announcement(proof, session: session) else { return }
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private func goOn() { home.goOn(from: .live(id), home.facts()) }

    private func proof(_ session: CameraSession?) -> SignInProof {
        .of(
            session?.status ?? .disconnected,
            // A hub without paired cameras counts as online itself, but shows nothing.
            online: session.flatMap(Self.channel(of:)) == nil ? 0 : store.reach(of: id).onlineCount,
            // Set once a picture is on screen, and gone when the video drops.
            isPlaying: player?.state == .playing)
    }

    /// The first that is online. One on a battery only if there is no other, because
    /// it has to wake up.
    private static func channel(of session: CameraSession) -> ChannelStatus? {
        // Without a hub, the one place is the camera, even without a name.
        let all = session.channels.count == 1 ? session.channels : session.liveChannels
        let online = all.filter { $0.isOnline || $0.isAsleep }
        return online.first { !session.isBatteryPoweredOrAsleep(channel: $0.channel) } ?? online.first
    }

    private func name(_ session: CameraSession?) -> String {
        if let session, let channel = Self.channel(of: session) { return channel.title }
        return entry?.displayName ?? "The camera"
    }

    private func reason(_ message: String, session: CameraSession?) -> String {
        // It says what to do, where the status only says what happened.
        if case .failed(let reason)? = session?.connectionStage { reason } else { message }
    }

    @ViewBuilder
    private func state(_ proof: SignInProof, session: CameraSession?) -> some View {
        switch proof {
        case .connecting:
            if let entry, session == nil {
                Text("\(entry.displayName) needs a password.")
                Button("Enter Password…") { enteringPassword = entry }
            } else {
                waiting("Signing in…")
            }
        case .waitingForVideo:
            waiting("Signed in. Waiting for video…")
            if let session, let channel = Self.channel(of: session), session.isBatteryPoweredOrAsleep(channel: channel.channel) {
                Text("Waking the camera can take a few seconds.").foregroundStyle(.secondary)
            }
        case .live:
            Label("\(name(session)) is live.", systemImage: "checkmark.circle.fill")
        case .nothingOnline:
            Text(Self.nothingOnline)
            tryAgain
        case .failed(let message):
            Label(reason(message, session: session), systemImage: "exclamationmark.triangle.fill")
            tryAgain
            Button("Update Password…") { enteringPassword = entry }
            Button("Change Address…") { changingAddress = entry }
        }
    }

    private static let nothingOnline =
        "Reolens signed in, but no camera is online on this hub. You can go on and check it later."

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(text)
        }
    }

    private var tryAgain: some View {
        Button("Try Again") { store.reconnect(id) }
    }

    /// What VoiceOver says when nobody touched anything.
    private func announcement(_ proof: SignInProof, session: CameraSession?) -> String? {
        switch proof {
        case .connecting, .waitingForVideo: nil
        case .live: "\(name(session)) is live."
        case .nothingOnline: Self.nothingOnline
        case .failed(let message): reason(message, session: session)
        }
    }
}
