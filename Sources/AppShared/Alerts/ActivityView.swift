import SwiftUI
import ReolinkAPI

/// Activity: the last 1,000 alerts of this device, delivered or silenced.
/// A tap opens the clip behind an alert, or live video while it is new.
/// Goes inside a `NavigationStack`.
///
/// One difference on the Mac: rows added on top push a scrolled list down there,
/// so new alerts wait behind a button until it is back at the top. On iPhone and
/// iPad it stays put.
public struct ActivityView: View {
    @Environment(CameraStore.self) private var store
    @State private var records: [NotificationRecord] = []
    @State private var loading = true
    @State private var unreadable = false
    @State private var filter = ActivityFeed.Filter()
    @State private var opened: ActivityFeed.Target?
    @State private var following: FollowRequest?
    @State private var showingClearConfirm = false
    /// Only ever true on the Mac, while the list is scrolled away from its top.
    @State private var holdsNew = false
    /// How many alerts that match the filter are held back.
    @State private var waiting = 0
    /// A new value starts the list anew, at its top. `ScrollPosition` can't do that on the Mac.
    @State private var listID = UUID()
    @State private var descriptions: [EventDescription] = []
    @State private var clips = AlertClips()
    #if os(iOS)
    @State private var width: CGFloat = 0
    @State private var sidebar: CGFloat = 0

    /// Of the cards on a wide iPad. The Mac's list has no cards and fills its window.
    private static let widest: CGFloat = 760
    /// Nil keeps the system's own.
    private var margin: CGFloat? { width > Self.widest + 40 ? (width - Self.widest) / 2 : nil }
    #endif

    private var history: NotificationHistory { store.places.alerts }
    /// The demo has no descriptions, and must not show or fetch the user's.
    private var isUsersHome: Bool { store.places.sample == nil }

    public init() {}

