import SwiftUI

/// A clip's picture, 16:9 and cropped to fill. Until there is one, the camera's last
/// picture, dimmed. The length, the bookmark and the rounded corners come from
/// whoever shows it.
struct ClipPictureView: View {
    private let request: ClipPictureRequest
    private let source: ClipPictures.Source
    /// Only what this device already has. Nothing asks the camera for it.
    @State private var lastPicture: Data?

    init(request: ClipPictureRequest, source: @escaping ClipPictures.Source) {
        self.request = request
        self.source = source
    }

    var body: some View {
        let picture = ClipPictures.shared.picture(for: request)
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .overlay {
                Group {
                    if case .ready(let jpeg) = picture {
                        FilledPicture(jpeg: jpeg)
                    } else if let lastPicture {
                        FilledPicture(jpeg: lastPicture)
                            .overlay(.black.opacity(0.55))
                    }
                }
                // `clipped()` only cuts what is seen. The part outside would take a neighbor's taps.
                .allowsHitTesting(false)
            }
            .overlay {
                if picture == ClipPictures.Picture.none {
                    Text("No picture")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.6), in: .capsule)
                }
            }
            .clipped()
            // The clip's own label says what there is to know.
            .accessibilityHidden(true)
            .onAppear { ClipPictures.shared.appeared(request, source: source) }
            .onDisappear { ClipPictures.shared.disappeared(request) }
            .onChange(of: request) { old, new in
                if old.camera != new.camera || old.channel != new.channel { lastPicture = nil }
                ClipPictures.shared.disappeared(old)
                ClipPictures.shared.appeared(new, source: source)
            }
            .task(id: request) {
                let picture = await Self.lastPicture(of: request)
                // The view can show another camera by now.
                if !Task.isCancelled { lastPicture = picture }
            }
    }

    /// Not on the main actor, so that reading files doesn't hold up scrolling.
    nonisolated private static func lastPicture(of request: ClipPictureRequest) async -> Data? {
        CameraPreviewService.shared.cachedData(cameraID: request.camera, channel: request.channel)
    }
}

/// On its own, so that it is decoded again only when its data changes.
private struct FilledPicture: View {
    let jpeg: Data

    var body: some View {
        if let image = Image(jpegData: jpeg) {
            image.resizable().scaledToFill()
        }
    }
}
