#if !os(macOS)
import SwiftUI

/// The latest picture of one camera. The watch never talks to the camera;
/// the picture changes when the iPhone sends a new one.
struct WatchLiveView: View {
    /// Looked up on every render, so the screen updates while open.
    let id: String
    let name: String

    @Environment(WatchModel.self) private var model

    var body: some View {
        content
            .navigationTitle(name)
    }

    @ViewBuilder
    private var content: some View {
        if let camera = model.payload?.cameras.first(where: { $0.id == id }) {
            if let image = Image(jpeg: camera.picture) {
                VStack(spacing: 6) {
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .accessibilityLabel("Picture from \(camera.name)")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    if let updated = camera.lastUpdated {
                        Text(updated, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHint("Time since this picture was taken")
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
