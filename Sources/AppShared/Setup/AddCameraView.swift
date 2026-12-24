import SwiftUI

/// The add-camera sheet on Mac, iPhone and iPad: `AddCameraForm` with a title
/// and a Cancel button.
///
/// Platform differences:
/// - Only iPhone and iPad have an inline title.
/// - Only the Mac needs a minimum sheet size.
public struct AddCameraView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CameraEntryDraft(displayName: "", host: "", port: "80", username: "admin")

    public init() {}

    public var body: some View {
        NavigationStack {
            AddCameraForm(draft: $draft) { _ in dismiss() }
                .navigationTitle("Add Camera")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }
}
