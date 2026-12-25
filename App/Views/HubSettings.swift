import SwiftUI
import AppShared

/// Settings > Advanced on the Mac: the hub, the menu bar and opening at login. Only
/// a Mac can watch cameras all day, so the other devices have nothing like it.
struct HubSettings: View {
    @AppStorage(MenuBarController.menuBarModeKey) private var menuBarMode: Bool = false
    @AppStorage(MenuBarController.launchAtLoginKey) private var launchAtLogin: Bool = false
    @AppStorage(AppPreferences.runAsHubKey) private var runAsHub: Bool = false
    @State private var hubEngine: HubEngine?
    @Environment(CameraStore.self) private var store

    var body: some View {
        hubSection
            .onAppear { hubEngine = HubController.shared.activeEngine }
        menuBarSection
    }

    /// Makes this Mac the one that connects to every camera and sends motion events to
    /// the user's own iCloud, also after the window is closed.
    private var hubSection: some View {
        Section("Reolens Hub") {
            Toggle("Run this Mac as a Reolens Hub", isOn: $runAsHub)
                .onChange(of: runAsHub) { _, newValue in
                    HubController.shared.setRunAsHub(newValue, store: store)
                    hubEngine = HubController.shared.activeEngine
                }
            Text("New in 0.7.0. Pick one Mac (a Mac mini is ideal) as your Hub — it watches every camera and relays motion to your iPhone and iPad using your own iCloud, no Reolens server. It keeps watching after you close the window; turn on “Launch at login” to have it start automatically. Turn it off here anytime.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if runAsHub, let engine = hubEngine {
                hubStatusLine(engine)
            }
        }
    }

    /// Live "watching N of M cameras" status plus a callout for any
    /// camera whose password isn't on this Mac (so the gap is visible
    /// and fixable, never silent — AGENTS.md §4). Reads the `@Observable`
    /// `HubEngine` held in `@State`, so it refreshes as cameras connect.
    @ViewBuilder
    private func hubStatusLine(_ engine: HubEngine) -> some View {
        let total = engine.configuredCameraCount
        Label(
            "Watching \(engine.hostedCameraCount) of \(total) camera\(total == 1 ? "" : "s")",
            systemImage: "dot.radiowaves.left.and.right"
        )
        .font(.caption.weight(.medium))
        .foregroundStyle(.green)
        if !engine.unhostableCameraNames.isEmpty {
            let names = engine.unhostableCameraNames.map { "“\($0)”" }.joined(separator: ", ")
            let one = engine.unhostableCameraNames.count == 1
            Label(
                "\(names) \(one ? "has" : "have") no password on this Mac — enter \(one ? "it" : "them") on this Mac to include \(one ? "it" : "them").",
                systemImage: "exclamationmark.triangle"
            )
            .font(.caption)
            .foregroundStyle(.orange)
        }
    }

    private var menuBarSection: some View {
        Section("Run in the menu bar") {
            Toggle("Run in the menu bar when closed", isOn: $menuBarMode)
                .onChange(of: menuBarMode) { _, newValue in
                    if newValue {
                        MenuBarController.shared.install(store: store)
                    } else {
                        MenuBarController.shared.uninstall()
                        if launchAtLogin {
                            launchAtLogin = false
                            MenuBarController.shared.setLaunchAtLogin(false)
                        }
                    }
                }
            Text("New in 0.4.0. Closing the window keeps Reolens running in the menu bar so motion notifications keep firing. Quit from the menu bar item to fully stop the app.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Launch at login", isOn: $launchAtLogin)
                .disabled(!menuBarMode)
                .onChange(of: launchAtLogin) { _, newValue in
                    MenuBarController.shared.setLaunchAtLogin(newValue)
                }
            Text("Reolens starts in the menu bar at login so events from the moment you sit down at the Mac aren't missed.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}
