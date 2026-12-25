import Combine
import ImageIO
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The last picture of a camera. It asks the camera for a new one when it appears
/// without one, or with one that is older than half an hour, and shows whatever
/// picture is saved while it is on screen.
struct CameraPreviewImage: View {
    let cameraID: UUID
    let channel: Int
    /// Where the camera has a new picture, or nil inside while it isn't signed in.
    /// Nil for a camera that must not be asked.
    let snapshotURL: (@Sendable () async -> URL?)?
    /// Whether to leave nothing out. Otherwise a wide picture fills the space.
    let showsWhole: Bool
    /// When the picture on screen was taken.
    @Binding var takenAt: Date?
    /// What there is to say without a picture. Not behind other content.
    var saysWhenMissing = true

    private static let staleAfter: TimeInterval = 30 * 60

    @State private var picture: SavedPicture?
    @State private var isLoading = false

    var body: some View {
        // Clear, so that the picture can't change how much space this takes.
        Color.clear
            .overlay {
                if let picture, let image = Image(jpegData: picture.jpeg) {
                    image
                        .resizable()
                        .aspectRatio(contentMode: !showsWhole && LiveTileRules.fillsCell(picture.size) ? .fill : .fit)
                } else if !saysWhenMissing {
                    EmptyView()
                } else if isLoading {
                    ProgressView().tint(.white)
                } else {
                    placeholder
                }
            }
            .clipped()
            // `clipped()` only cuts what is seen. The part outside would take a neighbor's taps.
            .allowsHitTesting(false)
            // Again when a camera that slept can be asked.
            .task(id: snapshotURL == nil) { await load() }
            // Refresh, the regular round, and live video save new ones.
            .onReceive(NotificationCenter.default.publisher(for: CameraPreviewService.didSave)
                .filter { [cameraID, channel] in CameraPreviewService.isAbout($0, cameraID: cameraID, channel: channel) }
                .receive(on: DispatchQueue.main)) { _ in Task { await readSaved() } }
            .onDisappear { takenAt = nil }
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "video.fill").font(.title3)
            Text("No picture yet").font(.caption)
        }
        .foregroundStyle(.white.opacity(0.6))
    }

    private func load() async {
        await readSaved()
        if let takenAt, Date.now.timeIntervalSince(takenAt) < Self.staleAfter { return }
        guard let snapshotURL else { return }
        isLoading = true
        defer { isLoading = false }
        guard let url = await snapshotURL() else { return }
        // It arrives as a saved one.
        await CameraPreviewService.shared.refresh(snapshotURL: url, cameraID: cameraID, channel: channel)
    }

    private func readSaved() async {
        guard let saved = await SavedPicture.read(cameraID: cameraID, channel: channel), !Task.isCancelled else { return }
        picture = saved
        takenAt = saved.date
    }
}

/// A saved picture with its size, read away from the main actor.
private struct SavedPicture {
    let jpeg: Data
    let size: CGSize?
    let date: Date?

    nonisolated static func read(cameraID: UUID, channel: Int) async -> SavedPicture? {
        guard let jpeg = CameraPreviewService.shared.cachedData(cameraID: cameraID, channel: channel) else { return nil }
        return SavedPicture(
            jpeg: jpeg, size: size(of: jpeg),
            date: CameraPreviewService.shared.cachedAt(cameraID: cameraID, channel: channel))
    }

    nonisolated private static func size(of jpeg: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        return CGSize(width: width, height: height)
    }
}

extension Image {
    /// Cross-platform `Image` initializer from raw JPEG/PNG bytes. Uses
    /// the right system image type per platform — there's no single
    /// SwiftUI initializer that takes `Data` directly, so we go through
    /// `UIImage` or `NSImage` depending on what's compiled in.
    init?(jpegData data: Data) {
        #if canImport(UIKit)
        guard let img = UIImage(data: data) else { return nil }
        self.init(uiImage: img)
        #elseif canImport(AppKit)
        guard let img = NSImage(data: data) else { return nil }
        self.init(nsImage: img)
        #else
        return nil
        #endif
    }
}
