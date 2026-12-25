import SwiftUI

/// The grid of a day or of bookmarks, or what there is to say when it is empty.
/// `header` shows above the clips.
struct RecordingsShelfView<Header: View>: View {
    private let state: RecordingsState
    private let day: Date
    private let note: String?
    private let sections: [RecordingShelf.Section]
    private let showsCamera: Bool
    private let handlers: RecordingHandlers
    private let showAll: () -> Void
    private let refresh: @MainActor () async -> Void
    private let header: Header
    /// Here, so that an arrow key doesn't sort the whole day again.
    @State private var selection: String?

    /// - Parameter note: What else to say about a day without clips.
    init(
        state: RecordingsState, day: Date, note: String? = nil, sections: [RecordingShelf.Section], showsCamera: Bool,
        handlers: RecordingHandlers, showAll: @escaping () -> Void, refresh: @escaping @MainActor () async -> Void,
        @ViewBuilder header: () -> Header
    ) {
        self.state = state
        self.day = day
        self.note = note
        self.sections = sections
        self.showsCamera = showsCamera
        self.handlers = handlers
        self.showAll = showAll
        self.refresh = refresh
        self.header = header()
    }

    var body: some View {
        RecordingGrid(
            sections: state == .clips ? sections : [], showsCamera: showsCamera, selection: $selection, handlers: handlers
        ) {
            if state == .clips {
                header
            } else {
                // In the grid, so that it can be pulled down to refresh.
                message
                    .frame(maxWidth: .infinity)
                    .padding(.top, 32)
            }
        }
        // Pulling ends when the view changes, but the load should go on.
        .refreshable { await Task { await refresh() }.value }
    }

    @ViewBuilder
    private var message: some View {
        switch state {
        case .clips:
            EmptyView()
        case .loading:
            ProgressView("Loading recordings…")
        case .noClips:
            ContentUnavailableView(
                "No Clips", systemImage: "moon.zzz",
                description: Text(
                    ["Nothing was recorded on \(day.formatted(.dateTime.month(.wide).day())).", note]
                        .compactMap(\.self).joined(separator: " ")
                )
            )
        case .noMatch:
            NoClipsMatch(showAll: showAll)
        case .failed(let reason):
            ContentUnavailableView {
                Label("Couldn't load recordings", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason).textSelection(.enabled)
            } actions: {
                Button("Try Again") { Task { await refresh() } }
            }
        case .cannotSearch(let reason):
            ContentUnavailableView("Can't Show Recordings", systemImage: "video.slash", description: Text(reason))
        }
    }
}

/// The filter hides every clip.
struct NoClipsMatch: View {
    let showAll: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Clips Match", systemImage: "line.3.horizontal.decrease.circle")
        } actions: {
            Button("Show All", action: showAll)
        }
    }
}
