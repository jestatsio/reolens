import AppIntents
import AppShared
import SwiftUI
import WidgetKit

/// Extra-large widget: the latest saved picture from up to six cameras, chosen
/// with `SelectCamerasIntent`. A camera opens live in the app when it's tapped.
///
/// Reads everything from the App Group container: no network, no Keychain.
/// AGENTS.md §16. The same on iPhone, iPad and Mac, without exceptions.
public struct CamerasWidget: Widget {

    public static let kind = "io.reolens.widget.cameras"

    public init() {}

    public var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: SelectCamerasIntent.self, provider: CamerasProvider()) { entry in
            CamerasView(cameras: entry.cameras)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Cameras")
        .description("The latest saved picture from up to six cameras.")
        .supportedFamilies([.systemExtraLarge, .systemExtraLargePortrait])
    }
}

// MARK: - Choosing cameras

public struct SelectCamerasIntent: WidgetConfigurationIntent {
    public static let title: LocalizedStringResource = "Choose Cameras"
    public static let description = IntentDescription("Pick up to six cameras. Without a choice, the widget shows the first six by name.")

    @Parameter(title: "Cameras", size: 6)
    public var cameras: [CameraChannelEntity]?

    public init() {}
}

/// One camera, also inside a hub. `CameraQueryEntity` names only the hub.
public struct CameraChannelEntity: AppEntity {
    public let id: String  // `LatestSnapshot.widgetID`
    public let name: String

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Camera"
    public static let defaultQuery = CameraChannelQuery()

    public var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

public struct CameraChannelQuery: EntityQuery {
    public init() {}

    /// Leaves none out: without its last camera the choice would be empty, and
    /// the widget would show cameras that nobody chose.
    public func entities(for identifiers: [String]) async throws -> [CameraChannelEntity] {
        let snapshots = SharedContainer.readLatestSnapshots()
        return identifiers.map { id in
            CameraChannelEntity(id: id, name: snapshots.first { $0.widgetID == id }?.cameraName ?? "Removed Camera")
        }
    }

    public func suggestedEntities() async throws -> [CameraChannelEntity] {
        SharedContainer.readLatestSnapshots().sortedByName.map { CameraChannelEntity(id: $0.widgetID, name: $0.cameraName) }
    }
}

// MARK: - Timeline

struct CamerasEntry: TimelineEntry {
    struct Camera: Identifiable {
        let snapshot: SharedContainer.LatestSnapshot
        let picture: CGImage?
        var id: String { snapshot.widgetID }
    }

    let date: Date
    let cameras: [Camera]
}

struct CamerasProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CamerasEntry {
        CamerasEntry(date: .now, cameras: ["Driveway", "Front Door", "Garage", "Yard"].enumerated().map { channel, name in
            CamerasEntry.Camera(
                snapshot: .init(cameraID: UUID(), channel: channel, cameraName: name, lastUpdated: .now, imageRelativePath: nil, lastMotionAt: nil),
                picture: nil)
        })
    }

    func snapshot(for configuration: SelectCamerasIntent, in context: Context) async -> CamerasEntry {
        entry(for: configuration)
    }

    /// The app reloads the widgets after every picture it saves, and the ages count on by themselves.
    func timeline(for configuration: SelectCamerasIntent, in context: Context) async -> Timeline<CamerasEntry> {
        Timeline(entries: [entry(for: configuration)], policy: .never)
    }

    private func entry(for configuration: SelectCamerasIntent) -> CamerasEntry {
        let chosen = SharedContainer.readLatestSnapshots().chosen((configuration.cameras ?? []).map(\.id))
        let longestSide = chosen.count > 2 ? 700 : 1000  // the system refuses one of about 1.07 million pixels
        return CamerasEntry(date: .now, cameras: chosen.map { snapshot in
            let url = snapshot.imageRelativePath.flatMap { SharedContainer.snapshotImagesDirectory?.appending(path: $0) }
            return .init(snapshot: snapshot, picture: url.flatMap { SharedContainer.picture(at: $0, longestSide: longestSide) })
        })
    }
}

// MARK: - Views

struct CamerasView: View {
    let cameras: [CamerasEntry.Camera]
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if cameras.isEmpty {
            ContentUnavailableView("No Pictures Yet", systemImage: "video", description: Text("Open Reolens and look at a camera."))
        } else {
            let columns = cameras.map(\.snapshot).widgetColumns(isTall: family == .systemExtraLargePortrait)
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(Array(stride(from: 0, to: cameras.count, by: columns)), id: \.self) { start in
                    GridRow {
                        ForEach(cameras[start..<min(start + columns, cameras.count)]) { CameraCell(camera: $0) }
                    }
                }
            }
        }
    }
}

private struct CameraCell: View {
    let camera: CamerasEntry.Camera
    @Environment(\.widgetRenderingMode) private var renderingMode

    /// A tinted Home Screen paints the material and the text on it the same white.
    private var isFullColor: Bool { renderingMode == .fullColor }

    var body: some View {
        Link(destination: AppIntentFocus.Target.link(cameraID: camera.snapshot.cameraID, channel: camera.snapshot.channel)) {
            VStack(spacing: 0) {
                Color.clear
                    .overlay { picture }
                    .overlay(alignment: .bottom) { if isFullColor { strip.background(.regularMaterial) } }
                    .clipped()
                if !isFullColor { strip }
            }
            .clipShape(.rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .accessibilityElement(children: .combine)
        .privacySensitive()
    }

    @ViewBuilder private var picture: some View {
        if let picture = camera.picture {
            Image(decorative: picture, scale: 1)
                .resizable()
                .widgetAccentedRenderingMode(.fullColor)
                .scaledToFill()
        } else {
            Rectangle().fill(.quaternary)
            Image(systemName: "video.slash")
                .font(.title)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(camera.snapshot.cameraName)
                .fontWeight(.semibold)
            if camera.picture == nil {
                Text("No picture")
            } else {
                Text(.currentDate, format: .reference(to: camera.snapshot.lastUpdated, maxFieldCount: 1))
            }
        }
        .font(.caption)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}
