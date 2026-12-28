import SwiftUI
import ReolinkAPI

/// Live: all cameras of the home as pictures, or those of one hub.
///
/// While a camera is open, or the grid is fullscreen, every tile here stops its
/// stream. A hub allows only a few streams at once and drops the rest.
///
/// A layout belongs to one hub, so it can't be chosen where there are more.
///
/// Platform differences: only the Mac has a fullscreen grid, whose window has no
/// toolbar, so the controls sit above the tiles there. In a hub's own grid, a tile
/// opens in a sheet on the Mac, and in a cover on iPhone and iPad, where a push
/// froze the app (see `OpenedCameraPresenter`).
struct CameraGridView: View {
    enum Content {
        /// - Parameter manageCameras: Only where the list of cameras isn't on screen.
        case home(addCamera: () -> Void, manageCameras: (() -> Void)?)
        case hub(CameraSession)
    }

    let content: Content

    @Environment(CameraStore.self) private var store
    @Environment(\.isInFullscreenWindow) private var isInFullscreenWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(GridPreviewSetting.liveGridDefaultsKey) private var showsLive = false
    @State private var opened: GridCamera?
    @State private var isFullscreen = false
    /// Also while the opened camera or fullscreen closes.
    @State private var isCovered = false
    @State private var isRearranging = false
    @State private var dragged: GridCamera.ID?

    private var isHome: Bool { if case .home = content { true } else { false } }

    private var cells: [GridCell] {
        switch content {
        case .home: store.orderedCameras().flatMap { cells(of: $0) }
        case .hub(let session): cameras(of: session).map(GridCell.camera)
        }
    }

    private func cells(of entry: CameraEntry) -> [GridCell] {
        let found = store.session(for: entry.id).map { cameras(of: $0) } ?? []
        return found.isEmpty ? [.device(entry)] : found.map(GridCell.camera)
    }

    private func cameras(of session: CameraSession) -> [GridCamera] {
        store.orderedChannels(for: session.entry.id, channels: session.shownChannels)
            .map { GridCamera(session: session, channel: $0) }
    }

    /// The hub that all cameras here belong to.
    private var hub: CameraSession? {
        switch content {
        case .hub(let session): session
        case .home: store.cameras.count == 1 ? store.cameras.first.flatMap { store.session(for: $0.id) } : nil
        }
    }

    private var preset: GridPreset { hub.map { store.gridPreset(for: $0.entry.id) } ?? .adaptive }

