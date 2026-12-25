import SwiftUI

/// The add-camera sheet on Mac, iPhone and iPad: `AddCameraForm` with a title
/// and a button to leave.
///
/// Platform differences:
/// - Only iPhone and iPad have an inline title.
/// - Only the Mac needs a minimum sheet size.
///
/// In the demo it says that there is no adding, and looks for no cameras.
public struct AddCameraView: View {
    @Environment(CameraStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CameraEntryDraft(displayName: "", host: "", port: "80", username: "admin")
    @State private var model = AddCameras()

    public init() {}

    public var body: some View {
        Group {
            if store.places.sample != nil {
                DemoNotice("You can't add a camera to the demo.", showsCancel: true)
            } else {
                form
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    private var form: some View {
        NavigationStack {
            AddCameraForm(model: model, draft: $draft) { _ in dismiss() }
                .navigationTitle("Add Camera")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        // Some cameras can be saved while others still need a password.
                        Button(model.added.isEmpty ? "Cancel" : "Done") { dismiss() }
                    }
                }
        }
    }
}