    public var body: some View {
        let shown = records.filter(filter.matches)
        // Keeps "now" and "Today" true while the list stays open.
        TimelineView(.everyMinute) { _ in
            List {
                ForEach(ActivityFeed.days(shown)) { day in
                    Section(header(for: day.day)) {
                        // In a stack, because of the `if` in `row`: without one view for
                        // each alert, the list builds all 1,000 rows at once.
                        ForEach(day.records) { record in HStack { row(for: record) } }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            // The list reaches under the sidebar.
            .contentMargins(.leading, margin.map { $0 + sidebar }, for: .scrollContent)
            .contentMargins(.trailing, margin, for: .scrollContent)
            #else
            .listStyle(.inset)
            // Anew for the first alerts. In a list that was empty, macOS gives them the
            // height of one line, which hides the camera and the time.
            .id(shown.isEmpty)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { _, away in
                holdsNew = away
                if !away { Task { await reload() } }
            }
            #endif
            // From the top, or a new filter hides its newest matches above the screen.
            .id(filter)
            .id(listID)
        }
        #if os(iOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading } action: { sidebar = $0 }
        #endif
        .overlay(alignment: .top) { if waiting > 0 { showNew } }
        // Over the list, so that pull to refresh works in an empty one too.
        .overlay { if shown.isEmpty { placeholder } }
        .navigationTitle("Activity")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            // No placement: a Mac sheet shows only the first `.primaryAction`.
            ToolbarItem { filterMenu }
            ToolbarItem { moreMenu }
        }
        .refreshable { await refresh() }
        .task {
            // Holds only the last few changes, so many alerts at once don't mean as many reloads.
            let changes = NotificationCenter.default.notifications(named: NotificationHistory.didChange, object: history)
            await reload()
            for await _ in changes { await reload() }
        }
        .task {
            guard isUsersHome else { return }
            let changes = NotificationCenter.default.notifications(named: EventDescriptions.didChange)
            descriptions = await EventDescriptions.shared.all()
            for await _ in changes { descriptions = await EventDescriptions.shared.all() }
        }
        // Also when the app comes back to an open Activity.
        .onActive { if isUsersHome { Task { await LateDescriptions.shared.fetch() } } }
        .navigationDestination(item: $opened) { target in
            CameraDetailView(selection: target.selection, recordingAt: target.clipAt)
                .id(target)
                // A tapped notification opens on the main screen. Here too, both would
                // search the hub at once, and it refuses the second.
                .environment(\.opensAlerts, .none)
        }
        .followScreen($following)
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
        let time = ActivityFeed.time(of: record)
        let description = descriptions.text(for: record)
        let label = ActivityFeed.spoken(record, description: description, time: time)
        let target = ActivityFeed.target(for: record, cameras: store.cameras)
        let row = ActivityRow(record: record, description: description, time: time) {
            // The clip that opens needs the camera for itself.
            AlertPicture(record: record, hasCamera: target != nil, clips: clips, isPaused: opened != nil || following != nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let target {
            let canFollow = target.clipAt != nil && canSearch(record.cameraID)
            Button {
                // Anew, because the alert may be a minute old by now.
                opened = ActivityFeed.target(for: record, cameras: store.cameras)
            } label: {
                row.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint(target.clipAt == nil ? "Opens live video." : "Opens the recording.")
            .contextMenu { if canFollow { FollowButton { follow(record) } } }
            if canFollow {
                FollowButton { follow(record) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        } else {
            row.accessibilityElement(children: .ignore).accessibilityLabel(label)
        }
    }

    private func canSearch(_ device: UUID) -> Bool { store.session(for: device).map { !$0.hasNoWebAPI } ?? false }

    /// That day on all cameras, starting with this alert.
    private func follow(_ record: NotificationRecord) {
        let sessions = store.orderedCameras().compactMap { store.session(for: $0.id) }.filter { !$0.hasNoWebAPI }
        var cameras = sessions.flatMap { session in
            CameraChannelKey.all(
                of: session.liveChannels, on: session.entry.id, named: session.entry.displayName,
                isOnlyDevice: sessions.count == 1
            )
        }
        var camera = cameras.first { $0.isCamera(record.cameraID, channel: record.channel) }
        if camera == nil {
            // Its hub hasn't said yet which cameras it has.
            let known = CameraChannelKey(deviceID: record.cameraID, channel: record.channel, label: record.cameraName)
            cameras.append(known)
            camera = known
        }
        following = FollowRequest(
            sessions: sessions, cameras: cameras, day: record.timestamp,
            alert: camera.map { FollowView.Alert(camera: $0, time: record.timestamp) }
        )
    }

    private var showNew: some View {
        Button("Show \(waiting) New Alert\(waiting == 1 ? "" : "s")", systemImage: "arrow.up") {
            // At its top the new list ends the waiting by itself.
            listID = UUID()
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .padding(8)
        // It appears by itself, away from where VoiceOver is.
        .onAppear { AccessibilityNotification.Announcement("New alerts are waiting.").post() }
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
                description: Text("New alerts aren't added until it can be read. Refresh to try again, or choose Clear All to start over.")
            )
        } else if records.isEmpty {
            ContentUnavailableView(
                "No alerts yet",
                systemImage: "bell.slash",
                description: Text("New alerts show up here, including silenced ones.")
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
            Picker("Seen", selection: $filter.kind) {
                Text("Everything").tag(DetectionType?.none)
                ForEach(kinds, id: \.self) { Label($0.pluralLabel, systemImage: $0.systemImage).tag(Optional($0)) }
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
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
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

    /// What was seen in the alerts of the list.
    private var kinds: [DetectionType] {
        let seen = Set(records.compactMap(\.kind))
        return DetectionType.allCases.filter(seen.contains)
    }

    private func refresh() async {
        await reload(all: true)
        clips.startOver()
        ClipPictures.shared.retryShown()
        if isUsersHome { await LateDescriptions.shared.fetch() }
    }

    private func reload(all: Bool = false) async {
        var loaded = await history.load()
        var held: [NotificationRecord] = []
        if holdsNew, !all {
            let listed = Set(records.map(\.id))
            held = loaded?.filter { !listed.contains($0.id) } ?? []
            loaded?.removeAll { !listed.contains($0.id) }
        }
        // Animated, or a scrolled list jumps when the first alert of a day adds a section on top.
        withAnimation(loading ? nil : .default) {
            records = loaded ?? []
            waiting = held.filter(filter.matches).count
            unreadable = loaded == nil
            loading = false
        }
    }
}

// MARK: - Row

struct ActivityRow<Picture: View>: View {
    let record: NotificationRecord
    var description: String?
    let time: String
    @ViewBuilder let picture: Picture

    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var pictureWidth: CGFloat { sizeClass == .compact ? 112 : 128 }
    #else
    private let pictureWidth: CGFloat = 128
    #endif

    var body: some View {
        // Beside the picture there is no room for the largest text.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            picture.frame(width: pictureWidth)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title)
                    .font(.headline)
                HStack(spacing: 6) {
                    Text("\(record.cameraName) · \(time)")
                    if record.tappedAt != nil {
                        Image(systemName: "hand.tap")
                    }
                    if record.source == .cloudKitSilentPush {
                        Image(systemName: record.source.systemImage)
                    }
                }
                .foregroundStyle(.secondary)
                .font(.subheadline)
                if let description {
                    Label(description, systemImage: "sparkles")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if record.deliveryStatus != .posted {
                    Label {
                        Text(record.deliveryStatus.userLabel).foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: record.deliveryStatus.systemImage).foregroundStyle(record.deliveryStatus.tint)
                    }
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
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
        case .throttledCooldown: return "Too Soon After Another"
        case .permissionDenied: return "Not Allowed by the System"
        case .perCameraMuted: return "Camera Muted"
        case .tagMuted: return "Event Type Muted"
        case .motionMutedGlobally: return "Motion Alerts Off"
        case .aiMutedGlobally: return "Detection Alerts Off"
        case .globallyDisabled: return "All Alerts Off"
        case .failed: return "Couldn't Be Shown"
        }
    }

    /// Long-form user-facing label.
    var userLabel: String {
        switch self {
        case .posted: return "Delivered"
        case .throttledCooldown: return "Not sent, too soon after the last alert"
        case .permissionDenied: return "Not allowed in system settings"
        case .perCameraMuted: return "Camera muted in Settings"
        case .tagMuted: return "Event type muted in Settings"
        case .motionMutedGlobally: return "Motion alerts are off"
        case .aiMutedGlobally: return "Detection alerts are off"
        case .globallyDisabled: return "Alerts are off"
        case .failed: return "Couldn't be shown"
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
        case .local: return "This Device"
        case .cloudKitSilentPush: return "Your Always-on Mac"
        case .digest: return "Daily Summary"
        case .test: return "Test"
        }
    }
}
