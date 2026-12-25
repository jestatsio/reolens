import SwiftUI
import AppShared

struct ContentView: View {
    @Environment(CameraStore.self) private var store
    @State private var showingAddCamera = false

    var body: some View {
        // Sidebar visibility is driven by the native toolbar toggle that
        // `SidebarCommands()` installs in `ReolensApp`; we don't need to
        // own a `columnVisibility` binding anymore since nothing else in
        // the app drives that state.
        NavigationSplitView {
            CameraListView(showingAddCamera: $showingAddCamera)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280)
        } detail: {
            // 0.5.1 — force the detail pane to rebuild whenever the
            // sidebar selection changes. Without an explicit identity,
            // SwiftUI reuses `ChannelDetailView.@State pane` across
            // (Camera A → Camera B) switches, so the user would see the
            // previous channel's tab + still-streaming player while the
            // new channel was selected. The user's explicit ask is for
            // the detail to land on Live every time a row is clicked.
            detailContent
                .id(store.selection)
        }
        // 0.7.0 — "Hub offline — notifications paused" banner for a Mac
        // that is NOT the Hub (or whose Hub went stale). Zero height in
        // every non-outage state.
        .safeAreaInset(edge: .top) { HubOfflineBanner() }
        .task { await HubHealth.shared.refresh() }
        .background(MainWindow())
        .sheet(isPresented: $showingAddCamera) {
            AddCameraView()
        }
        .onReceive(NotificationCenter.default.publisher(for: .reolensSwitchToCamera)) { note in
            // 0.6.1 — ⌘1..⌘9 jumps to the n-th camera in the sidebar.
            // The Camera menu posts this with userInfo["index"] as a
            // zero-based Int; we bounds-check against the live list
            // so an out-of-range key is a no-op (better than a beep
            // and no feedback).
            let cameras = store.allCameras
            guard let index = note.userInfo?["index"] as? Int, cameras.indices.contains(index) else { return }
            store.selection = cameras[index]
        }
        .onReceive(NotificationCenter.default.publisher(for: .reolensRefreshLiveTiles)) { _ in
            // 0.6.1 — ⌘R refreshes every camera's snapshot through the
            // shared prefetcher. Reuses the existing background sweep
            // path so this menu item doesn't introduce a parallel
            // refresh codepath.
            Task { await CameraPreviewPrefetcher.shared.sweepNow() }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if let selection = store.selection {
            CameraDetailView(selection: selection)
        } else if store.camerasAreMissing {
            UnreadableCameraListView()
        } else {
            EmptyDetailView(showingAddCamera: $showingAddCamera)
        }
    }
}

struct EmptyDetailView: View {
    @Binding var showingAddCamera: Bool

    var body: some View {
        ContentUnavailableView {
            Label("No device selected", systemImage: "video.slash")
        } description: {
            Text("Add a Reolink camera, NVR, or Home Hub to begin.")
        } actions: {
            Button("Add Device…") { showingAddCamera = true }
                .buttonStyle(.borderedProminent)
        }
    }
}
