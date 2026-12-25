import SwiftUI
import AppShared

/// 0.5.0 — Host for a single-camera-in-its-own-window scene, used by
/// the macOS secondary `WindowGroup(for: ReolensScene.self)` and (on
/// iPad) the future Stage Manager multi-scene layout.
///
/// Resolves the `ReolensScene` enum to the corresponding live view —
/// `.camera(id:channel:)` shows the channel detail; `.main` reuses
/// `ContentView`; `.digest(day:)` (Theme A5) is reserved for a future
/// digest scene and currently bounces to `ContentView`. AGENTS.md §1
/// (platform parity): the same enum drives both macOS and iPadOS
/// scenes.
struct CameraSceneHost: View {
    let scene: ReolensScene

    var body: some View {
        switch scene {
        case .main:
            ContentView()
        case .camera(let id, let channel):
            CameraDetailView(selection: .channel(deviceID: id, channel: channel))
                // The main window opens alerts.
                .environment(\.opensAlerts, .none)
        case .digest:
            ContentView()
        case .clip(let id):
            // By ID, so that a window never goes on with the view of another clip.
            ClipWindow(id: id).id(id)
        }
    }
}
