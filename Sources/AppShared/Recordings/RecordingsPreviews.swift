#if DEBUG
import ReolinkAPI
import SwiftUI

/// Recordings with invented clips, for previews and pictures of the screen. It asks no
/// camera, and keeps its drawn pictures in the caches folder like real ones.
struct RecordingsDemo: View {
    let items: [RecordingItem]
    let day: Date
    var showsCamera = true
    var isLoading = false
    /// Without them the clips look as if their pictures were still on the way.
    var hasPictures = true
    var digest: EventSummarizer.DailyDigest?
    @State var filter = RecordingFilter()
    @State private var pickedDay: Date?
    @State private var arePicturesDrawn = false

    var body: some View {
        let sections = filter.bookmarksOnly
            ? RecordingShelf.byDay(items.filter(\.isBookmarked), filter: filter)
            : RecordingShelf.day(items, day: day, filter: filter)
        let shown = sections.reduce(0) { $0 + $1.items.count }
        let state = RecordingsState(
            shown: shown, hasClips: !items.isEmpty, filter: filter, isLoading: isLoading, isLoadingDetails: false,
            hasLoadedBookmarks: true
        )
        NavigationStack {
            RecordingsShelfView(
                state: state, day: day, sections: sections, showsCamera: showsCamera,
                handlers: RecordingHandlers(
                    open: { _ in }, perform: { _, _ in }, picture: { _ in arePicturesDrawn ? Self.noAddress : nil }
                ),
                showAll: { filter = RecordingFilter() }, refresh: {}
            ) {
                if let digest { TodayDigestRow(digest: digest) }
            }
            .modifier(RecordingsBar(
                day: Binding { pickedDay ?? day } set: { pickedDay = $0 }, filter: $filter,
                cameras: showsCamera ? Self.cameras : [], bookmarks: items.count(where: \.isBookmarked),
                subtitle: state.subtitle(shown: shown, isLoading: isLoading), picksDay: !filter.bookmarksOnly,
                daysWithClips: { _ in [2, 3, 5, 8, 9, 10, 14, 15, 18, 21, 22, 23, 24] }, refresh: {}
            ) {
                EmptyView()
            })
            .navigationTitle("Recordings")
        }
        .task {
            guard hasPictures else { return }
            for item in items { await Self.drawPicture(of: item) }
            arePicturesDrawn = true
        }
    }

    /// The drawn pictures are saved already.
    static let noAddress: ClipPictures.Source = { nil }

    // MARK: - Invented clips

    static let cameras = ["Front Door", "Driveway", "Backyard", "Garage"].enumerated().map { channel, name in
        CameraChannelKey(deviceID: deviceID, channel: channel, label: name)
    }

    /// Always the same one, so that the drawn pictures don't pile up.
    private static let deviceID = UUID(uuid: (0xDE, 0x30, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))

    static let sampleDay = Calendar.gregorian.date(from: DateComponents(year: 2026, month: 12, day: 24)) ?? Date()

    static let fullDay: [RecordingItem] = [
        clip(0, 20, 41, 36, [.person], isBookmarked: true), clip(1, 19, 12, 24, [.vehicle]), clip(2, 18, 30, 18, [.pet]),
        clip(0, 18, 5, 52, [.person, .packageDelivery]),
        clip(1, 16, 48, 31, [.vehicle]), clip(0, 15, 26, 36, [.person]), clip(3, 14, 2, 15, [.motion]),
        clip(2, 13, 37, 64, [.person, .pet], isBookmarked: true), clip(0, 12, 15, 22, [.visitor]),
        clip(1, 9, 20, 28, [.person, .vehicle]), clip(3, 8, 4, 41, [.vehicle]), clip(0, 7, 31, 19, [.face]),
        clip(2, 3, 12, 12, [.pet]), clip(1, 1, 45, 20, []),
    ]

    private static func clip(
        _ camera: Int, _ hour: Int, _ minute: Int, _ seconds: Int, _ kinds: [DetectionType], isBookmarked: Bool = false
    ) -> RecordingItem {
        let start = sampleDay.addingTimeInterval(Double(hour * 3600 + minute * 60))
        let file = SearchFile(
            name: "demo-\(camera)-\(hour)-\(minute)", StartTime: ReolinkTime(date: start),
            EndTime: ReolinkTime(date: start.addingTimeInterval(Double(seconds)))
        )
        return RecordingItem(
            ScopedRecording(file: file, cameraKey: cameras[camera]), details: ClipDetails(detections: kinds),
            isBookmarked: isBookmarked
        )
    }

    static func drawPicture(of item: RecordingItem) async {
        guard let jpeg = drawnPicture(of: item) else { return }
        let request = item.pictureRequest
        await ThumbnailCache.shared.write(jpeg, camera: request.camera, channel: request.channel, clip: request.clip)
    }

    static func drawnPicture(of item: RecordingItem) -> Data? {
        let hour = item.start.map { Calendar.gregorian.component(.hour, from: $0) } ?? 12
        let renderer = ImageRenderer(content: DrawnScene(
            symbol: item.detections.first { $0 != .motion }?.systemImage ?? "leaf.fill", isNight: hour < 7 || hour > 17
        ))
        return renderer.cgImage.flatMap(ClipFrame.jpegData)
    }
}

private struct DrawnScene: View {
    let symbol: String
    let isNight: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: isNight ? [.indigo, .black] : [.cyan, .white, .green], startPoint: .top, endPoint: .bottom
            )
            Image(systemName: symbol)
                .font(.system(size: 110))
                .foregroundStyle(isNight ? .white.opacity(0.7) : .black.opacity(0.6))
        }
        .frame(width: 480, height: 270)
    }
}

#Preview("A full day") {
    RecordingsDemo(
        items: RecordingsDemo.fullDay, day: RecordingsDemo.sampleDay,
        digest: .init(headline: "14 clips from 4 cameras", bulletPoints: ["Front Door: 5 clips"], source: .fallback)
    )
}

#Preview("One camera") {
    RecordingsDemo(
        items: RecordingsDemo.fullDay.filter { $0.camera.channel == 0 }, day: RecordingsDemo.sampleDay, showsCamera: false
    )
}

#Preview("Bookmarks Only") {
    RecordingsDemo(
        items: RecordingsDemo.fullDay, day: RecordingsDemo.sampleDay, filter: RecordingFilter(bookmarksOnly: true)
    )
}

#Preview("Waiting pictures") {
    RecordingsDemo(items: RecordingsDemo.fullDay, day: RecordingsDemo.sampleDay, isLoading: true, hasPictures: false)
}

#Preview("Loading") {
    RecordingsDemo(items: [], day: RecordingsDemo.sampleDay, isLoading: true)
}

#Preview("No clips") {
    RecordingsDemo(items: [], day: RecordingsDemo.sampleDay)
}

#Preview("Nothing matches") {
    RecordingsDemo(
        items: RecordingsDemo.fullDay.filter { $0.detections == [.vehicle] }, day: RecordingsDemo.sampleDay,
        filter: RecordingFilter(kinds: [.packageDelivery])
    )
}
#endif
