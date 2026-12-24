import SwiftUI
import AppShared

/// iPhone navigation paradigm: four tabs, each its own `NavigationStack`
/// so deep links into a tab don't get wiped when the user switches
/// elsewhere.
///
/// The Live tab takes a `NavigationPath` binding so an "Open Camera"
/// Shortcut/Siri intent can route directly to a camera's detail view
/// when the app launches in response to the intent. Other tabs keep
/// their default-managed stacks.
struct iPhoneTabShell: View {
    @Environment(CameraStore.self) private var store

    enum Tab: Hashable {
        case live
        case recordings
        case devices
        case settings
    }

    @State private var selectedTab: Tab = .live
    @State private var liveTabPath = NavigationPath()
    /// 0.6.0 — set after the first appear's restoration logic has
    /// run so a re-render of the shell (which happens on every
    /// `store.cameras` change) doesn't keep re-pushing the same
    /// camera onto the path.
    @State private var restoredLastCamera: Bool = false

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack(path: $liveTabPath) {
                LivePlaceholderView()
                    .navigationTitle("Live")
                    .navigationDestination(for: CameraEntry.self) { entry in
                        CameraDetailView(selection: .device(entry.id))
                            // Remember this as the last-viewed camera so a
                            // future cold launch lands here. On appear, not on
                            // push, to catch both taps and alerts.
                            .onAppear { store.preferences.lastViewedCameraID = entry.id }
                            // An alert can replace one camera with another in
                            // place. Without an identity, the new camera keeps
                            // the old one's recordings. Outside `onAppear`, so
                            // the new camera is remembered too.
                            .id(entry.id)
                    }
                    // One camera of a hub, from the rows in the Live tab.
                    .navigationDestination(for: CameraChannelTarget.self) { target in
                        CameraDetailView(
                            selection: .channel(deviceID: target.deviceID, channel: target.channel),
                            recordingAt: target.recordingAt
                        )
                            .onAppear { store.preferences.lastViewedCameraID = target.deviceID }
                            // Same as above.
                            .id(target)
                    }
            }
            // This shell opens a new screen for each alert with a recording.
            .environment(\.opensAlerts, .live)
            .tabItem { Label("Live", systemImage: "play.rectangle.fill") }
            .tag(Tab.live)

            NavigationStack {
                RecordingsPlaceholderView()
                    .navigationTitle("Recordings")
            }
            .tabItem { Label("Recordings", systemImage: "clock.arrow.circlepath") }
            .tag(Tab.recordings)

            NavigationStack {
                DevicesPlaceholderView()
                    .navigationTitle("Devices")
            }
            .tabItem { Label("Devices", systemImage: "video.fill") }
            .tag(Tab.devices)

            NavigationStack {
                SettingsPlaceholderView()
                    .navigationTitle("Settings")
            }
            .tabItem { Label("Settings", systemImage: "gear") }
            .tag(Tab.settings)
        }
        // 0.7.0 — surface "Hub offline — notifications paused" above the
        // tabs when the always-on Hub's heartbeat goes stale. Collapses
        // to zero height in every other state.
        .safeAreaInset(edge: .top) { HubOfflineBanner() }
        .task {
            // 0.6.0 — restore the most-recently-viewed camera on
            // cold launch. App-Intent navigation (Open Camera Siri
            // shortcut, notification tap, recording tap) takes
            // precedence because its destination is more specific
            // than "wherever you were last". `restoredLastCamera`
            // gates this so a SwiftUI re-render doesn't keep
            // pushing the same entry onto the stack.
            guard !restoredLastCamera else { return }
            restoredLastCamera = true
            guard store.pendingIntentNavigation == nil,
                  let lastID = store.preferences.lastViewedCameraID,
                  let entry = store.cameras.first(where: { $0.id == lastID }) else { return }
            selectedTab = .live
            liveTabPath.append(entry)
        }
        .onChange(of: store.pendingIntentNavigation) { _, target in
            guard let target else { return }
            switch target {
            case .liveCamera(let deviceID):
                guard let entry = store.cameras.first(where: { $0.id == deviceID })
                else { break }
                // Switch to Live and push the camera detail. Reset the
                // path first so the user lands on the new camera at
                // depth 1, not stacked on whatever they were viewing.
                selectedTab = .live
                liveTabPath = NavigationPath()
                liveTabPath.append(entry)
            case .liveChannel(let deviceID, let channel):
                openChannel(CameraChannelTarget(deviceID: deviceID, channel: channel))
            case .recording(let deviceID, let channel, let at):
                // Taken out of the store, or it plays again when the iPad's
                // layout takes over from this one.
                _ = store.consumePendingRecordingScroll(deviceID: deviceID, channel: channel)
                openChannel(CameraChannelTarget(deviceID: deviceID, channel: channel, recordingAt: at))
            case .digest:
                // 0.5.0 Theme A5 — digest tap shows the
                // `DigestDetailView` sheet bound at the app
                // entry point (`ReolensiOSApp` watches
                // `store.pendingDigestDay`). Nothing to do here
                // — the sheet binding takes care of presentation
                // independently of the tab shell.
                break
            }
            store.pendingIntentNavigation = nil
        }
    }

    /// Straight to the camera that raised the alert, also while its hub still
    /// connects.
    private func openChannel(_ target: CameraChannelTarget) {
        guard store.cameras.contains(where: { $0.id == target.deviceID }) else { return }
        selectedTab = .live
        liveTabPath = NavigationPath()
        liveTabPath.append(target)
    }
}
