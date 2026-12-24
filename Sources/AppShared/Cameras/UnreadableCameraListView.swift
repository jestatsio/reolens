import SwiftUI

/// Shown in place of "add your first camera" while `CameraStore.camerasAreMissing`.
public struct UnreadableCameraListView: View {
    static let message = "Your cameras are still there, but the list can't be read right now."

    @Environment(CameraStore.self) private var store

    public init() {}

    public var body: some View {
        ContentUnavailableView {
            Label("Camera List Unavailable", systemImage: "exclamationmark.icloud")
        } description: {
            Text(Self.message)
        } actions: {
            Button("Try Again") { store.reloadFromStorageIfChanged() }
                .buttonStyle(.borderedProminent)
        }
    }
}

public extension View {
    /// Says that a change to the camera list couldn't be saved.
    func cameraListSaveAlert(isPresented: Binding<Bool>) -> some View {
        alert("Couldn't save the camera list", isPresented: isPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Nothing was changed. Try again in a moment.")
        }
    }
}
