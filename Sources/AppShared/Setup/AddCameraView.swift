import SwiftUI

/// The add-camera sheet on Mac, iPhone and iPad: `AddCameraForm` with a title
/// and a button to leave.
///
/// Platform differences:
/// - Only iPhone and iPad have an inline title.
/// - Only the Mac needs a minimum sheet size.
public struct AddCameraView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CameraEntryDraft(displayName: "", host: "", port: "80", username: "admin")
    @State private var model = AddCameras()

    public init() {}

    public var body: some View {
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
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }
}
