import SwiftUI

/// The main window of the Mac, and of an iPad unless its window is narrow: the
/// sections and cameras in a sidebar, and what is chosen beside it.
///
/// Platform difference: the Mac has no Settings section, because it has a
/// Settings window.
public struct MainSplitView: View {
    @Environment(CameraStore.self) private var store
    @State private var showsAddCamera = false

    public init() {}

    public var body: some View {
        NavigationSplitView {
            CameraList(isSidebar: true) { showsAddCamera = true }
                .navigationSplitViewColumnWidth(min: 220, ideal: 280)
        } detail: {
            NavigationStack {
                if store.section != .live {
                    AppSectionView(section: store.section)
                } else if let selection = store.selection {
                    CameraDetailView(selection: selection)
                } else if store.camerasAreMissing {
                    UnreadableCameraListView()
                } else {
                    NoCamerasView { showsAddCamera = true }
                }
            }
            // A new choice starts with a fresh screen: live video of the camera, or
            // the section's first page. Otherwise a camera would keep the pane and
            // the stream of the one before.
            .id(store.sidebarItem)
        }
        .safeAreaInset(edge: .top) { HubOfflineBanner() }
        .sheet(isPresented: $showsAddCamera) { AddCameraView() }
        // At launch, after the open camera was removed here or on another device, and when an iPad window with the
        // plain list gets wider.
        .onChange(of: showsNoCamera, initial: true) {
            if showsNoCamera { store.openFirstCamera() }
        }
    }

    private var showsNoCamera: Bool {
        store.section == .live && store.selection == nil && !store.cameras.isEmpty
    }
}

/// The first page of every section but Live. Goes inside a `NavigationStack`.
public struct AppSectionView: View {
    private let section: AppSection
    @Environment(CameraStore.self) private var store

    public init(section: AppSection) { self.section = section }

    public var body: some View {
        switch section {
        case .live:
            EmptyView()
        case .activity:
            ActivityView()
        case .recordings:
            recordings
                .navigationTitle("Recordings")
                .toolbarTitleDisplayMode(.inline)
        case .settings:
            #if os(iOS)
            if store.places.sample == nil {
                SettingsView()
            } else {
                DemoNotice("Settings are for your own cameras.")
            }
            #else
            EmptyView()
            #endif
        }
    }

    @ViewBuilder
    private var recordings: some View {
        if store.camerasAreMissing {
            UnreadableCameraListView()
        } else if store.cameras.isEmpty {
            ContentUnavailableView(
                "No Cameras",
                systemImage: "clock.arrow.circlepath",
                description: Text("Recordings show up here once you add a camera.")
            )
        } else {
            let sessions = store.orderedCameras().compactMap { store.session(for: $0.id) }
            AllRecordingsView(sessions: sessions, places: store.places)
                .connecting(sessions)
        }
    }
}

extension View {
    /// Connects these cameras while the view is shown, because it can be the first
    /// screen that needs them. A camera that refused its password isn't asked again.
    /// One without a web API, often a battery camera, may go on sleeping.
    func connecting(_ sessions: [CameraSession]) -> some View {
        task(id: sessions.map { ObjectIdentifier($0) }) {
            await withTaskGroup { group in
                for session in sessions where session.entry.controlTransport != .baichuan {
                    group.addTask { await session.connect() }
                }
            }
        }
    }
}
