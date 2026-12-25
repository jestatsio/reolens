import ReolinkAPI
import SwiftUI

/// What the menu of a clip's picture can do.
enum RecordingAction: Hashable {
    case play(RecordingQuality), bookmark, removeBookmark, save

    var title: String {
        switch self {
        case .play(.low): "Play in Low Quality"
        case .play(.high): "Play in High Quality"
        case .bookmark: "Bookmark this clip"
        case .removeBookmark: "Remove bookmark"
        case .save: ClipExportDestination.forSaving == .photos ? "Save to Photos" : "Save as MP4…"
        }
    }

    var systemImage: String {
        switch self {
        case .play(let quality): quality.systemImage
        case .bookmark: "bookmark"
        case .removeBookmark: "bookmark.slash"
        case .save: ClipExportDestination.forSaving == .photos ? "photo.on.rectangle.angled" : "arrow.down.doc"
        }
    }

    /// In the order of the menu. Low is left out until a Low clip was found.
    static func all(for item: RecordingItem, hasLow: Bool) -> [RecordingAction] {
        let actions: [RecordingAction] = hasLow ? [.play(.low), .play(.high)] : [.play(.high)]
        return actions + (item.isBookmarked ? [.save, .removeBookmark] : [.bookmark])
    }
}

/// What the pictures of clips can do on the screen that shows them.
struct RecordingHandlers {
    let open: (RecordingItem) -> Void
    /// Does what was chosen in the menu.
    let perform: (RecordingAction, RecordingItem) -> Void
    /// Nil as long as it isn't known where the clip's picture can come from.
    let picture: (RecordingItem) -> ClipPictures.Source?
    /// Whether a bookmark's clip is known to have a Low one. A clip knows that itself.
    var hasLow: (RecordingBookmark, CameraChannelKey) -> Bool = { _, _ in false }
    /// Nil when there is nothing to share, or to drag out.
    var share: (RecordingItem) -> BookmarkClipTransferable? = { _ in nil }
}

/// Clips as pictures in sections, like Photos.
///
/// Mac and the others differ on purpose:
/// - A click selects and a double-click opens on the Mac. On iPhone and iPad a tap opens.
/// - Only the Mac drags a bookmark's clip out to Finder.
/// - The arrow keys come from a menu command on the Mac, and as keys on an iPad with a keyboard.
struct RecordingGrid<Header: View>: View {
    private let sections: [RecordingShelf.Section]
    private let showsCamera: Bool
    @Binding private var selection: String?
    private let handlers: RecordingHandlers
    private let header: Header

    @Environment(CameraStore.self) private var store: CameraStore?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    init(
        sections: [RecordingShelf.Section], showsCamera: Bool, selection: Binding<String?>,
        handlers: RecordingHandlers,
        @ViewBuilder header: () -> Header
    ) {
        self.sections = sections
        self.showsCamera = showsCamera
        self._selection = selection
        self.handlers = handlers
        self.header = header()
    }

    /// How many pictures go side by side in a grid of this width, sides included.
    nonisolated static func columns(width: CGFloat, largeText: Bool) -> (count: Int, gap: CGFloat) {
        let isWide = width > 500
        #if os(macOS)
        let wideGap: CGFloat = 18
        #else
        let wideGap: CGFloat = 16
        #endif
        let gap = isWide ? wideGap : 14
        let least: CGFloat = largeText ? 320 : isWide ? 240 : 160
        let room = width - 2 * side(width: width)
        return (max(1, Int((room + gap) / (least + gap))), gap)
    }

    nonisolated private static func side(width: CGFloat) -> CGFloat { width > 500 ? 20 : 16 }

    var body: some View {
        GeometryReader { proxy in
            let layout = Self.columns(width: proxy.size.width, largeText: typeSize.isAccessibilitySize)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        pictures(columns: layout.count, gap: layout.gap)
                    }
                    .padding(.horizontal, Self.side(width: proxy.size.width))
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .focusable()
                .focused($isFocused)
                // The ring around the selected picture says where the keys go.
                .focusEffectDisabled()
                .modifier(ArrowKeys { move($0, columns: layout.count, scroll: scroll) })
                .onKeyPress(.return) { openSelected() }
                .onKeyPress(.space) { openSelected() }
            }
        }
    }

    private func pictures(columns: Int, gap: CGFloat) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: columns),
            alignment: .leading, spacing: gap
        ) {
            ForEach(sections) { section in
                Section {
                    ForEach(section.items) { cell(for: $0) }
                } header: {
                    Text(section.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        // 22 between sections, together with the gap between rows.
                        .padding(.top, section.id == sections.first?.id ? 0 : 22 - gap)
                }
            }
        }
    }

    private func cell(for item: RecordingItem) -> some View {
        RecordingCell(
            item: item, showsCamera: showsCamera, isSelected: selection == item.id,
            actions: RecordingAction.all(for: item, hasLow: hasLow(item)).filter { $0 != .bookmark || hasBookmarks }, picture: handlers.picture(item),
            shared: item.isBookmarked ? handlers.share(item) : nil,
            open: { handlers.open(item) },
            select: {
                selection = item.id
                isFocused = true
            },
            perform: { handlers.perform($0, item) }
        )
    }

    /// The demo's clips can't be bookmarked.
    private var hasBookmarks: Bool { store?.places.sample == nil }

    private func hasLow(_ item: RecordingItem) -> Bool {
        switch item.content {
        case .clip(_, let details): details.low != nil
        case .bookmark(let bookmark): handlers.hasLow(bookmark, item.camera)
        }
    }

    // MARK: - Keys

    private func move(_ move: RecordingShelf.Move, columns: Int, scroll: ScrollViewProxy) {
        guard let next = RecordingShelf.step(from: selection, move, in: sections, columns: columns) else { return }
        selection = next
        withAnimation(reduceMotion ? nil : .default) { scroll.scrollTo(next) }
    }

    private func openSelected() -> KeyPress.Result {
        guard let selection, let item = sections.lazy.flatMap(\.items).first(where: { $0.id == selection }) else { return .ignored }
        handlers.open(item)
        return .handled
    }
}