    var body: some View {
        let cells = self.cells
        VStack(spacing: 0) {
            if isInFullscreenWindow {
                HStack {
                    controls(cells)
                    Spacer()
                }
                .padding(.leading, 12)
                .padding(.vertical, 8)
                // Clear of the button that closes the window.
                .padding(.trailing, 72)
            }
            GeometryReader { proxy in
                tiles(cells, in: proxy.size)
            }
        }
        .contentShape(.rect)
        .onTapGesture { setRearranging(false) }
        .refreshable { await refreshStills() }
        .navigationTitle(title)
        .navigationSubtitle(isRearranging ? "Drag to rearrange" : Self.summary(cells.compactMap(\.camera?.channel)))
        #if os(iOS)
        .toolbarTitleDisplayMode(isHome ? .inlineLarge : .inline)
        #endif
        .toolbar {
            if !isInFullscreenWindow {
                ToolbarItemGroup { controls(cells) }
            }
        }
        // ⌘E. A shortcut on the menu's own item works only while the menu is open.
        .background {
            Button("Rearrange Cameras") { setRearranging(true) }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(cells.count < 2)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .modifier(OpenedCameraPresenter(opened: $opened, isCovered: $isCovered))
        #if os(macOS)
        .fullscreenVideo(isPresented: $isFullscreen, isCovered: $isCovered) {
            CameraGridView(content: content)
                .cameraListSaveAlert(for: store)
        }
        #endif
    }

    private var title: String {
        switch content {
        case .home: "Live"
        case .hub(let session): session.entry.displayName
        }
    }

    /// "5 cameras, 1 asleep"
    nonisolated static func summary(_ cameras: [ChannelStatus]) -> String {
        guard !cameras.isEmpty else { return "" }
        let asleep = cameras.count(where: \.isAsleep), offline = cameras.count { !$0.isOnline && !$0.isAsleep }
        return [
            cameras.count == 1 ? "1 camera" : "\(cameras.count) cameras",
            asleep > 0 ? "\(asleep) asleep" : nil, offline > 0 ? "\(offline) offline" : nil,
        ].compactMap(\.self).joined(separator: ", ")
    }

    private func setRearranging(_ on: Bool) {
        guard on != isRearranging else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { isRearranging = on }
    }

    // MARK: - Controls

    @ViewBuilder
    private func controls(_ cells: [GridCell]) -> some View {
        if isRearranging {
            Button("Done") { setRearranging(false) }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Done rearranging")
        } else {
            if case .home(let addCamera, _) = content, !isInFullscreenWindow {
                Button("Add Camera", systemImage: "plus", action: addCamera)
                    .help("Add a camera or hub.")
            }
            #if os(macOS)
            if !isInFullscreenWindow {
                Button("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right") { isFullscreen = true }
                    .help("Show the whole grid fullscreen. Press Esc to exit.")
                    .keyboardShortcut("f", modifiers: [.command, .control])
            }
            #endif
            moreMenu(cells)
        }
    }

    private func moreMenu(_ cells: [GridCell]) -> some View {
        Menu("More", systemImage: "ellipsis") {
            // Off, the tiles show still pictures, which use less power and network.
            Toggle("Live Video", systemImage: "dot.radiowaves.left.and.right", isOn: $showsLive)
            if !showsLive {
                Button("Refresh Pictures", systemImage: "arrow.clockwise") { Task { await refreshStills() } }
            }
            Divider()
            if let hub, cells.count > 1 { layoutPicker(for: hub, cells: cells) }
            Button("Rearrange Cameras", systemImage: "arrow.up.and.down.and.arrow.left.and.right") {
                setRearranging(true)
            }
            .disabled(cells.count < 2)
            if case .home(_, let manageCameras?) = content {
                Button("Manage Cameras", systemImage: "list.bullet", action: manageCameras)
            }
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Live video, layout and order of the cameras.")
    }

    @ViewBuilder
    private func layoutPicker(for hub: CameraSession, cells: [GridCell]) -> some View {
        Picker("Layout", systemImage: preset.systemImage, selection: Binding(
            get: { preset }, set: { store.setGridPreset($0, for: hub.entry.id) }
        )) {
            ForEach(GridPreset.allCases) { Label($0.label, systemImage: $0.systemImage).tag($0) }
        }
        .pickerStyle(.menu)
        if preset == .spotlight {
            let channels = cells.compactMap(\.camera?.channel)
            Picker("Primary Camera", systemImage: "star", selection: Binding(
                get: { channels.first?.channel ?? 0 },
                set: { store.setPrimary(deviceID: hub.entry.id, channel: $0, allChannels: channels) }
            )) {
                ForEach(channels) { Text($0.title).tag($0.channel) }
            }
            .pickerStyle(.menu)
        }
    }

    /// Not of cameras that can sleep: they would answer with an old picture or nothing.
    private func refreshStills() async {
        await withTaskGroup(of: Void.self) { group in
            for case .camera(let camera) in cells {
                let session = camera.session, device = camera.id.device, channel = camera.id.channel
                guard !session.isBatteryPoweredOrAsleep(channel: channel) else { continue }
                let rotation = store.rotation(for: device, channel: channel)
                group.addTask {
                    guard let url = await session.snapshotURL(channel: channel) else { return }
                    await CameraPreviewService.shared.refresh(
                        snapshotURL: url, cameraID: device, channel: channel, turn: rotation
                    )
                }
            }
        }
    }

    // MARK: - Layouts

    @ViewBuilder
    private func tiles(_ cells: [GridCell], in size: CGSize) -> some View {
        if let columns = preset.columns, let rows = preset.rowsOnScreen {
            let width = GridLayout.fixedTileWidth(in: size, columns: columns, rows: rows)
            grid(cells, .init(columns: columns, tileWidth: width, gap: GridLayout.fixedSpacing, side: GridLayout.fixedSpacing), sameHeight: true)
        } else if preset == .spotlight {
            spotlight(cells, in: size)
        } else {
            grid(cells, GridLayout.adaptive(width: size.width), sameHeight: false)
        }
    }

    /// - Parameter sameHeight: Whether wide dual-lens pictures are cropped to
    ///   16:9. Otherwise their tiles are half as high.
    private func grid(_ cells: [GridCell], _ layout: GridLayout, sameHeight: Bool) -> some View {
        ScrollView {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.fixed(layout.tileWidth), spacing: layout.gap, alignment: .top), count: layout.columns),
                spacing: layout.gap
            ) {
                ForEach(cells) { cell in
                    let isDual = cell.camera.map { $0.session.isDualLens(channel: $0.channel.channel) } ?? false
                    tile(cell, showsWhole: isDual && !(sameHeight && layout.columns > 1))
                        .frame(width: layout.tileWidth, height: layout.tileWidth * 9 / (isDual && !sameHeight ? 32 : 16))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, layout.side)
            .padding(.vertical, min(layout.side, 16))
        }
    }

