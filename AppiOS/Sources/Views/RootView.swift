import SwiftUI
import AppShared

/// The main window. An iPhone always has four tabs, at any window size: a large
/// one turned sideways would otherwise change to the sidebar, which closes
/// fullscreen video. An iPad has the sidebar, and the tabs while its window is
/// narrow. The section and the open camera are in the store, so they stay.
struct RootView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .phone || sizeClass == .compact {
            MainTabView()
        } else {
            MainSplitView()
        }
    }
}

private struct MainTabView: View {
    @Environment(CameraStore.self) private var store
    @State private var showsAddCamera = false

    var body: some View {
        @Bindable var store = store
        TabView(selection: $store.section) {
            Tab("Live", systemImage: "play.rectangle.fill", value: AppSection.live) {
                NavigationStack(path: $store.livePath) {
                    CameraList(isSidebar: false) { showsAddCamera = true }
                        .navigationTitle("Live")
                        .navigationDestination(for: SidebarItem.self) { item in
                            if case .camera(let camera) = item {
                                CameraDetailView(selection: camera)
                                    // An alert can put another camera in this one's place,
                                    // which would keep its recordings.
                                    .id(camera)
                            }
                        }
                }
            }
            Tab("Activity", systemImage: "bell.fill", value: AppSection.activity) {
                NavigationStack { AppSectionView(section: .activity) }
            }
            Tab("Recordings", systemImage: "clock.arrow.circlepath", value: AppSection.recordings) {
                NavigationStack { AppSectionView(section: .recordings) }
            }
            Tab("Settings", systemImage: "gear", value: AppSection.settings) {
                NavigationStack { AppSectionView(section: .settings) }
            }
        }
        .safeAreaInset(edge: .top) { HubOfflineBanner() }
        .sheet(isPresented: $showsAddCamera) { AddCameraView() }
    }
}
