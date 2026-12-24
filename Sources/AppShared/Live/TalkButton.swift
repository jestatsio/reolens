import SwiftUI
import AVFoundation
import OSLog
import ReolinkBaichuan

private let log = Logger(subsystem: "com.reolens.app", category: "talk")

/// Hold to talk through the camera's speaker.
///
/// Platform differences: iPhone and iPad need the phone's audio set up for
/// recording first, which the Mac has no equivalent of, and their button is
/// larger, for a thumb. The vibration needs no check: a Mac ignores it.
public struct TalkButton: View {
    private let session: CameraSession
    private let channel: Int

    @State private var talk: BaichuanTalkbackSession?
    @State private var isTalking = false
    /// Connecting takes a few seconds, and the user can let go meanwhile.
    @State private var isHeld = false
    @State private var error: String?

    #if os(macOS)
    private static let diameter: CGFloat = 56
    #else
    private static let diameter: CGFloat = 88
    #endif

    public init(session: CameraSession, channel: Int) {
        self.session = session
        self.channel = channel
    }

    public var body: some View {
        VStack(spacing: 8) {
            Image(systemName: isTalking ? "mic.fill" : "mic")
                .font(.system(size: Self.diameter * 0.4, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(color, in: .circle)
                .shadow(color: color.opacity(0.4), radius: isTalking ? 14 : 6, y: 3)
                .scaleEffect(isTalking ? 1.06 : 1.0)
                .animation(.spring(response: 0.28, dampingFraction: 0.7), value: isTalking)
                .contentShape(.circle)
                .help(isTalking ? "Release to stop talking." : "Hold to talk through the camera.")
                .accessibilityLabel(isTalking ? "Stop talking" : "Talk")
                .accessibilityAddTraits(.isButton)
                // VoiceOver can't press and hold, so it turns talk on and off.
                .accessibilityAction { talk == nil ? press() : release() }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in press() }
                        .onEnded { _ in release() }
                )

            Text(isTalking ? "Talking…" : "Hold to talk")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isTalking ? Color.red : .secondary)

            if let error {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .sensoryFeedback(trigger: isTalking) { _, talking in
            .impact(weight: talking ? .medium : .light)
        }
        // Never leave the microphone on behind a closed screen.
        .onDisappear { release() }
    }

    private var color: Color { isTalking ? .red : .accentColor }

    private func press() {
        isHeld = true
        Task { await start() }
    }

    private func release() {
        isHeld = false
        if isTalking { Task { await stop() } }
    }

    private func start() async {
        guard talk == nil else { return }
        guard let client = session.baichuanClient else {
            error = "Baichuan not connected yet"
            return
        }
        #if os(iOS)
        do {
            try Self.setUpAudio()
        } catch {
            self.error = "Audio session: \(error.localizedDescription)"
            return
        }
        #endif
        let talkSession = BaichuanTalkbackSession(client: client, channelID: UInt8(channel))
        talk = talkSession
        do {
            try await talkSession.start()
            // The microphone is on from here.
            guard isHeld else { return await stop() }
            isTalking = true
            error = nil
        } catch {
            // Private: a network error can hold the camera's address.
            log.error("Talkback start failed: \(error.localizedDescription, privacy: .private)")
            self.error = error.localizedDescription
            await stop()
        }
    }

    private func stop() async {
        isTalking = false
        await talk?.stop()
        talk = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    #if os(iOS)
    /// Record and play at once, cancel echo, allow Bluetooth headsets and
    /// turn other audio down.
    private static func setUpAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.allowBluetoothHFP, .duckOthers, .defaultToSpeaker]
        )
        try audio.setActive(true, options: [])
    }
    #endif
}
