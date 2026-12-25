import Foundation
import ReolinkAPI

/// Where the picture of a clip or bookmark comes from: a copy on this device first, and
/// only then the camera.
@MainActor
struct RecordingPictureSource {
    /// Whether the camera is still in the list. The picture of a removed one would bring
    /// its folder back.
    let isListed: @MainActor () -> Bool
    /// Whether the camera may be asked. Not one that runs on a battery: whether that
    /// wakes it hasn't been measured on a hub.
    let mayAsk: @MainActor () -> Bool
    /// The played clip with this name.
    let playedCopy: @MainActor (String) -> URL?
    let bookmarkCopy: @MainActor (RecordingBookmark) -> URL?
    /// On the camera. Never logs in.
    let address: @MainActor (SearchFile) async -> URL?

    /// - Parameter bookmarks: Those of this clip.
    func url(of item: RecordingItem, bookmarks: [RecordingBookmark]) async -> URL? {
        guard isListed() else { return nil }
        for bookmark in bookmarks {
            if let copy = bookmarkCopy(bookmark) { return copy }
        }
        switch item.content {
        case .bookmark(let bookmark):
            return bookmark.sourceFileName.flatMap(playedCopy)
        case .clip(let file, let details):
            return await url(ofClip: file.name, high: file, low: details.low)
        }
    }

    /// Without `high` and `low`, only this device can have it.
    /// - Parameter name: The High file's.
    func url(ofClip name: String, high: SearchFile?, low: SearchFile?) async -> URL? {
        guard isListed() else { return nil }
        if let copy = playedCopy(name) ?? low.flatMap({ playedCopy($0.name) }) { return copy }
        guard mayAsk(), let clip = ClipPictures.usesLowClip ? low : high else { return nil }
        let url = await address(clip)
        return isListed() ? url : nil
    }
}

extension RecordingPictureSource {
    init(session: CameraSession, channel: Int, store: CameraStore) {
        let camera = session.entry.id
        self.init(
            isListed: { [weak store] in store?.cameras.contains { $0.id == camera } == true },
            mayAsk: { [weak session] in session?.isBatteryPoweredOrAsleep(channel: channel) == false },
            playedCopy: { [weak session] name in
                // Only the name in the address counts for finding the copy.
                session.flatMap {
                    RecordingDownloader.cachedFile(for: $0.streamURLs.recordingDownload(source: name, token: ""), camera: camera)
                }
            },
            bookmarkCopy: { BookmarkAutoDownloader.hasLocalClip(for: $0) ? BookmarkAutoDownloader.localFileURL(for: $0) : nil },
            address: { [weak session] in await session?.clipPictureURL(of: $0) }
        )
    }
}
