import SwiftUI
import Combine
import ReolinkAPI
import ReolinkBaichuan

/// Every camera and hub of the user: the sidebar on the Mac and iPad, and Manage
/// Cameras on iPhone and in a narrow iPad window.
///
/// The sidebar has the sections above the cameras, and a hub is the heading of its
/// cameras. In Manage Cameras a hub is a row, so that it can be dragged.
///
/// Platform differences:
/// - Only where an app can have several windows is there "Open in New Window".
/// - Only iPhone and iPad need Edit to drag rows. On the Mac a row can be
///   dragged at any time. Move Up and Move Down are in each camera's menu.
public struct CameraList: View {
    private let isSidebar: Bool
    private let addCamera: () -> Void

    @Environment(CameraStore.self) private var store
    @State private var searchText = ""
    @State private var enteringPassword: CameraEntry?
    @State private var renaming: CameraEntry?
    @State private var newName = ""
    @State private var removing: CameraEntry?
    @State private var passwordsAreShared = false
    #if os(iOS)
    @State private var editMode = EditMode.inactive
    #endif

    /// - Parameters:
    ///   - isSidebar: Whether a tap selects a row. Otherwise it opens the camera.
    ///   - addCamera: Shows `AddCameraView`. Not from here, because a new camera
    ///     opens right away, which closes Manage Cameras.
    public init(isSidebar: Bool, addCamera: @escaping () -> Void) {
        self.isSidebar = isSidebar
        self.addCamera = addCamera
    }

