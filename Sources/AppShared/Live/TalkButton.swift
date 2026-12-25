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
struct TalkButton: View {
    let session: CameraSession
    let channel: Int
    var hasLabel = true
    var isOverVideo = false
    /// Called with true when talk starts to connect, and with false when it is over.
    var onUse: (Bool) -> Void = { _ in }

    @Environment(\.scenePhase) private var scenePhase
    @State private var talk = TalkPress()
    /// Resets when the press ends, and also when a scroll, a call or a
    /// system prompt cuts it short. `onEnded` doesn't run then.
    @GestureState private var isPressed = false

    #if os(macOS)
    private static let height: CGFloat = 36
    #else
    private static let height: CGFloat = 44
    #endif

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: talk.isTalking ? "mic.fill" : "mic")
                if hasLabel {
                    ZStack {
                        // As wide as the longest, so the button doesn't change under the finger.
                        ForEach(Self.labels, id: \.self) { Text($0).hidden() }
                        Text(label)
                    }
                    .multilineTextAlignment(.center)
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, hasLabel ? 18 : 0)
            .frame(minWidth: 52, minHeight: Self.height)
            .modifier(Fill(color: talk.isTalking ? .red : .accentColor, isGlass: isOverVideo))
            .contentShape(.capsule)
            .help(talk.isTalking ? "Release to stop talking." : "Hold to talk through the camera.")
            .accessibilityElement()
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
            .overlay(alignment: .topLeading) {
                // Above the button, where it doesn't push the other controls away.
                // The stack is always there, because a guide inside `if` is ignored.
                VStack {
                    if isOverVideo, let error = talk.error {
                        Text(error)
                            .font(.caption)
                            .frame(width: 240, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            // Small text needs it darker than the symbols do.
                            .background(.black.opacity(0.4), in: .rect(cornerRadius: 12))
                            .reolensCameraControl(isOverVideo: true, in: .rect(cornerRadius: 12))
                    }
                }
                .alignmentGuide(.top) { $0[.bottom] + 8 }
            }

            if !isOverVideo, let error = talk.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .sensoryFeedback(trigger: talk.isTalking) { _, talking in
            .impact(weight: talking ? .medium : .light)
        }
        .onChange(of: isPressed) { _, isPressed in
            isPressed ? talk.press(start: start) : talk.release()
        }
        // Never leave the microphone on behind a closed screen, or when the
        // app is left. iPhone lets this app keep running for sound.
        .onDisappear {
            talk.release()
            onUse(false)
        }
        .onChange(of: talk.isHeld || talk.isTalking) { _, isUsed in onUse(isUsed) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { talk.release() }
        }
    }

    /// Glass like the other controls over the video, and a plain fill below it.
    /// Tinted glass would turn gray in a Mac window that isn't active.
    private struct Fill: ViewModifier {
        let color: Color
        let isGlass: Bool

        func body(content: Content) -> some View {
            if isGlass {
                content.glassEffect(.clear.interactive(), in: .capsule)
                    // The glass makes the color lighter, and the label is white.
                    .background(color.mix(with: .black, by: 0.3), in: .capsule)
            } else {
                content.background(color, in: .capsule)
            }
        }
    }

    private var isConnecting: Bool { talk.isHeld && !talk.isTalking }

    private static let labels = ["Hold to Talk", "Connecting…", "Talking…"]
    private var label: String { talk.isTalking ? Self.labels[2] : isConnecting ? Self.labels[1] : Self.labels[0] }

    /// Turns the microphone on, and returns what turns it off.
    private func start() async throws -> TalkPress.Stop {
        guard let client = session.baichuanClient else {
            throw BaichuanError.notLoggedIn
        }
        #if os(iOS)
        try Self.setUpAudio()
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
                // Private: a network error can hold the camera's address.
                log.error("Talkback start failed: \(error.localizedDescription, privacy: .private)")
                self.error = "Couldn't start talking. Try again in a moment."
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
