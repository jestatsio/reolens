import Foundation
import CoreTransferable
import UniformTypeIdentifiers
import OSLog
import ReolinkAPI

private let log = Logger(subsystem: "com.reolens.app", category: "playback.transferable")

/// Lazy `Transferable` wrapper for a `PlayableRecording`. Lets a
/// `ShareLink` in the open clip's Share menu render with no
/// preparation cost — the system invokes the file representation
/// only after the user picks a destination, at which point we run
/// the full download (or hit the cache).
///
/// Pairs with `BookmarkClipTransferable` (bookmarks-only path) but
/// is independent so the open clip can share any recording —
/// not just the ones a user has bookmarked.
public struct PlayableRecordingTransferable: Sendable {
    public let recording: PlayableRecording
    public let quality: RecordingQuality
    public let suggestedFilename: String
    /// The recording with addresses that are there now. Called when the clip is needed.
    private let current: (@MainActor @Sendable () async throws -> PlayableRecording)?

    public init(
        recording: PlayableRecording,
        quality: RecordingQuality,
        current: (@MainActor @Sendable () async throws -> PlayableRecording)? = nil
    ) {
        self.recording = recording
        self.quality = quality
        self.current = current
        self.suggestedFilename = RecordingExportRouter.suggestedBasename(
            for: recording,
            quality: quality
        )
    }
}

extension PlayableRecordingTransferable: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .mpeg4Movie) { item in
            do {
                return SentTransferredFile(try await prepare(item: item))
            } catch {
                try Task.checkCancellation()
                log.error("Couldn't share a clip: \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                throw ShareFailed(errorDescription: (error as? ClipProblem)?.text ?? ClipMessage.notLoaded)
            }
        }
        .suggestedFileName { $0.suggestedFilename + ".mp4" }
    }

    /// The system shows the text of an error, so it must not name a file or an address.
    private struct ShareFailed: LocalizedError {
        let errorDescription: String?
    }

    /// Resolve a playable URL for the chosen variant + quality,
    /// reusing the recording cache so a previously-streamed or
    /// previously-downloaded clip is a zero-fetch hit. Throws if
    /// the variant doesn't exist on the recording.
    private static func prepare(item: PlayableRecordingTransferable) async throws -> URL {
        let recording = try await item.current?() ?? item.recording
        guard let variant = recording.variant(for: item.quality) else {
            throw URLError(.fileDoesNotExist)
        }

        // file:// — already on disk (bookmark replay).
        if variant.url.isFileURL,
           FileManager.default.fileExists(atPath: variant.url.path) {
            return variant.url
        }

        // Recording cache hit.
        if let cached = RecordingDownloader.cachedFile(for: variant.url, camera: recording.cameraID) {
            return cached
        }

        // Cold path: spin up a fresh downloader and await completion.
        return try await fullDownload(from: variant.url, camera: recording.cameraID)
    }

    /// Downloads the whole clip, or finds it in the cache. Every call has its
    /// own downloader, so canceling one can't stop playback, Share or the
    /// Local API, which fetch for themselves.
    @MainActor
    static func fullDownload(from url: URL, camera: UUID) async throws -> URL {
        let downloader = RecordingDownloader(camera: camera)
        downloader.start(url: url)
        await withTaskCancellationHandler {
            await downloader.finish()
        } onCancel: {
            Task { @MainActor in downloader.cancel() }
        }
        // The downloader ends silently when canceled.
        try Task.checkCancellation()
        if case .failed(let message) = downloader.state {
            throw URLError(.unknown, userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard downloader.state == .ready, let file = downloader.localURL else { throw URLError(.cancelled) }
        return file
    }
}
