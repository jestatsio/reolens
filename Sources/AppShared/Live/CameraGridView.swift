import SwiftUI
import ReolinkAPI

/// All cameras of a hub or recorder.
///
/// While a camera is open, or the grid is fullscreen, every tile here stops its
/// stream. A hub allows only a few streams at once and drops the rest.
///
/// Platform differences: a tile opens in a sheet on the Mac, and in a cover on
/// iPhone and iPad, where a push froze the app (see `OpenedCameraPresenter`).
/// Only the Mac has a fullscreen grid, whose window has no toolbar, so the
/// controls sit above the tiles there. Only the Mac needs the All Recordings
/// button, because iPhone and iPad have a Recordings section.
struct CameraGridView: View {
    let session: CameraSession

    @Environment(CameraStore.self) private var store
    @Environment(\.isInFullscreenWindow) private var isInFullscreenWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(GridPreviewSetting.liveGridDefaultsKey) private var showsLive = false
    @State private var openChannel: ChannelStatus?
    @State private var isFullscreen = false
    /// Also while the opened camera or fullscreen closes.
    @State private var isCovered = false
    @State private var isRearranging = false
    @State private var draggedChannel: Int?
    @State private var showsAllRecordings = false

    private var channels: [ChannelStatus] {
        store.orderedChannels(for: session.entry.id, channels: session.liveChannels)
    }

    private var preset: GridPreset { store.gridPreset(for: session.entry.id) }

    var body: some View {
        VStack(spacing: 0) {
            if isInFullscreenWindow {
                HStack {
                    controls
                    Spacer()
                }
                .padding(.leading, 12)
                .padding(.vertical, 8)
                // Clear of the button that closes the window.
                .padding(.trailing, 72)
            }
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            GeometryReader { proxy in
                tiles(in: proxy.size)
            }
        }
        .contentShape(.rect)
        .onTapGesture { setRearranging(false) }
        .refreshable { await refreshStills() }
        .navigationTitle(session.entry.displayName)
        .navigationSubtitle(session.deviceInfo?.model ?? "")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if !isInFullscreenWindow {
                ToolbarItemGroup { controls }
            }
        }
        // ⌘E. A shortcut on the menu's own item works only while the menu is open.
        .background {
            Button("Rearrange Cameras") { setRearranging(true) }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(channels.count < 2)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .modifier(OpenedCameraPresenter(session: session, channel: $openChannel, isCovered: $isCovered))
        #if os(macOS)
        .fullscreenVideo(isPresented: $isFullscreen, isCovered: $isCovered) {
            CameraGridView(session: session)
                .cameraListSaveAlert(for: store)
        }
        .sheet(isPresented: $showsAllRecordings) {
            AllRecordingsView(sessions: store.orderedCameras().compactMap { store.session(for: $0.id) })
                .frame(minWidth: 720, minHeight: 480)
        }
        #endif
    }

    private var status: String {
        if isRearranging { return "Drag tiles to rearrange them, then choose Done." }
        let count = "\(channels.count) camera\(channels.count == 1 ? "" : "s")"
        return channels.count > 1 ? "\(count). Drag a tile to rearrange." : count
    }

    private func setRearranging(_ on: Bool) {
        guard on != isRearranging else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { isRearranging = on }
    }

    // MARK: - Controls

