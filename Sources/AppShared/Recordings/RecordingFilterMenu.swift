import ReolinkAPI
import SwiftUI

/// The one Filter menu of Recordings, with Refresh, and `more` at its end.
struct RecordingFilterMenu<More: View>: View {
    @Binding private var filter: RecordingFilter
    private let cameras: [CameraChannelKey]
    private let bookmarks: Int
    private let refresh: () -> Void
    private let more: More
    @Environment(CameraStore.self) private var store: CameraStore?

    /// `cameras` is empty in one camera's own Recordings.
    init(
        filter: Binding<RecordingFilter>, cameras: [CameraChannelKey], bookmarks: Int, refresh: @escaping () -> Void,
        @ViewBuilder more: () -> More
    ) {
        self._filter = filter
        self.cameras = cameras
        self.bookmarks = bookmarks
        self.refresh = refresh
        self.more = more()
    }

    var body: some View {
        Menu {
            Section("What was seen") {
                Toggle("Everything", isOn: Binding { filter.kinds.isEmpty } set: { _ in filter.kinds = [] })
                kinds([.person, .vehicle, .pet])
                Menu("More") { kinds([.face, .packageDelivery, .visitor]) }
            }
            if !cameras.isEmpty {
                Section("Camera") {
                    Toggle("All Cameras", isOn: Binding { filter.cameras.isEmpty } set: { _ in filter.cameras = [] })
                    Menu("Choose Cameras…") {
                        ForEach(cameras, id: \.self) { camera in
                            Toggle(camera.label, isOn: Binding { filter.shows(camera) } set: { filter.show(camera, $0) })
                        }
                    }
                }
            }
            // The demo's clips can't be bookmarked.
            if store?.places.sample == nil {
                Section {
                    Toggle("Bookmarks Only (\(bookmarks))", isOn: $filter.bookmarksOnly)
                        .disabled(bookmarks == 0 && !filter.bookmarksOnly)
                }
            }
            Section {
                if filter.isOn {
                    Button("Show All") { filter = RecordingFilter() }
                }
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
            }
            more
        } label: {
            Label("Filter", systemImage: filter.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        // Not a value: a toolbar button on iOS drops that.
        .accessibilityLabel(filter.menuLabel)
        .help("Choose which recordings to show.")
    }

    private func kinds(_ kinds: [DetectionType]) -> some View {
        ForEach(kinds, id: \.self) { kind in
            Toggle(kind.pluralLabel, isOn: Binding { filter.kinds.contains(kind) } set: { isOn in
                if isOn { filter.kinds.insert(kind) } else { filter.kinds.remove(kind) }
            })
        }
    }
}

extension RecordingFilterMenu where More == EmptyView {
    init(filter: Binding<RecordingFilter>, cameras: [CameraChannelKey], bookmarks: Int, refresh: @escaping () -> Void) {
        self.init(filter: filter, cameras: cameras, bookmarks: bookmarks, refresh: refresh) { EmptyView() }
    }
}

extension RecordingFilter {
    var menuLabel: String { isOn ? "Filter, on" : "Filter" }

    /// Whether this camera was chosen by itself.
    func shows(_ camera: CameraChannelKey) -> Bool {
        cameras.contains { $0.isCamera(camera.deviceID, channel: camera.channel) }
    }

    mutating func show(_ camera: CameraChannelKey, _ isOn: Bool) {
        // It can have been chosen under an older name.
        cameras = cameras.filter { !$0.isCamera(camera.deviceID, channel: camera.channel) }
        if isOn { cameras.insert(camera) }
    }
}

extension DetectionType {
    /// For filters.
    var pluralLabel: String {
        switch self {
        case .motion: "Motion"
        case .person: "People"
        case .vehicle: "Vehicles"
        case .pet: "Animals"
        case .face: "Faces"
        case .packageDelivery: "Packages"
        case .visitor: "Visitors"
        case .other: "Other"
        }
    }
}