private struct ArrowKeys: ViewModifier {
    let move: (RecordingShelf.Move) -> Void

    func body(content: Content) -> some View {
        #if os(macOS)
        content.onMoveCommand { direction in
            switch direction {
            case .up: move(.up)
            case .down: move(.down)
            case .left: move(.left)
            case .right: move(.right)
            @unknown default: break
            }
        }
        #else
        content.onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
            // ⌘ with an arrow is for the day.
            guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            switch press.key {
            case .upArrow: move(.up)
            case .downArrow: move(.down)
            case .leftArrow: move(.left)
            default: move(.right)
            }
            return .handled
        }
        #endif
    }
}

// MARK: - One clip

/// A picture that can be opened, selected and asked for its menu.
private struct RecordingCell: View {
    let item: RecordingItem
    let showsCamera: Bool
    let isSelected: Bool
    let actions: [RecordingAction]
    let picture: ClipPictures.Source?
    let shared: BookmarkClipTransferable?
    let open: () -> Void
    let select: () -> Void
    let perform: (RecordingAction) -> Void

    var body: some View {
        pressable
            .accessibilityLabel(item.spoken(showsCamera: showsCamera))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .contextMenu {
                ForEach(actions, id: \.self) { action in
                    Button(action.title, systemImage: action.systemImage, role: action == .removeBookmark ? .destructive : nil) {
                        perform(action)
                    }
                }
                if let shared {
                    ShareLink(item: shared, preview: SharePreview(shared.suggestedFilename)) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                }
            }
    }

    private var tile: some View {
        RecordingTile(item: item, showsCamera: showsCamera, isSelected: isSelected, picture: picture, hasCopy: shared != nil)
            .contentShape(.rect)
    }

    @ViewBuilder
    private var pressable: some View {
        #if os(macOS)
        let clickable = tile
            .onTapGesture(count: 2, perform: open)
            // At once, without waiting for a second click.
            .simultaneousGesture(TapGesture().onEnded { select() })
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, open)
        if let shared {
            clickable.onDrag { shared.itemProvider() }
        } else {
            clickable
        }
        #else
        Button(action: open) { tile }.buttonStyle(.plain)
        #endif
    }
}

private struct RecordingTile: View {
    let item: RecordingItem
    let showsCamera: Bool
    let isSelected: Bool
    let picture: ClipPictures.Source?
    /// Whether the clip is on this device.
    let hasCopy: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ClipPictureView(request: item.pictureRequest, source: picture, offers: .init(low: item.lowClip, hasCopy: hasCopy))
                .overlay(alignment: .bottomTrailing) {
                    if let length = item.lengthLabel {
                        Text(length)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .padding(.horizontal, 7)
                            .modifier(OnPicture())
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if item.isBookmarked {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .modifier(OnPicture())
                    }
                }
                .clipShape(.rect(cornerRadius: 12))
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(.tint, lineWidth: 3)
                            .padding(-5)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.title).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    if let time = item.timeLabel() {
                        Text(time)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .layoutPriority(1)
                    }
                }
                if showsCamera {
                    Text(item.camera.label).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
    }
}

/// White on a dark shape, so that it reads on any picture.
private struct OnPicture: ViewModifier {
    func body(content: Content) -> some View {
        content
            .foregroundStyle(.white)
            .padding(.vertical, 3)
            .background(.black.opacity(0.65), in: .capsule)
            .padding(8)
    }
}

// MARK: - Words

extension RecordingItem {
    /// "Person, Front Door, 3:26 PM, 36 seconds, bookmarked"
    func spoken(showsCamera: Bool, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let length = shownSeconds.map { Self.lengthText($0, locale: locale) }
        return [
            title, showsCamera ? camera.label : nil, timeLabel(locale: locale, timeZone: timeZone), length,
            isBookmarked ? "bookmarked" : nil,
        ].compactMap(\.self).joined(separator: ", ")
    }

    /// "36 seconds"
    static func lengthText(_ seconds: Int, locale: Locale) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(locale))
    }

    /// "3:26 PM"
    func timeLabel(locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
        start?.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
    }

    /// "0:36"
    var lengthLabel: String? {
        shownSeconds.map { seconds in
            let pattern: Duration.TimeFormatStyle.Pattern = seconds < 3600 ? .minuteSecond : .hourMinuteSecond
            return Duration.seconds(seconds).formatted(.time(pattern: pattern))
        }
    }

    private var shownSeconds: Int? {
        length.flatMap { $0 >= 0 ? Int($0.rounded()) : nil }
    }

    /// The Low clip that its picture can come from.
    var lowClip: String? {
        if case .clip(_, let details) = content { details.low?.name } else { nil }
    }

    /// Named after the High clip, as `ClipPictureRequest` asks for.
    var pictureRequest: ClipPictureRequest {
        let clip = switch content {
        case .clip(let file, _): file.name
        case .bookmark(let bookmark): bookmark.sourceFileName ?? bookmark.id.uuidString
        }
        return ClipPictureRequest(camera: camera.deviceID, channel: camera.channel, clip: clip)
    }
}
