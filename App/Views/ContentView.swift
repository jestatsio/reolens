import SwiftUI
import AppShared

/// The Mac's main window: the shared sidebar layout, and the commands of the
/// Camera menu.
struct ContentView: View {
    @Environment(CameraStore.self) private var store

    var body: some View {
        MainSplitView()
            .task { await HubHealth.shared.refresh() }
            .background(MainWindow())
            // ⌘1 to ⌘9. A number without a camera does nothing.
            .onReceive(NotificationCenter.default.publisher(for: .reolensSwitchToCamera)) { note in
                let cameras = store.allCameras
                guard let index = note.userInfo?["index"] as? Int, cameras.indices.contains(index) else { return }
                store.sidebarItem = .camera(cameras[index])
            }
            // ⌘R gets a new still picture of every camera.
            .onReceive(NotificationCenter.default.publisher(for: .reolensRefreshLiveTiles)) { _ in
                Task { await CameraPreviewPrefetcher.shared.sweepNow() }
            }
    }
}
