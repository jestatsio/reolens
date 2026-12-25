import SwiftUI

/// A clip in a sheet, for screens that have no clips before and after it. Recordings opens
/// clips with `clipPlayer` instead.
public struct RecordingPlayerSheet: View {
    public let recording: PlayableRecording
    @Environment(\.dismiss) private var dismiss

    public init(recording: PlayableRecording) {
        self.recording = recording
    }

    public var body: some View {
        NavigationStack {
            ClipView(recording: recording)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
        }
        #if os(macOS)
        // Only there: it is wider than an iPhone.
        .frame(minWidth: 720, idealWidth: 880, minHeight: 480, idealHeight: 560)
        #endif
    }
}
