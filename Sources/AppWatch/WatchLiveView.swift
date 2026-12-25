#if !os(macOS)
import ReolinkAPI
import SwiftUI

/// The latest picture of one camera. The watch never talks to the camera;
/// the picture changes when the iPhone sends a new one.
struct WatchLiveView: View {
    /// Looked up on every render, so the screen updates while open.
    let id: String
    /// The title if the camera is removed while this is open.
    let name: String

    @Environment(WatchModel.self) private var model

    private var camera: WatchPayload.Camera? {
        model.payload?.cameras.first { $0.id == id }
    }

    var body: some View {
        content
            .navigationTitle(camera?.name ?? name)
    }

    @ViewBuilder
    private var content: some View {
        if let camera {
            if let image = Image(jpeg: camera.picture) {
                VStack(spacing: 6) {
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        // Before the frame, which is higher than the picture.
                        .clipShape(.rect(cornerRadius: 12))
                        .accessibilityLabel("Picture from \(camera.name)")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let updated = camera.lastUpdated {
                        Text("Taken \(updated, style: .relative) ago")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4)
            } else {
                ContentUnavailableView {
                    Image(systemName: "video.fill")
                        .accessibilityHidden(true)
                } description: {
                    Text("Open this camera on your iPhone to get a picture.")
                        .multilineTextAlignment(.center)
                }
            }
        } else {
            ContentUnavailableView("Camera removed", systemImage: "video.slash")
        }
    }
}
#endif
