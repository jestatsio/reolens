import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A clip that waits for its window. The same clip again is another one, or SwiftUI wouldn't
/// see it when the first was taken just before.
struct ClipForWindow: Equatable {
    let id = UUID()
    let recording: PlayableRecording
}

extension View {
    #if os(macOS)
    /// Opens every clip in a window of its own.
    func clipWindows(_ actions: RecordingActions) -> some View {
        modifier(ClipWindowOpener(actions: actions))
    }
    #else
    /// Opens a clip over everything, because one window is what a person has in front of them.
    /// - Parameters:
    ///   - neighbors: The clips on the screen, in their order.
    ///   - handlers: What they can do. Opening one shows it in place of this clip.
    func clipPlayer(
        _ recording: Binding<PlayableRecording?>, neighbors: [RecordingItem] = [], handlers: RecordingHandlers? = nil
    ) -> some View {
        modifier(ClipPresenter(recording: recording, neighbors: neighbors, handlers: handlers))
    }
    #endif
}

#if os(macOS)
private struct ClipWindowOpener: ViewModifier {
    let actions: RecordingActions
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onChange(of: actions.forWindows, initial: true) {
            for clip in actions.takeForWindows() { openWindow(value: ClipWindows.shared.open(clip)) }
        }
    }
}
#else
private struct ClipPresenter: ViewModifier {
    @Binding var recording: PlayableRecording?
    let neighbors: [RecordingItem]
    let handlers: RecordingHandlers?
    /// Stays while the cover slides away.
    @State private var last: PlayableRecording?

    func body(content: Content) -> some View {
        content
            .onChange(of: recording, initial: true) { _, clip in
                if let clip { last = clip }
            }
            // Not by item: the strip would close the cover to open the next clip.
            .fullScreenCover(isPresented: Binding { recording != nil } set: { if !$0 { recording = nil } }) {
                NavigationStack {
                    if let clip = recording ?? last {
                        ClipView(recording: clip, neighbors: neighbors, handlers: handlers)
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("Back", systemImage: "chevron.backward") { recording = nil }
                                        .keyboardShortcut(.cancelAction)
                                }
                            }
                    }
                }
            }
    }
}
#endif

// MARK: - Windows

/// The clips that have a window on the Mac. A window is known to the system only by an ID
/// that says nothing, because macOS saves it to disk.
@MainActor
@Observable
final class ClipWindows {
    static let shared = ClipWindows()

    /// A quality that was asked for while the clip had a window already.
    struct Choice: Equatable {
        /// Goes up, so that the same quality can be asked for again.
        let number: Int
        let recording: PlayableRecording
    }

    /// A clip has another ID in Bookmarks Only than on its day, but one window.
    private struct Clip: Hashable {
        let camera: UUID, channel: Int, file: String?
        /// Only for a clip whose file isn't known.
        let id: PlayableRecording.ID?

        init(_ recording: PlayableRecording) {
            camera = recording.cameraID
            channel = recording.channel
            file = recording.highName
            id = file == nil ? recording.id : nil
        }
    }

    private var choices: [String: Choice] = [:]
    @ObservationIgnored private var ids: [Clip: String] = [:]
    @ObservationIgnored private var recordings: [String: PlayableRecording] = [:]

    /// The same scene for the same clip, so that its window comes to the front.
    func open(_ recording: PlayableRecording) -> ReolensScene {
        var recording = recording
        let clip = Clip(recording), known = ids[clip], id = known ?? UUID().uuidString
        ids[clip] = id
        if let open = recordings[id] {
            // The window is still at its own search.
            recording.lateLow?.cancel()
            recording.lateLow = open.lateLow
        }
        if known != nil, recording.isQualityChosen {
            choices[id] = Choice(number: (choices[id]?.number ?? 0) + 1, recording: recording)
        }
        recordings[id] = recording
        return .clip(id: id)
    }

    /// Nil once the window was closed, and for one from before the app was last opened.
    func recording(for id: String) -> PlayableRecording? { recordings[id] }

    func choice(for id: String) -> Choice? { choices[id] }

    func close(_ id: String) {
        guard let recording = recordings.removeValue(forKey: id) else { return }
        ids[Clip(recording)] = nil
        choices[id] = nil
    }
}

/// What the window of a `ReolensScene.clip` shows.
public struct ClipWindow: View {
    private let id: String
    /// Kept here, so that the view stays whole while its window closes.
    @State private var recording: PlayableRecording?
    @Environment(\.dismiss) private var dismiss

    public init(id: String) {
        self.id = id
        self._recording = State(wrappedValue: ClipWindows.shared.recording(for: id))
    }

    public var body: some View {
        content
            #if os(macOS)
            .background(ClipWindowSetup(isKnown: recording != nil))
            #endif
            .onDisappear { ClipWindows.shared.close(id) }
    }

    @ViewBuilder
    private var content: some View {
        if let recording {
            #if os(macOS)
            ClipView(recording: recording, choice: ClipWindows.shared.choice(for: id))
            #else
            NavigationStack { ClipView(recording: recording) }
            #endif
        } else {
            Color.clear.task { dismiss() }
        }
    }
}

#if os(macOS)
/// SwiftUI can't say either of these for one window of a group.
private struct ClipWindowSetup: NSViewRepresentable {
    let isKnown: Bool

    func makeNSView(context: Context) -> NSView { Marker(isKnown: isKnown) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        private let isKnown: Bool

        init(isKnown: Bool) {
            self.isKnown = isKnown
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { return nil }

        override func viewDidMoveToWindow() {
            guard let window else { return }
            // After a restart nothing would be known about the clip.
            window.isRestorable = false
            // One that was restored anyway closes at once, and shouldn't be seen.
            if !isKnown { window.alphaValue = 0 }
        }
    }
}
#endif