    public var body: some View {
        Group {
            if isSidebar {
                List(selection: sidebarItem) {
                    sections
                    camerasByHub
                }
                .listStyle(.sidebar)
                .navigationTitle("Reolens")
                .safeAreaInset(edge: .bottom, spacing: 0) { addButton }
            } else if store.camerasAreMissing {
                UnreadableCameraListView()
            } else if store.cameras.isEmpty {
                NoCamerasView(addCamera: addCamera)
            } else {
                List { cameras }
            }
        }
        .searchable(text: $searchText, placement: isSidebar ? .sidebar : .automatic, prompt: "Search cameras")
        .toolbar {
            #if os(iOS)
            // Kept while it is on. Otherwise nothing would end it after the second
            // camera is removed.
            if store.cameras.count > 1 || editMode.isEditing {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
            }
            #endif
            if !isSidebar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Camera", systemImage: "plus", action: addCamera)
                }
            }
        }
        #if os(iOS)
        .environment(\.editMode, $editMode)
        #endif
        // Two settings that the store can't tell about. `@AppStorage` misses a change
        // that something else makes to a key with dots.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in updatePasswordsAreShared() }
        .onAppear { updatePasswordsAreShared() }
        .sheet(item: $enteringPassword) { EnterPasswordSheet(entry: $0) }
        .alert("Rename", isPresented: isRenaming, presenting: renaming) { entry in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { store.rename(entry.id, to: newName) }
        } message: { _ in
            Text(isDemo ? "Changes to the demo aren't kept." : "Your other devices show the new name, too.")
        }
        .alert("Remove “\(removing?.displayName ?? "")”?", isPresented: isRemoving, presenting: removing) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { store.remove(entry.id) }
        } message: { _ in
            Text(isDemo
                ? "It is back when you open the demo again."
                : "It is also removed from your other devices. Recordings stay on the camera or hub.")
        }
    }

    // MARK: - Rows

    private var sidebarItem: Binding<SidebarItem?> {
        Binding(get: { highlighted }, set: { if let new = $0 { store.sidebarItem = new } })
    }

    /// A hub has no row. All cameras of the only one are Live.
    private var highlighted: SidebarItem? {
        if case .device(let id) = store.selection, store.section == .live, store.cameras.count == 1,
           store.sessions[id]?.isHub == true {
            return .section(.live)
        }
        return store.sidebarItem
    }

    private var addButton: some View {
        Button(action: addCamera) {
            Label("Add Camera", systemImage: "plus")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var sections: some View {
        Section {
            section(.live, "Live", systemImage: "play.rectangle.fill", color: .blue)
            section(.activity, "Activity", systemImage: "bell.fill", color: .orange)
            section(.recordings, "Recordings", systemImage: "clock.arrow.circlepath", color: .purple)
            // The Mac has a Settings window.
            #if os(iOS)
            section(.settings, "Settings", systemImage: "gear", color: .gray)
            #endif
        }
    }

    private func section(_ section: AppSection, _ name: String, systemImage: String, color: Color) -> some View {
        Label(name, systemImage: systemImage)
            .listItemTint(.fixed(color))
            .tag(SidebarItem.section(section))
    }

    /// The cameras without a hub, then each hub's. A device that isn't connected is
    /// among the first, because only its cameras tell that it is a hub.
    @ViewBuilder
    private var camerasByHub: some View {
        let shown = store.orderedCameras(matching: searchText)
        let hubs = shown.filter { isHub($0) }, others = shown.filter { !isHub($0) }
        if !others.isEmpty {
            Section("Cameras") {
                ForEach(others) { deviceRow($0, session: store.session(for: $0.id)) }
                    .onMove(perform: isSearching ? nil : { store.moveCameras(others.map(\.id), fromOffsets: $0, toOffset: $1) })
            }
        }
        ForEach(hubs) { hub in
            let session = store.session(for: hub.id)
            Section(isExpanded: isExpanded(hub.id)) {
                ForEach(store.channels(of: hub.id, matching: searchText)) { channelRow($0, of: hub, session: session) }
            } header: {
                HubHeading(entry: hub, session: session)
                    .contextMenu { menu(for: hub, session: session) }
            }
        }
        if isSearching, shown.isEmpty { ContentUnavailableView.search(text: searchText) }
        if !store.cameras.isEmpty { Section {} footer: { syncNote } }
    }

    private func isHub(_ entry: CameraEntry) -> Bool {
        guard let session = store.session(for: entry.id) else { return false }
        return session.isHub && !session.liveChannels.isEmpty
    }

    private var syncNote: some View {
        // "New", because turning sync off leaves synced passwords in iCloud.
        Text(isDemo ? "These cameras are a demo. Changes to them aren't kept."
            : passwordsAreShared
            ? "The camera list and passwords sync through iCloud."
            : "The camera list syncs through iCloud. New passwords are saved only on this device.")
    }

    @ViewBuilder
    private var cameras: some View {
        let shown = store.orderedCameras(matching: searchText)
        if !store.cameras.isEmpty {
            Section {
                ForEach(shown) { row(for: $0) }
                    // Its offsets are for the whole list.
                    .onMove(perform: isSearching ? nil : { store.moveCameras(fromOffsets: $0, toOffset: $1) })
                if shown.isEmpty { ContentUnavailableView.search(text: searchText) }
            } header: {
                Text("Cameras")
            } footer: {
                syncNote
            }
        }
    }

    private func channelRow(_ channel: ChannelStatus, of entry: CameraEntry, session: CameraSession?) -> some View {
        link(to: .channel(deviceID: entry.id, channel: channel.channel)) {
            ChannelRow(channel: channel, session: session)
        }
        .contextMenu {
            // That window belongs to the user's own home.
            if !isDemo { OpenInNewWindowButton(scene: .camera(id: entry.id, channel: channel.channel)) }
        }
    }

    @ViewBuilder
    private func row(for entry: CameraEntry) -> some View {
        let session = store.session(for: entry.id)
        let channels = session?.liveChannels ?? []
        if channels.count > 1 {
            DisclosureGroup(isExpanded: isExpanded(entry.id)) {
                ForEach(store.channels(of: entry.id, matching: searchText)) { channelRow($0, of: entry, session: session) }
            } label: {
                deviceRow(entry, session: session)
            }
        } else {
            deviceRow(entry, session: session)
        }
    }

    private func deviceRow(_ entry: CameraEntry, session: CameraSession?) -> some View {
        link(to: .device(entry.id)) { DeviceRow(entry: entry, session: session, isBrief: isSidebar) }
            .contextMenu { menu(for: entry, session: session) }
            // Without the destructive role, which takes the row away before the question.
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Remove", systemImage: "trash") { removing = entry }.tint(.red)
                Button("Rename", systemImage: "pencil") { rename(entry) }
            }
    }

    @ViewBuilder
    private func link(to camera: SidebarSelection, @ViewBuilder label: () -> some View) -> some View {
        if isSidebar {
            // The whole row can be clicked, not only its text.
            label().contentShape(.rect).tag(SidebarItem.camera(camera))
        } else {
            Button { store.sidebarItem = .camera(camera) } label: { label().contentShape(.rect) }
                .foregroundStyle(.primary)
        }
    }

    @ViewBuilder
    private func menu(for entry: CameraEntry, session: CameraSession?) -> some View {
        if isSidebar, isHub(entry) {
            Button("Show This Hub's Cameras", systemImage: "square.grid.2x2") {
                store.sidebarItem = .camera(.device(entry.id))
            }
        }
        Button("Rename…", systemImage: "pencil") { rename(entry) }
        // Would ask a camera whether the password is right.
        if !isDemo {
            Button(session == nil ? "Enter Password…" : "Update Password…", systemImage: "key.fill") {
                enteringPassword = entry
            }
        }
        if let session {
            Button("Reconnect", systemImage: "arrow.clockwise.circle") { store.reconnect(entry.id) }
            if !isDemo { OpenInNewWindowButton(scene: .camera(id: entry.id, channel: session.liveChannels.first?.channel ?? 0)) }
        }
        if !isSearching, store.cameras.count > 1 {
            // The sidebar has the hubs below the other cameras.
            let isHub = isHub(entry)
            let order = store.orderedCameras().filter { !isSidebar || self.isHub($0) == isHub }.map(\.id)
            Divider()
            Button("Move Up", systemImage: "arrow.up") { store.move(entry.id, by: -1, among: order) }
                .disabled(order.first == entry.id)
            Button("Move Down", systemImage: "arrow.down") { store.move(entry.id, by: 1, among: order) }
                .disabled(order.last == entry.id)
        }
        Divider()
        Button("Remove…", systemImage: "trash", role: .destructive) { removing = entry }
    }

    private func rename(_ entry: CameraEntry) {
        newName = entry.displayName
        renaming = entry
    }

    // MARK: - State

    private var isDemo: Bool { store.places.sample != nil }

    private func updatePasswordsAreShared() {
        let areShared = store.iCloudKeychainSyncEnabled || TVCredentialSync.isEnabled
        if passwordsAreShared != areShared { passwordsAreShared = areShared }
    }

    private var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func isExpanded(_ hub: UUID) -> Binding<Bool> {
        Binding(
            // A collapsed hub would hide the camera that was found.
            get: { isSearching || store.hubExpansion.isExpanded(deviceID: hub) },
            set: { if !isSearching { store.hubExpansion.setExpanded($0, for: hub) } }
        )
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isRemoving: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }
}

