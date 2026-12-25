import SwiftUI

/// Settings > Cameras.
struct CamerasSettings: View {
    @Environment(CameraStore.self) private var store

    @MainActor static func status(store: CameraStore) -> GroupStatus? { nil }

    var body: some View {
        Section {
            if !store.camerasAreMissing {
                LabeledContent("Configured", value: "\(store.allCameras.count)")
            }
            if store.cameras.isEmpty {
                Text(store.camerasAreMissing
                    ? UnreadableCameraListView.message
                    : "Add a camera to your list first. It syncs to your other Apple devices via iCloud.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
