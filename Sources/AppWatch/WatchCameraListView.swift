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
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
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
                    Label("Recent Events", systemImage: "bell")
                }
            }
        }
    }
}

/// A camera's picture with its name on it, and what it saw last.
private struct WatchCameraRow: View {
    let camera: WatchPayload.Camera

    @Environment(WatchModel.self) private var model

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .overlay {
                if let image = Image(jpeg: camera.picture) {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "video.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            // So that the name can be read on a bright picture.
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .init(x: 0.5, y: 0.3), endPoint: .bottom) }
            .accessibilityHidden(true)
            .overlay(alignment: .bottomLeading) { labels.padding(10) }
            .clipShape(.rect(cornerRadius: 16))
            .accessibilityElement(children: .combine)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(camera.name)
                .font(.headline)
                .lineLimit(2)
            // Keeps "2 min ago" true while the list stays open.
            TimelineView(.everyMinute) { context in
                if let seen = model.lastSeen(by: camera, now: context.date) {
                    Text(seen).font(.caption2)
                }
            }
        }
        .foregroundStyle(.white)
    }
}

extension Image {
    init?(jpeg data: Data?) {
        guard let data, let image = UIImage(data: data) else { return nil }
        self.init(uiImage: image)
    }
}
#endif
