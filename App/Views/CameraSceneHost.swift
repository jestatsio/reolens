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
                .environment(\.opensAlerts, false)
        case .digest:
            ContentView()
        }
    }
}

/// 0.5.0 — small wrapper around `@Environment(\.openWindow)` so the
/// sidebar context menus can stay agnostic about scene-routing. Lives
/// here next to the host so the value type and the opener move
/// together.
struct OpenInNewWindowButton: View {
    let scene: ReolensScene
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open in New Window", systemImage: "rectangle.badge.plus") {
            openWindow(value: scene)
        }
    }
}

