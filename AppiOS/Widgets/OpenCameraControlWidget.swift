import WidgetKit
import SwiftUI
import AppIntents
import AppShared

/// 0.5.0 Theme A1 — Control Center widget. One-tap opens
/// the configured camera's live view in the main app via the
/// `OpenControlCameraIntent` declared in
/// `Sources/AppShared/AppIntents/CameraIntents.swift`.
///
/// The intent only carries the camera's UUID and channel; no
/// credentials cross the intent boundary. AGENTS.md §11, §16.
public struct OpenCameraControlWidget: ControlWidget {

    public static let kind = "io.reolens.controlWidget.openCamera"

    public init() {}

    public var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(
            kind: Self.kind,
            provider: OpenCameraControlProvider()
        ) { value in
            ControlWidgetButton(action: OpenControlCameraIntent(cameraID: value.cameraID, channel: value.channel)) {
                Label(value.cameraName, systemImage: "video.fill")
            }
        }
        .displayName("Open Reolens Camera")
        .description("Jump straight into a Reolink camera's live view.")
    }
}

/// Value carried from the provider to the widget body. Plain struct
/// — iOS 26's `ControlValueProvider` accepts any `Sendable` type as
/// the associated `Value`; there is no `ControlValue` protocol.
public struct OpenCameraControlValue: Sendable {
    public let cameraID: UUID?
    public let channel: Int?
    public let cameraName: String

    public init(cameraID: UUID?, channel: Int?, cameraName: String) {
        self.cameraID = cameraID
        self.channel = channel
        self.cameraName = cameraName
    }
}

public struct OpenCameraControlProvider: AppIntentControlValueProvider {
    public init() {}

    public func previewValue(configuration: SelectCameraIntent) -> OpenCameraControlValue {
        OpenCameraControlValue(cameraID: nil, channel: nil, cameraName: "Reolens")
    }

    public func currentValue(configuration: SelectCameraIntent) async throws -> OpenCameraControlValue {
        let snap = SharedContainer.readLatestSnapshots().camera(configuration.camera?.id)
        return OpenCameraControlValue(
            cameraID: snap?.cameraID,
            channel: snap?.channel,
            cameraName: snap?.cameraName ?? (configuration.camera == nil ? "Reolens" : "No Camera")
        )
    }
}
