#if !os(macOS)
import ReolinkAPI
import SwiftUI
import UIKit

/// Flat list of the cameras the iPhone sent, in the order it sent them.
/// Multi-channel hubs surface as one row per channel — the watch's
/// tiny screen + crown UI works better with shallow lists than
/// nested disclosure groups.
struct WatchCameraListView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        Group {
            if let payload = model.payload {
                if payload.cameras.isEmpty {
                    ContentUnavailableView {
                        Label("No cameras yet", systemImage: "video.slash")
                    } description: {
                        Text("Add a camera in Reolens on your iPhone.")
                            .multilineTextAlignment(.center)
                    }
                } else {
                    List(payload.cameras) { camera in
                        NavigationLink {
                            WatchLiveView(id: camera.id, name: camera.name)
                        } label: {
                            WatchCameraRow(camera: camera)
                        }
                    }
                    .listStyle(.carousel)
                }
            } else {
                ContentUnavailableView {
                    Label("Open Reolens on your iPhone", systemImage: "iphone")
                } description: {
                    Text("Your cameras appear here after you open Reolens on the iPhone paired with this Watch.")
                        .multilineTextAlignment(.center)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    WatchRecordingsView()
                } label: {
                    Label("Recent Events", systemImage: "clock.arrow.circlepath")
                }
            }
        }
    }
}

/// One row in the camera list: picture + camera/channel name + time
/// since the last motion.
private struct WatchCameraRow: View {
    let camera: WatchPayload.Camera

    var body: some View {
        HStack(spacing: 8) {
            thumbnail
                .frame(width: 50, height: 32)
                .background(Color.gray.opacity(0.2))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(camera.name)
                    .font(.headline)
                    .lineLimit(2)
                if let motion = camera.lastMotionAt {
                    Text(motion, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityHint("Time since the last motion")
                }
            }
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let image = Image(jpeg: camera.picture) {
            image
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            Image(systemName: "video.fill")
                .foregroundStyle(.secondary)
        }
    }
}

extension Image {
    init?(jpeg data: Data?) {
        guard let data, let image = UIImage(data: data) else { return nil }
        self.init(uiImage: image)
    }
}
#endif
