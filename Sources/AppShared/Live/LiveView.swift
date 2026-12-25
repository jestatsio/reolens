import SwiftUI

/// Live: all cameras of the home as pictures. Goes inside a `NavigationStack`.
public struct LiveView: View {
    private let addCamera: () -> Void
    private let manageCameras: (() -> Void)?

    @Environment(CameraStore.self) private var store

    /// - Parameter manageCameras: Shows the list of cameras. Nil where it is on
    ///   screen already.
    public init(addCamera: @escaping () -> Void, manageCameras: (() -> Void)? = nil) {
        self.addCamera = addCamera
        self.manageCameras = manageCameras
    }

    public var body: some View {
        if store.camerasAreMissing {
            UnreadableCameraListView().navigationTitle("Live")
        } else if store.cameras.isEmpty {
            NoCamerasView(addCamera: addCamera).navigationTitle("Live")
        } else {
            CameraGridView(content: .home(addCamera: addCamera, manageCameras: manageCameras))
                .connecting(store.orderedCameras().compactMap { store.session(for: $0.id) })
        }
    }
}
