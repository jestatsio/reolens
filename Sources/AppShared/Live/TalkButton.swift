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

    @Environment(\.scenePhase) private var scenePhase
    @State private var talk = TalkPress()
    /// Resets when the press ends, and also when a scroll, a call or a
    /// system prompt cuts it short. `onEnded` doesn't run then.
    @GestureState private var isPressed = false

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
            Image(systemName: talk.isTalking ? "mic.fill" : "mic")
                .font(.system(size: Self.diameter * 0.4, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(color, in: .circle)
                .shadow(color: color.opacity(0.4), radius: talk.isTalking ? 14 : 6, y: 3)
                .scaleEffect(talk.isTalking ? 1.06 : 1.0)
                .animation(.spring(response: 0.28, dampingFraction: 0.7), value: talk.isTalking)
                .contentShape(.circle)
                .help(talk.isTalking ? "Release to stop talking." : "Hold to talk through the camera.")
                // VoiceOver can't press and hold, so it turns talk on and off.
                .accessibilityLabel(talk.isHeld ? "Stop talking" : "Talk")
                .accessibilityValue(isConnecting ? "Connecting" : "")
                // After `help`, which would set the hint too.
                .accessibilityHint(talk.isHeld ? "Turns the microphone off." : "Turns the microphone on.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { talk.isHeld ? talk.release() : talk.press(start: start) }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isPressed) { _, isPressed, _ in isPressed = true }
                )

            Text(talk.isTalking ? "Talking…" : isConnecting ? "Connecting…" : "Hold to talk")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(talk.isTalking ? Color.red : .secondary)
                // The button says the same, in words that suit VoiceOver.
                .accessibilityHidden(true)

            if let error = talk.error {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .sensoryFeedback(trigger: talk.isTalking) { _, talking in
            .impact(weight: talking ? .medium : .light)
        }
        .onChange(of: isPressed) { _, isPressed in
            isPressed ? talk.press(start: start) : talk.release()
        }
        // Never leave the microphone on behind a closed screen, or when the
        // app is left. iPhone lets this app keep running for sound.
        .onDisappear { talk.release() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { talk.release() }
        }
    }

    private var isConnecting: Bool { talk.isHeld && !talk.isTalking }

    private var color: Color { talk.isTalking ? .red : .accentColor }

    /// Turns the microphone on, and returns what turns it off.
    private func start() async throws -> TalkPress.Stop {
        guard let client = session.baichuanClient else {
            throw TalkError(errorDescription: "Baichuan not connected yet")
        }
        #if os(iOS)
        do {
            try Self.setUpAudio()
        } catch {
            throw TalkError(errorDescription: "Audio session: \(error.localizedDescription)")
        }
        #endif
        let camera = BaichuanTalkbackSession(client: client, channelID: UInt8(channel))
        let stop: TalkPress.Stop = {
            await camera.stop()
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            #endif
        }
        do {
            try await camera.start()
        } catch {
            // Private: a network error can hold the camera's address.
            log.error("Talkback start failed: \(error.localizedDescription, privacy: .private)")
            await stop()
            throw error
        }
        return stop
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

private struct TalkError: LocalizedError {
    let errorDescription: String?
}

/// When talk starts and stops, apart from the view so it can be tested.
@MainActor
@Observable
final class TalkPress {
    typealias Start = @MainActor () async throws -> Stop
    typealias Stop = @MainActor () async -> Void

    private(set) var isHeld = false
    private(set) var isTalking = false
    private(set) var error: String?
    /// From connecting until the camera has answered the stop.
    private var isBusy = false
    private var start: Start?
    private var stop: Stop?

    func press(start: @escaping Start) {
        isHeld = true
        self.start = start
        if !isBusy { connect() }
    }

    func release() {
        isHeld = false
        if isTalking { disconnect() }
    }

    private func connect() {
        guard let start else { return }
        isBusy = true
        error = nil
        Task {
            do {
                stop = try await start()
                // Connecting takes seconds, and the user can let go meanwhile.
                if isHeld { isTalking = true } else { disconnect() }
            } catch {
                // Off until the next press, even if this one goes on.
                isHeld = false
                isBusy = false
                self.error = error.localizedDescription
            }
        }
    }

    private func disconnect() {
        isTalking = false
        Task {
            await stop?()
            stop = nil
            isBusy = false
            // Pressed again while the camera answered the stop.
            if isHeld { connect() }
        }
    }
}