    @ViewBuilder
    private var controls: some View {
        if isRearranging {
            Button("Done") { setRearranging(false) }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Done rearranging")
        } else {
            Toggle(isOn: $showsLive) {
                Label(
                    showsLive ? "Live" : "Stills",
                    systemImage: showsLive ? "dot.radiowaves.left.and.right" : "photo.stack"
                )
            }
            .toggleStyle(.button)
            .help(showsLive
                ? "Every tile shows live video. Switch to still pictures."
                : "Tiles show still pictures. Switch to live video, which uses more power and network.")
            .accessibilityLabel("Live video in the grid")
            if !showsLive {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refreshStills() } }
                    .help("Get a new still picture from every camera.")
            }
            layoutMenu
            #if os(macOS)
            Button("All Recordings", systemImage: "clock.arrow.circlepath") { showsAllRecordings = true }
                .help("Browse the recordings of every camera.")
            if !isInFullscreenWindow {
                Button("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right") { isFullscreen = true }
                    .help("Show the whole grid fullscreen. Press Esc to exit.")
                    .keyboardShortcut("f", modifiers: [.command, .control])
            }
            #endif
        }
    }

    private var layoutMenu: some View {
        Menu {
            Picker("Layout", selection: Binding(
                get: { preset }, set: { store.setGridPreset($0, for: session.entry.id) }
            )) {
                ForEach(GridPreset.allCases) { Label($0.label, systemImage: $0.systemImage).tag($0) }
            }
            .pickerStyle(.inline)
            if preset == .spotlight, channels.count > 1 {
                Picker("Primary Camera", selection: Binding(
                    get: { channels.first?.channel ?? 0 },
                    set: { store.setPrimary(deviceID: session.entry.id, channel: $0, allChannels: channels) }
                )) {
                    ForEach(channels) { Text($0.title).tag($0.channel) }
                }
                .pickerStyle(.inline)
            }
            Button("Rearrange Cameras", systemImage: "arrow.up.and.down.and.arrow.left.and.right") {
                setRearranging(true)
            }
            .disabled(channels.count < 2)
        } label: {
            Label("Layout", systemImage: preset.systemImage)
        }
        .fixedSize()
        .help("Choose a layout, or rearrange the cameras.")
        .accessibilityLabel("Layout and options")
        .accessibilityValue(preset.label)
    }

    private func refreshStills() async {
        await withTaskGroup(of: Void.self) { group in
            for channel in channels.map(\.channel) {
                group.addTask { [session] in
                    guard let url = await session.snapshotURL(channel: channel) else { return }
                    await CameraPreviewService.shared.refresh(
                        snapshotURL: url, cameraID: session.entry.id, channel: channel
                    )
                }
            }
        }
    }

    // MARK: - Layouts

    @ViewBuilder
    private func tiles(in size: CGSize) -> some View {
        if let columns = preset.columns, let rows = preset.rowsOnScreen {
            let width = GridLayout.fixedTileWidth(in: size, columns: columns, rows: rows)
            grid(columns: columns, tileWidth: width, spacing: GridLayout.fixedSpacing, sameHeight: true)
        } else if preset == .spotlight {
            spotlight(in: size)
        } else {
            let (columns, width) = GridLayout.adaptive(width: size.width)
            grid(columns: columns, tileWidth: width, spacing: GridLayout.adaptiveSpacing, sameHeight: false)
        }
    }

    /// - Parameter sameHeight: Whether wide dual-lens pictures are cropped to
    ///   16:9. Otherwise their tiles are half as high.
    private func grid(columns: Int, tileWidth: CGFloat, spacing: CGFloat, sameHeight: Bool) -> some View {
        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(tileWidth), spacing: spacing, alignment: .top), count: columns),
                spacing: spacing
            ) {
                ForEach(channels) { channel in
                    let isDual = session.isDualLens(channel: channel.channel)
                    tile(channel, cropsStill: isDual && sameHeight)
                        .frame(width: tileWidth, height: tileWidth * 9 / (isDual && !sameHeight ? 32 : 16))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(spacing)
        }
    }

    /// One large camera, up to four on its right and three below. With fewer
    /// cameras, the others take the free space. Any more are left out: Make
    /// primary and rearranging bring them in.
    private func spotlight(in size: CGSize) -> some View {
        let spacing = GridLayout.fixedSpacing
        let right = channels.dropFirst().prefix(4)
        let bottom = channels.dropFirst(5).prefix(3)
        return VStack(spacing: spacing) {
            HStack(spacing: spacing) {
                if let primary = channels.first {
                    // The preview stream looks blurry at this size.
                    tile(primary, stream: .main)
                }
                if !right.isEmpty {
                    VStack(spacing: spacing) {
                        ForEach(right) { tile($0) }
                    }
                    .frame(width: max(0, (size.width - spacing) / 4))
                }
            }
            if !bottom.isEmpty {
                HStack(spacing: spacing) {
                    ForEach(bottom) { tile($0) }
                }
                .frame(height: max(0, (size.height - spacing) / 4))
            }
        }
    }

    // MARK: - Tile

    private func tile(_ channel: ChannelStatus, stream: StreamKind = .sub, cropsStill: Bool = false) -> some View {
        LiveTile(
            session: session,
            channel: channel,
            stream: stream,
            onTap: { open(channel) },
            paused: openChannel != nil || isFullscreen || isCovered,
            preferPreview: !showsLive,
            centerCropPreview: cropsStill,
            forcesNameBadge: true
        )
        // Otherwise a slot that gets another camera keeps the old one's video.
        .id(channel.channel)
        .opacity(draggedChannel == channel.channel ? 0.35 : 1)
        .jiggle(isActive: isRearranging)
        .onLongPressGesture(minimumDuration: 0.7) { setRearranging(true) }
        .draggable(ChannelDragPayload(deviceID: session.entry.id, channel: channel.channel)) {
            Label(channel.title, systemImage: "video.fill")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.background, in: .rect(cornerRadius: 8))
        }
        // Not when the preview appears: iPhone and iPad also make one for the
        // tile's menu, and keep it.
        .onDragSessionUpdated { session in
            switch session.phase {
            case .active: draggedChannel = channel.channel
            case .ended, .dataTransferCompleted: draggedChannel = nil
            default: break
            }
        }
        .dropDestination(for: ChannelDragPayload.self) { payload, _ in
            guard let tile = payload.first, tile.moves(onto: channel.channel, of: session.entry.id) else { return false }
            store.reorder(
                deviceID: session.entry.id, source: tile.channel, before: channel.channel, allChannels: channels
            )
            return true
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(channel.title)
        .accessibilityHint(isRearranging ? "Drag to rearrange, or choose Move Earlier or Move Later." : "Opens this camera.")
        .accessibilityAddTraits(.isButton)
        // Combined, the tile would otherwise do what its Retry button does.
        .accessibilityAction { open(channel) }
    }

    private func open(_ channel: ChannelStatus) {
        // A tap while rearranging is a drag that didn't move.
        if !isRearranging { openChannel = channel }
    }
}

