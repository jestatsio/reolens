import SwiftUI

/// Settings on every device: the groups with how they are doing, and one page for each.
///
/// Platform differences:
/// - The Mac has a window of its own, with the groups in a sidebar. iPhone and
///   iPad show them as a list. There it goes inside a `NavigationStack`.
/// - Only the Mac has a search field. The eight groups fit on an iPhone's screen.
/// - Always-on Mac is a switch on the Mac, and the Mac's status elsewhere.
public struct SettingsView<MacTools: View>: View {
    private let macTools: MacTools

    @Environment(CameraStore.self) private var store
    @Environment(AlwaysOnMacSwitch.self) private var alwaysOnMac: AlwaysOnMacSwitch?
    @State private var iCloud = ICloudState.ready
    @State private var refreshes = 0
    #if os(macOS)
    @State private var selection = SettingsGroup.cameras
    @State private var search = ""
    #endif

    /// - Parameter macTools: Shown in Advanced: views that only the Mac app can build.
    public init(@ViewBuilder macTools: () -> MacTools = { EmptyView() }) { self.macTools = macTools() }

    public var body: some View {
        groups
            .onActive(refresh)
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .receive(on: RunLoop.main)) { _ in refresh() }
    }

    /// Saved settings and iCloud don't tell SwiftUI when they change, so the statuses are read again.
    private func refresh() {
        iCloud = .current
        alwaysOnMac?.refresh()
        refreshes += 1
    }

    // MARK: - The groups

    #if os(macOS)
    private var groups: some View {
        NavigationSplitView {
            List(selection: Binding(get: { selection }, set: { if let new = $0 { selection = new } })) {
                ForEach(found) { row(for: $0).tag($0) }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search")
            .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
            .toolbar(removing: .sidebarToggle)
            // Last, or it has no effect.
            .navigationSplitViewColumnWidth(260)
        } detail: {
            NavigationStack { page(for: selection) }
                .id(selection)
        }
        .frame(minWidth: 720, minHeight: 480)
        // A Settings window can't be resized otherwise.
        .windowResizeBehavior(.enabled)
        .background(UnifiedToolbar())
        // Settings has a window of its own here, so the main window's alerts don't reach it.
        .passwordSaveAlert(for: store)
        .cameraListSaveAlert(for: store)
    }

    private var found: [SettingsGroup] { SettingsGroup.allCases.filter { $0.matches(search: search) } }
    #else
    private var groups: some View {
        List {
            ForEach(SettingsGroup.sections, id: \.self) { section in
                Section {
                    ForEach(section) { group in
                        NavigationLink(value: group) { row(for: group) }
                            .accessibilityIdentifier("settings-\(group.rawValue)")
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .navigationDestination(for: SettingsGroup.self) { page(for: $0) }
    }
    #endif

    private func row(for group: SettingsGroup) -> some View {
        SettingsGroupRow(group: group, status: status(of: group))
    }

    private func status(of group: SettingsGroup) -> GroupStatus? {
        _ = refreshes
        switch group {
        case .cameras: return CamerasSettings.status(store: store)
        case .alerts: return AlertsSettings.status(store: store)
        case .alwaysOnMac:
            #if os(macOS)
            return AlwaysOnMacSettings.status(store: store, alwaysOn: alwaysOnMac, iCloud: iCloud)
            #else
            return MacStatusSettings.status()
            #endif
        case .aiDescriptions: return AIDescriptionsSettings.status()
        case .passwords: return PasswordsSettings.status(iCloud: iCloud)
        case .viewing, .advanced: return nil
        case .about: return AboutSettings.version.map { GroupStatus($0) }
        }
    }

    // MARK: - One group

    private func page(for group: SettingsGroup) -> some View {
        Form { content(of: group) }
            .formStyle(.grouped)
            .connecting(group == .cameras ? store.orderedCameras().compactMap { store.session(for: $0.id) } : [])
            .navigationTitle(group.title)
            .toolbarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func content(of group: SettingsGroup) -> some View {
        switch group {
        case .cameras: CamerasSettings()
        case .alerts: AlertsSettings()
        case .alwaysOnMac:
            #if os(macOS)
            AlwaysOnMacSettings()
            #else
            MacStatusSettings()
            #endif
        case .aiDescriptions: AIDescriptionsSettings()
        case .viewing: ViewingSettings()
        case .passwords: PasswordsSettings()
        case .advanced: AdvancedSettings { macTools }
        case .about: AboutSettings()
        }
    }
}

/// A group's icon, name and status. The status goes below the name where both
/// don't fit on one line.
private struct SettingsGroupRow: View {
    let group: SettingsGroup
    let status: GroupStatus?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var iconSize: CGFloat
    @ScaledMetric private var symbolSize: CGFloat

    init(group: SettingsGroup, status: GroupStatus?) {
        self.group = group
        self.status = status
        #if os(macOS)
        let size: CGFloat = 22
        #else
        let size: CGFloat = 30
        #endif
        _iconSize = ScaledMetric(wrappedValue: size)
        _symbolSize = ScaledMetric(wrappedValue: size * 0.52)
    }

    var body: some View {
        // At the largest sizes the icon would leave too little room for the words.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Image(systemName: group.systemImage)
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize)
                .background(group.color.gradient, in: .rect(cornerRadius: iconSize * 0.27))
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text(group.title)
                    Spacer(minLength: 8)
                    statusText
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.title)
                    statusText
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusText: some View {
        if let status {
            HStack(spacing: 4) {
                if status.needsAttention {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Needs attention")
                }
                Text(status.text).foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }
}

#if os(macOS)
/// A Settings window shows the back button in a row of its own, below the title.
/// `windowToolbarStyle` doesn't change that there.
private struct UnifiedToolbar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Marker() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        override func viewDidMoveToWindow() { window?.toolbarStyle = .unified }
    }
}
#endif
