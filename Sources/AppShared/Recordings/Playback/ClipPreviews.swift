#if DEBUG
import ReolinkAPI
import SwiftUI

/// An open clip with invented cameras and a drawn picture for the video. It asks no camera.
struct ClipDemo: View {
    var state = ClipState.playing
    var hasStrip = false
    var isBookmarked = false
    var sentence: String?
    var progress = ClipProgress(isComplete: true)
    @State var showsInfo = false
    @State private var openID = Self.first.id
    @State private var quality = RecordingQuality.high
    @State private var picture: Data?
    @State private var arePicturesDrawn = false

    /// "Person, Front Door", with clips on both sides.
    private static let first = RecordingsDemo.fullDay[5]
    private static let resolution = CGSize(width: 3840, height: 2160)

    var body: some View {
        let item = RecordingsDemo.fullDay.first { $0.id == openID } ?? Self.first
        let clip = Self.recording(of: item)
        let rows = ClipInfo.rows(
            for: clip, quality: quality, storedOn: "Home Hub", isOnDevice: isBookmarked, size: 42_000_000,
            resolution: quality == .high ? Self.resolution : CGSize(width: 640, height: 360)
        )
        NavigationStack {
            ClipScreen(
                title: clip.cameraName, subtitle: ClipInfo.when(clip.startDate, now: RecordingsDemo.sampleDay),
                state: state, progress: { progress }, lastPicture: picture, resolution: Self.resolution,
                quality: quality, qualities: [.low, .high], choose: { quality = $0 }, retry: {},
                bookmark: ClipBookmark(isOn: isBookmarked) {},
                shared: PlayableRecordingTransferable(recording: clip, quality: quality), export: { _ in },
                rows: rows, sentence: sentence, strip: strip, showsInfo: $showsInfo
            ) {
                Color.black.overlay { if let picture { FilledPicture(jpeg: picture) } }.clipped()
            }
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Back", systemImage: "chevron.backward") {} }
            }
            #endif
        }
        .task(id: openID) { picture = RecordingsDemo.drawnPicture(of: item) }
        .task {
            guard hasStrip else { return }
            for item in RecordingsDemo.fullDay { await RecordingsDemo.drawPicture(of: item) }
            arePicturesDrawn = true
        }
    }

    private var strip: ClipStripView? {
        guard hasStrip else { return nil }
        return ClipStripView(
            items: ClipStrip.around(openID, in: RecordingsDemo.fullDay), openID: openID,
            picture: { _ in arePicturesDrawn ? RecordingsDemo.noAddress : nil }, open: { openID = $0.id }
        )
    }

    private static func recording(of item: RecordingItem) -> PlayableRecording {
        let nowhere = PlayableRecording.Variant(url: URL(filePath: "/dev/null"), file: nil)
        return PlayableRecording(
            id: item.id, displayName: "", cameraID: item.camera.deviceID, cameraName: item.camera.label,
            channel: item.camera.channel, startDate: item.start, endDate: item.start?.addingTimeInterval(item.length ?? 0),
            detections: item.detections, highQuality: nowhere, lowQuality: nowhere, initialQuality: .high
        )
    }
}

#if os(macOS)
#Preview("Mac, with Info", traits: .fixedLayout(width: 1280, height: 720)) {
    ClipDemo(showsInfo: true)
}
#else
#Preview("With the strip") {
    ClipDemo(hasStrip: true, sentence: "Person standing by a door")
}

#Preview("On its side", traits: .landscapeLeft) {
    ClipDemo(hasStrip: true)
}

#Preview("With Info") {
    ClipDemo(hasStrip: true, isBookmarked: true, showsInfo: true)
}
#endif

#Preview("Loading") {
    ClipDemo(
        state: .loading, hasStrip: true,
        progress: ClipProgress(received: 12_400_000, total: 42_000_000, startedAt: Date().addingTimeInterval(-6))
    )
}

#Preview("Stopped loading") {
    ClipDemo(state: .failed("This recording stopped loading. Close it and open it again."), hasStrip: true)
}
#endif