/// The list of cameras as a sheet, where there is no sidebar. Opening a camera closes it.
public struct ManageCamerasView: View {
    private let addCamera: () -> Void

    @Environment(CameraStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// - Parameter addCamera: Closes this, then shows `AddCameraView`.
    public init(addCamera: @escaping () -> Void) { self.addCamera = addCamera }

    public var body: some View {
        NavigationStack {
            CameraList(isSidebar: false, addCamera: addCamera)
                .navigationTitle("Cameras")
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .onChange(of: store.selection) { dismiss() }
        .cameraListSaveAlert(for: store)
    }
}

/// In place of the cameras while there are none.
struct NoCamerasView: View {
    let addCamera: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Cameras", systemImage: "video.slash")
        } description: {
            Text("Add a Reolink camera, recorder or Home Hub. Your other devices with Reolens get it through iCloud.")
        } actions: {
            Button("Add Camera…", action: addCamera)
                .buttonStyle(.borderedProminent)
        }
    }
}

/// Opens a camera in a window of its own. Shows nothing where an app has only one.
struct OpenInNewWindowButton: View {
    let scene: ReolensScene
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    var body: some View {
        if supportsMultipleWindows {
            Button("Open in New Window", systemImage: "rectangle.badge.plus") { openWindow(value: scene) }
        }
    }
}

// MARK: - Row contents

/// A hub's name above its cameras, and its connection when something is wrong.
private struct HubHeading: View {
    let entry: CameraEntry
    let session: CameraSession?

    var body: some View {
        CameraRowLayout {
            Text(entry.displayName)
        } icons: {
            LastAlertBadge(deviceID: entry.id)
            let state = DeviceState(session: session)
            if state != .connected { state.icon }
        }
        .contentShape(.rect)
    }
}

/// How long ago a device sent its last alert, once that is worth knowing.
private struct LastAlertBadge: View {
    let deviceID: UUID
    @State private var health = CameraNotificationHealth.shared

    var body: some View {
        if let badge = health.badgeText(for: deviceID) {
            Text(badge)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(.secondary.opacity(0.15), in: .capsule)
                .accessibilityLabel("Last alert \(badge)")
        }
    }
}

private struct DeviceRow: View {
    let entry: CameraEntry
    let session: CameraSession?
    /// Only the name, unless something is wrong or on its way.
    let isBrief: Bool

