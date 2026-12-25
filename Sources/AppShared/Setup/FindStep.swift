import SwiftUI

/// Finds the first camera and signs in to it, with the form of Add Camera.
struct FindStep: View {
    @Environment(AppHome.self) private var home
    @Environment(CameraStore.self) private var store
    @State private var draft = CameraEntryDraft(displayName: "", host: "", port: "80", username: "admin")
    @State private var model = AddCameras()

    var body: some View {
        let locked = home.facts().needPassword
        AddCameraForm(model: model, draft: $draft, setup: .init(
            skipTitle: model.added.isEmpty ? "Skip" : "Continue",
            skip: { model.added.isEmpty ? home.goOn(from: .find, home.facts()) : showVideo() },
            needPassword: locked,
            enterPasswords: { home.setupPath = [.passwords] }
        )) { _ in showVideo() }
    }

    /// Of the camera that the form chose to show first.
    private func showVideo() {
        let chosen = store.selection?.deviceID
        guard let id = model.added.first(where: { $0 == chosen }) ?? model.added.first else { return }
        home.added(id)
    }
}
