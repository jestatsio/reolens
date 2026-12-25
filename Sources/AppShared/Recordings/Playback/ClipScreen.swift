import SwiftUI

/// What the place of the video shows.
enum ClipState: Equatable {
    case loading, playing
    case failed(String)
}

struct ClipBookmark {
    let isOn: Bool
    let toggle: () -> Void
}

/// How an open clip looks. It gets everything from outside, so previews can show it
/// without a camera, and with a picture for the video.
///
/// Mac, iPad and iPhone differ on purpose:
/// - On the Mac, and on an iPhone on its side, the video goes under the toolbar. Elsewhere it
///   keeps its shape, with the strip below.
/// - An iPhone held upright has Share, Bookmark and Info at the bottom, near the thumb.
struct ClipScreen<Video: View>: View {
    let title: String
    let subtitle: String
    let state: ClipState
    /// Read where it shows, so that the rest isn't drawn again with every piece that arrives.
    let progress: @MainActor () -> ClipProgress
    /// The camera's, behind the progress.
    var lastPicture: Data?
    var resolution: CGSize?
    let quality: RecordingQuality
    let qualities: [RecordingQuality]
    /// Chosen, but the camera hasn't said yet where to get it.
    var pending: RecordingQuality?
    let choose: (RecordingQuality) -> Void
    let retry: () -> Void
    /// Nil leaves the button out.
    var bookmark: ClipBookmark?
    let shared: PlayableRecordingTransferable
    let export: (RecordingExportDestination) -> Void
    let rows: [(name: String, value: String)]
    /// What an AI description says about it.
    var sentence: String?
    var strip: ClipStripView?
    @Binding var showsInfo: Bool
    @ViewBuilder let video: () -> Video

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    #endif