    /// One large camera, up to four on its right and three below. With fewer
    /// cameras, the others take the free space. Any more are left out: Make
    /// primary and rearranging bring them in.
    private func spotlight(_ cells: [GridCell], in size: CGSize) -> some View {
        let spacing = GridLayout.fixedSpacing
        let right = cells.dropFirst().prefix(4)
        let bottom = cells.dropFirst(5).prefix(3)
        return VStack(spacing: spacing) {
            HStack(spacing: spacing) {
                if let primary = cells.first {
                    // The preview stream looks blurry at this size.
                    tile(primary, stream: .main, showsWhole: true)
                }
                if !right.isEmpty {
                    VStack(spacing: spacing) {
                        ForEach(right) { tile($0, showsWhole: true) }
                    }
                    .frame(width: max(0, (size.width - spacing) / 4))
                }
            }
            if !bottom.isEmpty {
                HStack(spacing: spacing) {
                    ForEach(bottom) { tile($0, showsWhole: true) }
                }
                .frame(height: max(0, (size.height - spacing) / 4))
            }
        }
    }

    // MARK: - Tile

    @ViewBuilder
    private func tile(_ cell: GridCell, stream: StreamKind = .sub, showsWhole: Bool) -> some View {
        switch cell {
        case .camera(let camera): tile(camera, stream: stream, showsWhole: showsWhole)
        case .device(let entry): DeviceTile(entry: entry) { store.sidebarItem = .camera(.device(entry.id)) }
        }
    }

    private func tile(_ camera: GridCamera, stream: StreamKind, showsWhole: Bool) -> some View {
        let channel = camera.channel, device = camera.session.entry.id
        return LiveTile(
            session: camera.session,
            channel: channel,
            stream: stream,
            title: camera.title,
            onTap: { open(camera) },
            paused: isCameraOpen || isFullscreen || isCovered,
            preferPreview: !showsLive,
            showsWholePicture: showsWhole,
            forcesNameBadge: true
        )
        // Otherwise a slot that gets another camera keeps the old one's video.
        .id(camera.id)
        .opacity(dragged == camera.id ? 0.35 : 1)
        .jiggle(isActive: isRearranging)
        .onLongPressGesture(minimumDuration: 0.7) { setRearranging(true) }
        .draggable(ChannelDragPayload(deviceID: device, channel: channel.channel)) {
            Label(camera.title, systemImage: "video.fill")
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
            case .active: dragged = camera.id
            case .ended, .dataTransferCompleted: dragged = nil
            default: break
            }
        }
        .dropDestination(for: ChannelDragPayload.self) { payload, _ in
            // A hub's order is its own, so a tile stays among its hub's cameras.
            guard let tile = payload.first, tile.moves(onto: channel.channel, of: device) else { return false }
            store.reorder(
                deviceID: device, source: tile.channel, before: channel.channel,
                allChannels: camera.session.shownChannels
            )
            return true
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(camera.title)
        .accessibilityHint(isRearranging ? "Drag to rearrange, or choose Move Earlier or Move Later." : "Opens this camera.")
        .accessibilityAddTraits(.isButton)
        // Combined, the tile would otherwise do what its Retry button does.
        .accessibilityAction { open(camera) }
    }

    /// On iPhone the grid stays below the camera that was opened from it.
    private var isCameraOpen: Bool { opened != nil || (isHome && store.selection != nil) }

    private func open(_ camera: GridCamera) {
        // A tap while rearranging is a drag that didn't move.
        guard !isRearranging else { return }
        if isHome, !isInFullscreenWindow {
            store.sidebarItem = .camera(camera.selection)
        } else {
            opened = camera
        }
    }
}

/// One camera in a grid.
struct GridCamera: Identifiable {
    struct ID: Hashable {
        let device: UUID
        let channel: Int
    }

    let session: CameraSession
    let channel: ChannelStatus