    var body: some View {
        CameraRowLayout {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayName)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: icon).accessibilityHidden(true)
            }
        } icons: {
            if let session, let channel = onlyChannel {
                ChannelIcons(channel: channel, session: session)
            }
            LastAlertBadge(deviceID: entry.id)
            let state = DeviceState(session: session)
            if !isBrief || state != .connected { state.icon }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// Nil for a hub with several cameras, which have rows of their own. A hub also
    /// lists its empty places, which are offline.
    private var onlyChannel: ChannelStatus? {
        guard let session, session.liveChannels.count < 2 else { return nil }
        return session.liveChannels.first ?? (session.channels.count == 1 ? session.channels.first : nil)
    }

    private var icon: String {
        guard let info = session?.deviceInfo else { return "video.fill" }
        return info.isHomeHub ? "house.fill" : info.isNVR ? "rectangle.stack.fill" : "video.fill"
    }

    private var detail: String {
        if let stage = session?.connectionStage, stage.isWorking { return stage.shortLabel }
        if isBrief { return "" }
        let count = session?.liveChannels.count ?? 0
        // The demo's address is made up.
        let parts = [session?.sample == nil ? entry.host : nil, count > 1 ? "\(count) cameras" : nil]
        return parts.compactMap(\.self).joined(separator: " · ")
    }
}

/// A name with its icons beside it, or below it at the largest text sizes, where
/// they would leave no room for the name. There it also has no symbol in front,
/// or a narrow sidebar breaks the name inside a word.
private struct CameraRowLayout<Name: View, Icons: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let icons: Icons
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                name.labelStyle(.titleOnly)
                HStack(spacing: 8) { icons }
            }
        } else {
            HStack(spacing: 8) {
                name.lineLimit(1)
                Spacer(minLength: 4)
                icons
            }
        }
    }
}

/// The connection of a camera or hub, as an icon that can be told without its color.
enum DeviceState: Equatable {
    case noPassword, connected, connecting, failed, idle

    @MainActor
    init(session: CameraSession?) {
        switch session?.status {
        case nil: self = .noPassword
        case .connected: self = .connected
        case .connecting: self = .connecting
        case .error: self = .failed
        case .disconnected: self = .idle
        }
    }

    @MainActor var icon: some View {
        let (name, color, label): (String, Color, String) = switch self {
        case .noPassword: ("key.slash", .orange, "Password missing")
        case .connected: ("checkmark.circle.fill", .green, "Connected")
        case .connecting: ("ellipsis.circle", .yellow, "Connecting")
        case .failed: ("exclamationmark.triangle.fill", .red, "Couldn't connect")
        case .idle: ("circle.dashed", .secondary, "Not connected")
        }
        return Image(systemName: name)
            .foregroundStyle(color)
            .font(.caption)
            .help(label)
            .accessibilityLabel(label)
    }
}

private struct ChannelRow: View {
    let channel: ChannelStatus
    let session: CameraSession?

    var body: some View {
        CameraRowLayout {
            Label(channel.title, systemImage: "video.fill")
        } icons: {
            if let session { ChannelIcons(channel: channel, session: session) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Motion, asleep, offline and battery.
private struct ChannelIcons: View {
    let channel: ChannelStatus
    let session: CameraSession

    var body: some View {
        HStack(spacing: 6) {
            if session.motionState[channel.channel] == true || session.aiTriggered[channel.channel] == true {
                icon("figure.walk.motion", "Motion").foregroundStyle(.orange)
            }
            if channel.isAsleep { icon("moon.zzz.fill", "Asleep") }
            if !channel.isOnline { icon("wifi.slash", "Offline") }
            if let battery = session.batteryByChannel[channel.channel] { BatteryBadge(info: battery) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func icon(_ name: String, _ label: String) -> some View {
        Image(systemName: name).help(label).accessibilityLabel(label)
    }
}

/// A battery camera's charge. The exact number is in the tooltip and in what VoiceOver says.
private struct BatteryBadge: View {
    let info: BaichuanBatteryInfo

    var body: some View {
        Image(systemName: symbolName)
            .foregroundStyle(tint)
            .help(label)
            .accessibilityLabel("Battery \(label)")
    }

    private var symbolName: String {
        if info.isCharging { return "battery.100percent.bolt" }
        switch info.percent {
        case 0..<13:  return "battery.0percent"
        case 13..<38: return "battery.25percent"
        case 38..<63: return "battery.50percent"
        case 63..<88: return "battery.75percent"
        default:      return "battery.100percent"
        }
    }

    private var tint: Color {
        if info.isCharging { return .green }
        if info.isCritical { return .red }
        return info.isLow ? .orange : .secondary
    }

    private var label: String {
        var parts = ["\(info.percent)%"]
        if info.isCharging { parts.append("charging") } else if info.isPluggedIn { parts.append("plugged in") }
        if let temperature = info.temperatureC { parts.append("\(temperature)°C") }
        return parts.joined(separator: ", ")
    }
}