    var body: some View {
        VStack(spacing: 0) {
            stage.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let sentence, hasRoomBelow {
                Label(sentence, systemImage: "sparkles")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("AI description: \(sentence)")
            }
            if let strip, !fillsWindow {
                strip.padding(.vertical, 8)
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbarTitleDisplayMode(.inline)
        .toolbar { bar }
        #if os(iOS)
        // White on the video, which is mostly dark or has a dark edge.
        .toolbarColorScheme(fillsWindow ? .dark : nil, for: .navigationBar)
        #endif
        .inspector(isPresented: $showsInfo) {
            ClipInfoPanel(rows: rows, progress: progress)
                .inspectorColumnWidth(260)
                // For iPhone, where it is a sheet.
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        #if os(macOS)
        // Like QuickTime Player. The title is on the video, and black on a night picture can't be read.
        .preferredColorScheme(.dark)
        #endif
    }

    private var fillsWindow: Bool {
        #if os(iOS)
        heightClass == .compact
        #else
        true
        #endif
    }

    /// Not on an iPhone on its side, where the video needs all of it.
    private var hasRoomBelow: Bool {
        #if os(iOS)
        heightClass != .compact
        #else
        true
        #endif
    }

    /// An iPhone held upright, or a narrow window on an iPad.
    private var isNarrow: Bool {
        #if os(iOS)
        widthClass == .compact && heightClass != .compact
        #else
        false
        #endif
    }

    // MARK: - The video

    private var underToolbar: Edge.Set {
        #if os(macOS)
        .top
        #else
        fillsWindow ? .all : []
        #endif
    }

    @ViewBuilder
    private var stage: some View {
        switch state {
        case .playing:
            VideoFrame(ratio: fillsWindow ? nil : ratio) { video() }
                .background { if fillsWindow { Color.black.ignoresSafeArea(.container, edges: underToolbar) } }
                .ignoresSafeArea(.container, edges: underToolbar)
        case .loading:
            onLastPicture { LoadingPanel(progress: progress) }
        case .failed(let message):
            onLastPicture { failure(message) }
        }
    }

    private var ratio: CGFloat {
        guard let resolution, resolution.width > 0, resolution.height > 0 else { return 16.0 / 9 }
        return resolution.width / resolution.height
    }

    private func onLastPicture(@ViewBuilder _ content: () -> some View) -> some View {
        let panel = content()
        return ZStack {
            // At least as large as the video will be, and larger for large text.
            VideoFrame(ratio: fillsWindow ? nil : ratio) { Color.clear }
            ViewThatFits(in: .vertical) {
                panel
                ScrollView { panel }
            }
        }
        .environment(\.colorScheme, .dark)
        .background {
            Color.black
                .overlay {
                    if let lastPicture { FilledPicture(jpeg: lastPicture).overlay(.black.opacity(0.55)) }
                }
                .clipped()
                .ignoresSafeArea(.container, edges: underToolbar)
                .accessibilityHidden(true)
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Couldn't play this recording").font(.title3.bold())
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Button("Try Again", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(20)
    }

    // MARK: - Toolbar

    // Default placement, except on a narrow screen.
    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        if !isNarrow {
            if qualities.count > 1 {
                ToolbarItem { qualityMenu }
            }
            if let bookmark {
                ToolbarItem { button(for: bookmark) }
            }
            ToolbarItem { shareMenu }
            ToolbarItem { infoToggle }
        }
        #if os(iOS)
        if isNarrow {
            if qualities.count > 1 {
                ToolbarItem(placement: .topBarTrailing) { qualityMenu }
            }
            ToolbarItem(placement: .bottomBar) { shareMenu }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            if let bookmark {
                ToolbarItem(placement: .bottomBar) { button(for: bookmark) }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) { infoToggle }
        }
        #endif
    }

    private var qualityMenu: some View {
        Menu {
            Picker("Quality", selection: Binding { pending ?? quality } set: { choose($0) }) {
                ForEach(qualities, id: \.self) { Text(Self.name(of: $0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            if isNarrow {
                Label("More", systemImage: pending == nil ? "ellipsis" : "hourglass")
            } else {
                Text(pending.map { Self.waiting(for: $0) } ?? Self.name(of: quality))
            }
        }
        .help("Switch between low and high quality. Playback resumes at the same time.")
        .accessibilityLabel(isNarrow ? "More" : "Quality")
        .accessibilityValue([Self.name(of: quality), pending.map { Self.waiting(for: $0) }].compactMap(\.self).joined(separator: ", "))
    }

    private static func waiting(for quality: RecordingQuality) -> String { "Getting \(name(of: quality))…" }

    private static func name(of quality: RecordingQuality) -> String { "\(quality.label) Quality" }

    private func button(for bookmark: ClipBookmark) -> some View {
        let action = bookmark.isOn ? RecordingAction.removeBookmark : .bookmark
        // The filled symbol says that it is bookmarked, and the label what a tap does.
        return Button(action.title, systemImage: bookmark.isOn ? "bookmark.fill" : "bookmark", action: bookmark.toggle)
            .help(action.title)
    }

    private var shareMenu: some View {
        Menu {
            ForEach(RecordingExportDestination.available) { destination in
                if destination == .share {
                    // The system would show the file's name.
                    ShareLink(item: shared, preview: SharePreview(subtitle.isEmpty ? title : "\(title), \(subtitle)")) {
                        Label(destination.label, systemImage: destination.systemImage)
                    }
                } else {
                    Button(destination.label, systemImage: destination.systemImage) { export(destination) }
                }
            }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .help("Save or share this recording.")
    }

    private var infoToggle: some View {
        Toggle(isOn: $showsInfo) { Label("Info", systemImage: "info.circle") }
            .toggleStyle(.button)
            .help("Show or hide what is known about this clip.")
    }
}

/// On its own, because it changes with every piece that arrives.
private struct LoadingPanel: View {
    let progress: @MainActor () -> ClipProgress

    var body: some View { RecordingDownloadProgressPanel(progress: progress(), title: "Starting playback…") }
}

/// Gives the video the largest size that has its shape, or all the room without a `ratio`.
/// The same view either way, so that turning an iPhone doesn't start the player over.
private struct VideoFrame: Layout {
    let ratio: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let room = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 180))
        guard let ratio, ratio > 0 else { return room }
        let width = min(room.width, room.height * ratio)
        return CGSize(width: width, height: width / ratio)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}
