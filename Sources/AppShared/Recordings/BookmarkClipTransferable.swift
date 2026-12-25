import Foundation
import CoreTransferable
import UniformTypeIdentifiers

/// 0.6.2 — `Transferable` wrapper that lets a `ShareLink` lazily
/// produce a trimmed clip MP4. The share-sheet flow goes:
///
/// 1. User taps Share in the menu of a bookmarked clip (`ShareLink(item:
///    BookmarkClipTransferable(...))`).
/// 2. System share-sheet opens. The user picks a destination
///    (AirDrop, Messages, Save to Files, etc.).
/// 3. The system calls into the `FileRepresentation` exporter, which
///    runs `ClipExportCoordinator.stage(_:)` to produce the staged
///    MP4, then returns its URL via `SentTransferredFile`.
/// 4. The system copies / hands off the file to the destination app.
/// 5. `ClipExportCoordinator.pruneStaging` reclaims the cached file
///    on its next sweep.
///
/// Doing the staging inside the Transferable means we don't have to
/// pre-stage every bookmarked clip on screen (wasteful — most are
/// never shared) and we get the system's own "Preparing…" UI during
/// the share-sheet ingestion.
public struct BookmarkClipTransferable: Sendable {
    public let request: ClipExportRequest
    /// Suggested filename surfaced in the share-sheet's title bar and
    /// any "Save to…" destinations. Should match the staged MP4's
    /// basename so the recipient sees a recognizable name.
    public let suggestedFilename: String

    public init(request: ClipExportRequest, suggestedFilename: String) {
        self.request = request
        self.suggestedFilename = suggestedFilename
    }
}

extension BookmarkClipTransferable: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .mpeg4Movie) { item in
            let staged = try await ClipExportCoordinator.stage(item.request)
            return SentTransferredFile(staged.stagedURL)
        }
        .suggestedFileName { $0.suggestedFilename + ".mp4" }
    }
}

extension BookmarkClipTransferable {
    /// Nil until the bookmark's offline copy is on this device. That copy is
    /// the whole recording the bookmark covers, so the cut starts at zero.
    public static func make(bookmark: RecordingBookmark, cameraName: String) -> BookmarkClipTransferable? {
        guard BookmarkAutoDownloader.hasLocalClip(for: bookmark) else { return nil }
        let basename = ClipExportCoordinator.suggestedFilename(
            cameraName: cameraName,
            start: bookmark.startDate
        )
        return BookmarkClipTransferable(
            request: ClipExportRequest(
                sources: [.init(
                    url: BookmarkAutoDownloader.localFileURL(for: bookmark),
                    range: 0...max(0, bookmark.duration)
                )],
                suggestedFilename: basename
            ),
            suggestedFilename: basename
        )
    }
}

#if os(macOS)
extension BookmarkClipTransferable {
    /// For dragging the clip to Finder, Mail or Messages. It is cut only once it was
    /// dropped, and the system shows its own progress meanwhile.
    func itemProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = suggestedFilename + ".mp4"
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.mpeg4Movie.identifier, fileOptions: [], visibility: .all
        ) { [request] completion in
            // The SDK doesn't type this one as Sendable.
            nonisolated(unsafe) let completion = completion
            Task {
                do {
                    let staged = try await ClipExportCoordinator.stage(request)
                    completion(staged.stagedURL, false, nil)
                } catch {
                    completion(nil, false, error)
                }
            }
            return nil
        }
        return provider
    }
}
#endif