    @MainActor init(session: CameraSession, channel: ChannelStatus) {
        self.session = session
        self.channel = channel
        id = ID(device: session.entry.id, channel: channel.channel)
        title = session.isHub ? channel.title : session.entry.displayName
        selection = session.selection(of: channel.channel)
    }

    let id: ID
    /// A camera without a hub has the name that the person gave it.
    let title: String
    let selection: SidebarSelection
}

/// A camera, or a device whose cameras aren't known yet.
private enum GridCell: Identifiable {
    case camera(GridCamera), device(CameraEntry)

    var id: GridCamera.ID {
        switch self {
        case .camera(let camera): camera.id
        case .device(let entry): .init(device: entry.id, channel: -1)
        }
    }

    var camera: GridCamera? { if case .camera(let camera) = self { camera } else { nil } }
}

extension CameraSession {
    /// Whether it has places for several cameras. A hub with one camera has them, too.
    var isHub: Bool { channels.count > 1 }

    /// Without a hub, the one place is the camera, even without a name or a model.
    var shownChannels: [ChannelStatus] { isHub ? liveChannels : channels }

    func selection(of channel: Int) -> SidebarSelection {
        isHub ? .channel(deviceID: entry.id, channel: channel) : .device(entry.id)
    }
}

/// In place of the cameras of a device that isn't connected. Opens the screen that
/// says why, with the way to fix it.
private struct DeviceTile: View {
    let entry: CameraEntry
    let open: () -> Void
    @Environment(CameraStore.self) private var store

    var body: some View {
        let reach = store.reach(of: entry.id)
        Button(action: open) {
            VStack(spacing: 8) {
                if reach == .connecting {
                    ProgressView()
                } else {
                    Image(systemName: reach == .needsPassword ? "key.slash" : reach == .failed ? "wifi.slash" : "video")
                        .font(.title2)
                }
                Text(entry.displayName).font(.headline)
                Text(reach.text).font(.subheadline)
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary, in: .rect(cornerRadius: ReolensGlass.pictureRadius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// Shows the camera of a tapped tile.
private struct OpenedCameraPresenter: ViewModifier {
    @Binding var opened: GridCamera?
    /// As in `fullscreenVideo`.
    @Binding var isCovered: Bool
    @Environment(CameraStore.self) private var store

    func body(content: Content) -> some View {
        #if os(macOS)
        content.sheet(item: $opened) { opened in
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
        content.fullScreenCover(item: $opened, onDismiss: { isCovered = false }) { opened in
            // And `onDismiss`: when a sheet waited behind the cover, SwiftUI can leave out either one.
            camera(opened).onDisappear { isCovered = false }
        }
        #endif
    }

    private func camera(_ camera: GridCamera) -> some View {
        // The tapped tile's status is from the moment of the tap.
        let session = camera.session
        let current = session.channels.first { $0.channel == camera.channel.channel } ?? camera.channel
        return NavigationStack {
            VStack(spacing: 0) {
                OpenedCameraHeader(session: session, channel: current)
                ChannelDetailView(session: session, channel: current)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { opened = nil }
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
struct GridLayout: Equatable {
    let columns: Int
    let tileWidth: CGFloat
    let gap: CGFloat
    /// Left and right of the tiles.
    let side: CGFloat

    static let fixedSpacing: CGFloat = 8
    private static let leastTileWidth: CGFloat = 300

    /// As many tiles as fit side by side, stretched to fill the width.
    static func adaptive(width: CGFloat) -> GridLayout {
        let isWide = width > 500
        #if os(macOS)
        let wideGap: CGFloat = 14
        #else
        let wideGap: CGFloat = 16
        #endif
        let gap = isWide ? wideGap : 12, side: CGFloat = isWide ? 20 : 16
        let room = max(0, width - 2 * side)
        let columns = max(1, Int((room + gap) / (leastTileWidth + gap)))
        return GridLayout(
            columns: columns, tileWidth: max(0, (room - CGFloat(columns - 1) * gap) / CGFloat(columns)), gap: gap, side: side)
    }

    /// The widest 16:9 tile that fits `columns` across and `rows` down.
    static func fixedTileWidth(in size: CGSize, columns: Int, rows: Int) -> CGFloat {
        let width = (size.width - fixedSpacing * CGFloat(columns + 1)) / CGFloat(columns)
        let height = (size.height - fixedSpacing * CGFloat(rows + 1)) / CGFloat(rows)
        return max(0, min(width, height * 16 / 9))
    }
}
