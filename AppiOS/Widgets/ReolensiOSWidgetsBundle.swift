import WidgetKit
import SwiftUI

/// `@main` entry point for the Reolens iOS WidgetKit + ActivityKit
/// extension (target `ReolensiOSWidgets`).
///
/// Holds every Reolens widget surface:
///
///   - `CameraSnapshotWidget` — Home Screen, configurable, latest
///     snapshot.
///   - `LastMotionWidget` — Lock Screen accessory family.
///   - `MotionDigestWidget` — Home Screen, daily-digest summary.
///   - `OpenCameraControlWidget` — Control Center.
///   - `MotionEventActivityWidget` — in-flight motion event Live
///     Activity (Lock Screen + Dynamic Island).
///
/// All read from the shared App Group (`group.com.reolens.Reolens`).
/// No network, no Keychain. AGENTS.md §16.
@main
struct ReolensiOSWidgetsBundle: WidgetBundle {

    @WidgetBundleBuilder
    var body: some Widget {
        CameraSnapshotWidget()
        LastMotionWidget()
        MotionDigestWidget()
        OpenCameraControlWidget()
        MotionEventActivityWidget()
    }
}
