import Foundation
import ReolinkAPI

/// Finds the clip that belongs to a time: an alert's, or a bookmark's.
public enum RecordingsAutoPlay {

    /// The clip that covers `target`, else the nearest one within `maxGap` of
    /// its nearer end. Nil when none is that close, never an unrelated clip.
    public static func bestMatch(
        for target: Date,
        in candidates: [SearchFile],
        within maxGap: TimeInterval = 300
    ) -> SearchFile? {
        candidates
            .compactMap { file -> (file: SearchFile, gap: TimeInterval)? in
                guard let start = file.startDate else { return nil }
                // Zero when the clip covers the target.
                let gap = max(0, start.timeIntervalSince(target), target.timeIntervalSince(file.endDate ?? start))
                return (file, gap)
            }
            .filter { $0.gap <= maxGap }
            // The first of equals wins. The list is newest first, so where two
            // clips meet, that is the one that starts at the target.
            .min { $0.gap < $1.gap }?
            .file
    }

    /// The recording a bookmark was made from. With a file name, only that
    /// file: a neighboring clip must not be opened or saved in its place.
    static func recording(for bookmark: RecordingBookmark, in files: [SearchFile]) -> SearchFile? {
        guard let name = bookmark.sourceFileName else {
            return bestMatch(for: bookmark.startDate, in: files, within: 90)
        }
        return files.first { $0.name == name }
    }

    enum BookmarkSource: Equatable {
        case recording(SearchFile)
        case offlineCopy
        case goneFromCamera
        case dayNotOpen
    }

    /// Where a bookmark's clip comes from. `loadedDay` is nil until a load has succeeded.
    static func source(
        for bookmark: RecordingBookmark,
        in files: [SearchFile],
        loadedDay: Date?,
        hasOfflineCopy: Bool
    ) -> BookmarkSource {
        // Without a name, the match by time can be a neighboring clip.
        if hasOfflineCopy, bookmark.sourceFileName == nil { return .offlineCopy }
        if let file = recording(for: bookmark, in: files) { return .recording(file) }
        if hasOfflineCopy { return .offlineCopy }
        guard let loadedDay, Calendar.current.isDate(bookmark.startDate, inSameDayAs: loadedDay) else { return .dayNotOpen }
        return .goneFromCamera
    }

    /// The alert behind a request to open Recordings. Nil for "Show Today's
    /// Events", which asks for the day by sending the current time. A real alert
    /// this fresh opens live video. Ask when the request arrives, not later.
    static func alert(at target: Date?, now: Date = Date()) -> Date? {
        target.flatMap { now.timeIntervalSince($0) >= EventNotifier.liveTapThreshold ? $0 : nil }
    }
}
