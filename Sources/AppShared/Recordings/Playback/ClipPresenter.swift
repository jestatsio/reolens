import SwiftUI
#if os(macOS)
import AppKit
#endif

extension View {
    /// Opens a clip large: in a window of its own on the Mac, over everything on iPhone and
    /// iPad, where one window is what a person has in front of them.
    /// - Parameters:
    ///   - neighbors: The clips on the screen, in their order. The Mac has them in the other window.
    ///   - open: Plays one of them in place of this clip.
    func clipPlayer(
        _ recording: Binding<PlayableRecording?>, neighbors: [RecordingItem] = [],
        open: @escaping (RecordingItem) -> Void = { _ in }
    ) -> some View {
        modifier(ClipPresenter(recording: recording, neighbors: neighbors, open: open))
    }
}

private struct ClipPresenter: ViewModifier {
    @Binding var recording: PlayableRecording?
    let neighbors: [RecordingItem]
    let open: (RecordingItem) -> Void

    #if os(macOS)
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onChange(of: recording, initial: true) { _, clip in
            guard let clip else { return }
            openWindow(value: ClipWindows.shared.open(clip))
            recording = nil
        }
    }
    #else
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
                        ClipView(recording: clip, neighbors: neighbors, open: open)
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
    #endif
}

// MARK: - Windows

/// The clips that have a window on the Mac. A window is known to the system only by an ID
/// that says nothing, because macOS saves it to disk.
@MainActor
final class ClipWindows {
    static let shared = ClipWindows()

    private var ids: [PlayableRecording.ID: String] = [:]
    private var recordings: [String: PlayableRecording] = [:]

    /// The same scene for the same clip, so that its window comes to the front.
    func open(_ recording: PlayableRecording) -> ReolensScene {
        let id = ids[recording.id] ?? UUID().uuidString
        ids[recording.id] = id
        recordings[id] = recording
        return .clip(id: id)
    }

    /// Nil once the window was closed, and for one from before the app was last opened.
    func recording(for id: String) -> PlayableRecording? { recordings[id] }

    func close(_ id: String) {
        guard let recording = recordings.removeValue(forKey: id) else { return }
        ids[recording.id] = nil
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
            ClipView(recording: recording)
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
