import WidgetKit
import SwiftUI

/// `@main` entry point for the Reolens widget extensions on both
/// platforms (targets `ReolensiOSWidgets` and `ReolensMacWidgets`).
///
/// Holds every Reolens widget surface:
///
///   - `CameraSnapshotWidget` — Home Screen / desktop, configurable,
///     latest snapshot.
///   - `CamerasWidget` — Home Screen / desktop, extra large, configurable,
///     latest pictures of up to six cameras.
///   - `LastMotionWidget` — Lock Screen accessory family on iPhone and
///     iPad, desktop on Mac.
///   - `MotionDigestWidget` — Home Screen / desktop, daily-digest summary.
///   - `OpenCameraControlWidget` — Control Center.
///   - `MotionEventActivityWidget` — in-flight motion event Live
///     Activity (Lock Screen + Dynamic Island).
///
/// All read from the shared App Group (`group.com.reolens.Reolens`).
/// No network, no Keychain. AGENTS.md §16.
///
/// `#if os(iOS)`: the Live Activity is iPhone and iPad only for now, and
/// its file is left out of the Mac target.
@main
struct ReolensWidgetsBundle: WidgetBundle {

    @WidgetBundleBuilder
    var body: some Widget {
        CameraSnapshotWidget()
        CamerasWidget()
        LastMotionWidget()
        MotionDigestWidget()
        OpenCameraControlWidget()
        #if os(iOS)
        MotionEventActivityWidget()
        #endif
    }
}
