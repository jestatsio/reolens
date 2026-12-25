import AppIntents
import Foundation
import AppShared

/// Widget configuration intent — pick which camera the widget shows.
/// Used by both `WidgetConfiguration` (Home Screen + Lock Screen
/// widgets) and `ControlWidgetConfiguration` (Control Center, iOS 26+)
/// — hence the dual conformance to `WidgetConfigurationIntent` and
/// `ControlConfigurationIntent`. iOS 26's `AppIntentControlValueProvider`
/// requires its `Configuration` associated type to conform to the
/// latter; without it the control widget fails to compile.
///
/// The intent stores only the camera's id. The widget timeline-
/// provider resolves that id against the App-Group snapshots file
/// at render time, so no credentials or network traffic ever cross
/// the intent boundary. AGENTS.md §11, §16.
public struct SelectCameraIntent: WidgetConfigurationIntent, ControlConfigurationIntent {
    public static let title: LocalizedStringResource = "Choose Camera"
    public static let description = IntentDescription("Pick which camera this widget should display.")

    @Parameter(title: "Camera")
    public var camera: CameraQueryEntity?

    public init() {}

    public init(camera: CameraQueryEntity?) {
        self.camera = camera
    }

    /// Both `WidgetConfigurationIntent` and `ControlConfigurationIntent`
    /// provide default `perform()` implementations; conforming to both
    /// without supplying one of our own leaves the compiler unable to
    /// pick. Both defaults return `NeverResult` and never run anyway
    /// (configuration intents never `perform` — they only carry the
    /// chosen parameters back to the widget timeline / control value
    /// provider), so the explicit no-op disambiguator is benign.
    public func perform() async throws -> Never {
        fatalError("SelectCameraIntent is a configuration intent — perform() should never be called.")
    }
}

/// A camera reference as seen by widgets / Shortcuts. Sourced from
/// the shared App-Group snapshots file — no Keychain reads, no
/// camera network traffic during enumeration.
public struct CameraQueryEntity: AppEntity {

    /// `LatestSnapshot.widgetID`, or up to 0.10 only its `cameraID`.
    public let id: String
    public let displayName: String

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Camera"
    public static let defaultQuery = CameraQuery()

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(displayName)")
    }

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

public struct CameraQuery: EntityQuery {

    public init() {}

    /// Leaves none out: without its last camera the choice would be empty, and
    /// the widget would show cameras that nobody chose.
    public func entities(for identifiers: [String]) async throws -> [CameraQueryEntity] {
        let snapshots = SharedContainer.readLatestSnapshots()
        return identifiers.map { CameraQueryEntity(id: $0, displayName: snapshots.camera($0)?.cameraName ?? "Removed Camera") }
    }

    public func suggestedEntities() async throws -> [CameraQueryEntity] {
        SharedContainer.readLatestSnapshots().sortedByName.map { CameraQueryEntity(id: $0.widgetID, displayName: $0.cameraName) }
    }
}