/// Shows the camera of a tapped tile.
private struct OpenedCameraPresenter: ViewModifier {
    let session: CameraSession
    @Binding var channel: ChannelStatus?
    /// As in `fullscreenVideo`.
    @Binding var isCovered: Bool
    @Environment(CameraStore.self) private var store

    func body(content: Content) -> some View {
        #if os(macOS)
        content.sheet(item: $channel) { opened in
            camera(opened)
                .frame(minWidth: 920, minHeight: 600, idealHeight: 760)
                .environment(\.isInSheet, true)
                // Not in `onDismiss`. On the Mac that comes when the sheet
                // starts to close, and its stream is still on.
                .onDisappear { isCovered = false }
        }
        #else
        // Not a push. On iPad, inside the split view, SwiftUI can't tell which
        // column a push from here belongs to, and keeps rebuilding all of them.
        // With 16 cameras that froze the app.
        content.fullScreenCover(item: $channel, onDismiss: { isCovered = false }) { opened in
            // And `onDismiss`: when a sheet waited behind the cover, SwiftUI can leave out either one.
            camera(opened).onDisappear { isCovered = false }
        }
        #endif
    }

    private func camera(_ opened: ChannelStatus) -> some View {
        // The tapped tile's status is from the moment of the tap.
        let current = session.channels.first { $0.channel == opened.channel } ?? opened
        return NavigationStack {
            VStack(spacing: 0) {
                OpenedCameraHeader(session: session, channel: current)
                ChannelDetailView(session: session, channel: current)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { channel = nil }
                        .keyboardShortcut(.cancelAction)
                }
            }
            // The header has the name.
            .toolbar(removing: .title)
        }
        .cameraListSaveAlert(for: store)
        // An alert opens its camera on the main screen, which closes this one.
        .environment(\.opensAlerts, .none)
        .onAppear { isCovered = true }
    }
}

private struct OpenedCameraHeader: View {
    let session: CameraSession
    let channel: ChannelStatus

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: channel.isAsleep ? "moon.zzz.fill" : "video.fill")
                .foregroundStyle(.secondary)
                .accessibilityLabel(channel.isAsleep ? "Asleep" : "Awake")
            VStack(alignment: .leading, spacing: 1) {
                Text(channel.title).font(.headline)
                if !details.isEmpty {
                    Text(details).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Group {
                if session.motionState[channel.channel] == true {
                    Label("Motion", systemImage: "figure.walk.motion")
                }
                if session.aiTriggered[channel.channel] == true {
                    Label("AI", systemImage: "sparkles")
                }
                if !channel.isOnline {
                    Label("Offline", systemImage: "wifi.slash").foregroundStyle(.red)
                }
            }
            .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var details: String {
        [channel.typeInfo, session.deviceInfo?.model.map { "via \($0)" }, session.deviceInfo?.firmVer]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

/// Tile sizes, apart from the view so they can be tested.
enum GridLayout {
    static let adaptiveSpacing: CGFloat = 12
    static let fixedSpacing: CGFloat = 8
    private static let minTileWidth: CGFloat = 280

    /// As many tiles as fit side by side, stretched to fill the width.
    static func adaptive(width: CGFloat) -> (columns: Int, tileWidth: CGFloat) {
        let available = max(0, width - 2 * adaptiveSpacing)
        let columns = max(1, Int((available + adaptiveSpacing) / (minTileWidth + adaptiveSpacing)))
        let gaps = CGFloat(columns - 1) * adaptiveSpacing
        return (columns, max(0, (available - gaps) / CGFloat(columns)))
    }

    /// The widest 16:9 tile that fits `columns` across and `rows` down.
    static func fixedTileWidth(in size: CGSize, columns: Int, rows: Int) -> CGFloat {
        let width = (size.width - fixedSpacing * CGFloat(columns + 1)) / CGFloat(columns)
        let height = (size.height - fixedSpacing * CGFloat(rows + 1)) / CGFloat(rows)
        return max(0, min(width, height * 16 / 9))
    }
}
