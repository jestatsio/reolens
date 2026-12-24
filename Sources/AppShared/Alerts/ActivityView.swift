import SwiftUI

/// Activity: the last 1,000 alerts of this device, delivered or silenced.
/// A tap opens the clip behind an alert, or live video while it is new.
/// Goes inside a `NavigationStack`.
///
/// One difference on the Mac: rows added on top push a scrolled list down there,
/// so new alerts wait until it is back at the top. On iPhone and iPad it stays put.
public struct ActivityView: View {
    @Environment(CameraStore.self) private var store
    @State private var records: [NotificationRecord] = []
    @State private var loading = true
    @State private var unreadable = false
    @State private var filter = ActivityFeed.Filter()
    @State private var opened: ActivityFeed.Target?
    @State private var showingClearConfirm = false
    /// Only ever true on the Mac, while the list is scrolled away from its top.
    @State private var holdsNew = false

    private let history = NotificationHistory.shared

    public init() {}

    public var body: some View {
        let shown = records.filter(filter.matches)
        // Keeps "5m ago" and "Today" true while the list stays open.
        TimelineView(.everyMinute) { _ in
            List {
                ForEach(ActivityFeed.days(shown)) { day in
                    Section(header(for: day.day)) {
                        ForEach(day.records) { row(for: $0) }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #else
            .listStyle(.inset)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { _, away in
                holdsNew = away
                if !away { Task { await reload() } }
            }
            #endif
        }
        // Over the list, so that pull to refresh works in an empty one too.
        .overlay { if shown.isEmpty { placeholder } }
        .navigationTitle("Activity")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { filterMenu }
            ToolbarItem(placement: .primaryAction) { moreMenu }
        }
        .refreshable { await reload(all: true) }
        .task {
            // Holds only the last few changes, so many alerts at once don't mean as many reloads.
            let changes = NotificationCenter.default.notifications(named: NotificationHistory.didChange, object: history)
            await reload()
            for await _ in changes { await reload() }
        }
        .navigationDestination(item: $opened) { target in
            CameraDetailView(selection: target.selection, recordingAt: target.clipAt)
                .id(target)
                // A tapped notification opens on the main screen. Here too, both would
                // search the hub at once, and it refuses the second.
                .environment(\.opensAlerts, .none)
        }
        .alert("Clear all alerts?", isPresented: $showingClearConfirm) {
            Button("Clear All", role: .destructive) {
                filter = .init()
                Task { await history.clear() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the list from this device. Recordings, cameras and notification settings stay as they are.")
        }
    }

    // MARK: - List

    @ViewBuilder
    private func row(for record: NotificationRecord) -> some View {
        let label = ActivityFeed.spoken(record, time: time(of: record, .wide))
        let row = ActivityRow(record: record, time: time(of: record, .abbreviated))
            .frame(maxWidth: .infinity, alignment: .leading)
        if let target = ActivityFeed.target(for: record, cameras: store.cameras) {
            Button {
                // Anew, because the alert may be a minute old by now.
                opened = ActivityFeed.target(for: record, cameras: store.cameras)
            } label: {
                row.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint(target.clipAt == nil ? "Opens live video." : "Opens the recording.")
        } else {
            row.accessibilityElement(children: .ignore).accessibilityLabel(label)
        }
    }

    private func time(of record: NotificationRecord, _ units: Date.RelativeFormatStyle.UnitsStyle) -> String {
        record.timestamp.formatted(.relative(presentation: .named, unitsStyle: units))
    }

    private func header(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .long, time: .omitted)
    }

    @ViewBuilder
    private var placeholder: some View {
        if loading {
            ProgressView()
        } else if unreadable {
            ContentUnavailableView(
                "Can't read past alerts",
                systemImage: "exclamationmark.triangle",
                description: Text("Refresh to try again, or choose Clear All to start a new list.")
            )
        } else if records.isEmpty {
            ContentUnavailableView(
                "No alerts yet",
                systemImage: "bell.slash",
                description: Text("Every alert from your cameras shows up here, including silenced ones.")
            )
        } else {
            ContentUnavailableView {
                Label("No matching alerts", systemImage: "line.3.horizontal.decrease")
            } actions: {
                Button("Show All") { filter = .init() }
            }
        }
    }

    // MARK: - Toolbar

    private var filterMenu: some View {
        Menu {
            Picker("Camera", selection: $filter.camera) {
                Text("All Cameras").tag(ActivityFeed.Camera.ID?.none)
                ForEach(ActivityFeed.cameras(in: records)) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker("Status", selection: $filter.status) {
                Text("Any Status").tag(NotificationRecord.DeliveryStatus?.none)
                ForEach(present(\.deliveryStatus), id: \.self) { Text($0.shortLabel).tag(Optional($0)) }
            }
            Picker("Source", selection: $filter.source) {
                Text("All Sources").tag(NotificationRecord.Source?.none)
                ForEach(present(\.source), id: \.self) { Text($0.shortLabel).tag(Optional($0)) }
            }
            if filter.isOn {
                Button("Show All") { filter = .init() }
            }
        } label: {
            Label("Filter", systemImage: filter.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .pickerStyle(.menu)
        .disabled(records.isEmpty)
        // Not a value: a toolbar button on iOS drops that.
        .accessibilityLabel(filter.isOn ? "Filter, on" : "Filter")
    }

    private var moreMenu: some View {
        Menu {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload(all: true) } }
            Button("Clear All…", systemImage: "trash", role: .destructive) { showingClearConfirm = true }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }

    /// The values that occur in the list, in the order they are declared.
    private func present<Value: CaseIterable & Hashable>(_ value: KeyPath<NotificationRecord, Value>) -> [Value] {
        let used = Set(records.map { $0[keyPath: value] })
        return Value.allCases.filter(used.contains)
    }

    private func reload(all: Bool = false) async {
        var loaded = await history.load()
        if holdsNew, !all {
            let listed = Set(records.map(\.id))
            loaded?.removeAll { !listed.contains($0.id) }
        }
        // Animated, or a scrolled list jumps when the first alert of a day adds a section on top.
        withAnimation(loading ? nil : .default) {
            records = loaded ?? []
            unreadable = loaded == nil
            loading = false
        }
    }
}

// MARK: - Row

struct ActivityRow: View {
    let record: NotificationRecord
    let time: String

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Beside the largest text the icons leave no room for a time.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout {
            Image(systemName: record.deliveryStatus.systemImage)
                .foregroundStyle(record.deliveryStatus.tint)
                .frame(minWidth: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title)
                HStack(spacing: 6) {
                    Text("\(record.cameraName) · \(time)")
                        .foregroundStyle(.secondary)
                    if record.tappedAt != nil {
                        Image(systemName: "hand.tap.fill").foregroundStyle(.tint)
                    }
                }
                .font(.caption)
                if record.deliveryStatus != .posted {
                    Text(record.deliveryStatus.userLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(record.deliveryStatus.tint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if record.source != .local {
                Image(systemName: record.source.systemImage)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Display helpers

extension NotificationRecord.DeliveryStatus {
    var systemImage: String {
        switch self {
        case .posted: return "checkmark.circle.fill"
        case .throttledCooldown: return "hourglass"
        case .permissionDenied: return "exclamationmark.shield.fill"
        case .perCameraMuted, .tagMuted, .motionMutedGlobally, .aiMutedGlobally, .globallyDisabled:
            return "bell.slash.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .posted: return .green
        case .throttledCooldown: return .orange
        case .permissionDenied, .failed: return .red
        case .perCameraMuted, .tagMuted, .motionMutedGlobally, .aiMutedGlobally, .globallyDisabled:
            return .secondary
        }
    }

    /// For the filter menu.
    var shortLabel: String {
        switch self {
        case .posted: return "Delivered"
        case .throttledCooldown: return "Throttled"
        case .permissionDenied: return "Permission off"
        case .perCameraMuted: return "Camera muted"
        case .tagMuted: return "Tag muted"
        case .motionMutedGlobally: return "Motion off"
        case .aiMutedGlobally: return "AI off"
        case .globallyDisabled: return "Notifications off"
        case .failed: return "Failed"
        }
    }

    /// Long-form user-facing label.
    var userLabel: String {
        switch self {
        case .posted: return "Delivered"
        case .throttledCooldown: return "Throttled, \(Int(AlertCooldown.interval))-second cooldown"
        case .permissionDenied: return "System permission off"
        case .perCameraMuted: return "Camera muted in Settings"
        case .tagMuted: return "AI tag muted in Settings"
        case .motionMutedGlobally: return "Motion notifications off"
        case .aiMutedGlobally: return "AI notifications off"
        case .globallyDisabled: return "Notifications disabled"
        case .failed: return "Failed to post"
        }
    }
}

extension NotificationRecord.Source {
    var systemImage: String {
        switch self {
        case .local: return "iphone"
        case .cloudKitSilentPush: return "icloud"
        case .digest: return "calendar"
        case .test: return "paperplane"
        }
    }

    var shortLabel: String {
        switch self {
        case .local: return "Local"
        case .cloudKitSilentPush: return "Relayed"
        case .digest: return "Digest"
        case .test: return "Test"
        }
    }
}
