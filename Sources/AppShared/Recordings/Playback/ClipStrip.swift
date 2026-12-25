import SwiftUI

/// The clips before and after the open one, below the video on iPhone and iPad.
enum ClipStrip {
    /// Up to `count` clips, with the one called `id` in the middle, or nearer to an end when
    /// there are fewer on that side. Empty when it isn't one of them.
    static func around(_ id: String, in items: [RecordingItem], count: Int = 25) -> [RecordingItem] {
        guard let position = items.firstIndex(where: { $0.id == id }) else { return [] }
        let count = min(max(1, count), items.count)
        let start = min(max(0, position - count / 2), items.count - count)
        return Array(items[start..<(start + count)])
    }
}

struct ClipStripView: View {
    let items: [RecordingItem]
    /// The clip that is open.
    let openID: String
    let picture: (RecordingItem) -> ClipPictures.Source?
    /// Whether the clip is on this device.
    var hasCopy: (RecordingItem) -> Bool = { _ in false }
    let open: (RecordingItem) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric var scaledHeight: CGFloat = 58

    /// Very large text would leave no room for the video.
    private var height: CGFloat { min(scaledHeight, 96) }

    var body: some View {
        let showsCamera = Set(items.map(\.camera)).count > 1
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(items) { cell(for: $0, showsCamera: showsCamera) }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            // Room for the ring.
            .frame(height: height + 8)
            .onAppear { scroll.scrollTo(openID, anchor: .center) }
            .onChange(of: openID) { _, id in
                withAnimation(reduceMotion ? nil : .default) { scroll.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func cell(for item: RecordingItem, showsCamera: Bool) -> some View {
        let isOpen = item.id == openID
        return Button {
            if !isOpen { open(item) }
        } label: {
            ClipPictureView(
                request: item.pictureRequest, source: picture(item),
                offers: .init(low: item.lowClip, hasCopy: hasCopy(item))
            )
            .frame(width: height * 16 / 9, height: height)
            .frame(width: height * (isOpen ? 104 : 72) / 58)
            .clipShape(.rect(cornerRadius: 7))
            .overlay {
                if isOpen {
                    RoundedRectangle(cornerRadius: 9).stroke(.tint, lineWidth: 3).padding(-1.5)
                }
            }
            .opacity(isOpen ? 1 : 0.7)
            // What is cut off at the sides would take a neighbor's taps.
            .allowsHitTesting(false)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.spoken(showsCamera: showsCamera))
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}
