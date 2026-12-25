import ReolinkAPI
import SwiftUI

/// The picture beside an alert in Activity: from its clip, and until there is one the
/// camera's last picture, dimmed. An alert without a camera has a symbol.
struct AlertPicture: View {
    let record: NotificationRecord
    /// Whether the alert is from a camera that is still in the list.
    let hasCamera: Bool
    let clips: AlertClips
    /// While something else needs the camera.
    let isPaused: Bool

    @Environment(CameraStore.self) private var store

    private struct Need: Hashable {
        let record: UUID, isReady: Bool, mayAsk: Bool, round: Int
    }

    var body: some View {
        Group {
            if hasCamera { picture } else { symbol }
        }
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private var picture: some View {
        let session = store.session(for: record.cameraID)
        let clip = clips.clips[record.id]
        let asked = isPaused ? nil : session.flatMap { mayAsk($0) ? $0 : nil }
        let need = Need(record: record.id, isReady: AlertClips.isReady(record), mayAsk: asked != nil, round: clips.round)
        // Without a name it only shows the camera's last picture.
        let request = ClipPictureRequest(camera: record.cameraID, channel: record.channel, clip: clip?.name ?? "")
        return ClipPictureView(
            request: request,
            source: session.flatMap { source(for: clip, session: $0) },
            offers: .init(low: clip?.low?.name)
        )
        .task(id: need) {
            guard store.places.sample == nil else { return }
            await clips.find(record, index: store.places.recordings, from: asked)
        }
    }

    /// Never a camera with a battery: its clips are looked for only on this device.
    private func mayAsk(_ session: CameraSession) -> Bool {
        store.places.sample == nil && session.status == .connected && !session.hasNoWebAPI
            && !session.isBatteryPoweredOrAsleep(channel: record.channel)
    }

    private func source(for clip: AlertClips.Clip?, session: CameraSession) -> ClipPictures.Source? {
        guard let clip, clip.isSettled else { return nil }
        let source = RecordingPictureSource(session: session, channel: record.channel, store: store)
        return { await source.url(ofClip: clip.name, high: clip.high, low: clip.low) }
    }

    private var symbol: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .overlay {
                Image(systemName: record.source == .digest || record.source == .test ? record.source.systemImage : "video.slash")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
    }
}
