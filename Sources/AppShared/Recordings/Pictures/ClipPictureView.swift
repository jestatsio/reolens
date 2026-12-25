import SwiftUI

/// A clip's picture, 16:9 and cropped to fill. Until there is one, the camera's last
/// picture, dimmed. The length, the bookmark and the rounded corners come from
/// whoever shows it.
struct ClipPictureView: View {
    /// What a source can take the picture from, as far as that can change on screen.
    struct Offers: Equatable {
        var low: String?
        var hasCopy = false
    }

    private let request: ClipPictureRequest
    private let source: ClipPictures.Source?
    private let offers: Offers
    /// Only while the clip has no picture of its own.
    @State private var lastPicture: LastPictures.Picture?
    @Environment(CameraStore.self) private var store: CameraStore?

    /// Without a `source` it waits and loads nothing. Pass one as soon as it is known
    /// where the picture can come from.
    /// - Parameter offers: When it changes, a clip without a picture tries again.
    init(request: ClipPictureRequest, source: ClipPictures.Source?, offers: Offers = Offers()) {
        self.request = request
        self.source = source
        self.offers = offers
    }

    var body: some View {
        // The demo has its own pictures, and saves none.
        if let sample = store?.places.sample {
            SampleStill(file: sample.still(request.channel))
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .accessibilityHidden(true)
        } else {
            clipPicture
        }
    }

    private var clipPicture: some View {
        let picture = ClipPictures.shared.picture(for: request)
        let isReady = picture.isReady
        return Rectangle()
            .fill(.quaternary)
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .overlay {
                Group {
                    if case .ready(let jpeg) = picture {
                        FilledPicture(jpeg: jpeg)
                    } else if let lastPicture {
                        Image(decorative: lastPicture.image, scale: 1)
                            .resizable()
                            .scaledToFill()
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
            // On its own, so that this view stays the same one when a source comes.
            .background { if let source { ClipPictureLoad(request: request, source: source, offers: offers) } }
            .onChange(of: request) { old, new in
                if old.camera != new.camera || old.channel != new.channel { lastPicture = nil }
            }
            .task(id: isReady ? nil : request) {
                guard !isReady else {
                    lastPicture = nil
                    return
                }
                let picture = await ClipPictures.shared.lastPictures.picture(of: request.camera, channel: request.channel)
                // The view can show another camera by now.
                if !Task.isCancelled { lastPicture = picture }
            }
    }

    /// In full, for behind a clip that opens. Not on the main actor, so that reading files
    /// doesn't hold up scrolling.
    nonisolated static func lastPicture(of camera: UUID, channel: Int) async -> Data? {
        CameraPreviewService.shared.cachedData(cameraID: camera, channel: channel)
    }
}

/// Says that a clip is on screen for as long as this view is.
private struct ClipPictureLoad: View {
    let request: ClipPictureRequest
    let source: ClipPictures.Source
    let offers: ClipPictureView.Offers

    var body: some View {
        Color.clear
            .onAppear { ClipPictures.shared.appeared(request, source: source) }
            .onDisappear { ClipPictures.shared.disappeared(request) }
            .onChange(of: request) { old, new in
                ClipPictures.shared.disappeared(old)
                ClipPictures.shared.appeared(new, source: source)
            }
            // The clip can have changed at the same time. One that hasn't appeared yet is ignored.
            .onChange(of: offers) { ClipPictures.shared.sourceChanged(request, source: source) }
    }
}

/// On its own, so that it is decoded again only when its data changes.
struct FilledPicture: View {
    let jpeg: Data

    var body: some View {
        if let image = Image(jpegData: jpeg) {
            image.resizable().scaledToFill()
        }
    }
}
