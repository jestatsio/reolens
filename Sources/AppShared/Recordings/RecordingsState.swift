import Foundation
import ReolinkAPI

/// What Recordings shows, for a day of all cameras or of one.
enum RecordingsState: Equatable {
    case clips, loading, noClips, noMatch
    case failed(String)

    /// - Parameters:
    ///   - shown: How many clips the filter lets through.
    ///   - hasClips: Whether the day has any.
    ///   - isLoading: Whether clips can still come, also from a camera that is connecting.
    ///   - isLoadingDetails: Whether kinds can still come.
    init(
        shown: Int, hasClips: Bool, filter: RecordingFilter, isLoading: Bool, isLoadingDetails: Bool,
        hasLoadedBookmarks: Bool, error: String? = nil
    ) {
        // Bookmarks come from this device, so the day's clips don't matter for them.
        if filter.bookmarksOnly {
            self = shown > 0 ? .clips : hasLoadedBookmarks ? .noMatch : .loading
        } else if let error {
            self = .failed(error)
        } else if shown > 0 {
            self = .clips
        } else if isLoading {
            self = .loading
        } else if hasClips {
            self = !filter.kinds.isEmpty && isLoadingDetails ? .loading : .noMatch
        } else {
            self = .noClips
        }
    }

    /// The line under the title. "Loading…" also while more clips can come.
    func subtitle(shown: Int, isLoading: Bool) -> String {
        switch self {
        case .failed: ""
        case .loading: "Loading…"
        case .clips, .noClips, .noMatch: isLoading ? "Loading…" : shown == 1 ? "1 clip" : "\(shown) clips"
        }
    }
}

/// The alert that opened a camera's Recordings, until its clip plays.
struct RecordingsAlert: Equatable {
    /// Its clip still has to be opened.
    private(set) var pending: Date?
    /// It had no clip.
    private(set) var missed: Date?

    init(at target: Date?, now: Date = Date()) {
        pending = RecordingsAutoPlay.alert(at: target, now: now)
    }

    /// For the camera whose recordings are on screen already. The filter could hide the
    /// clip, that there is none, or why the day didn't load.
    mutating func arrive(at target: Date, filter: inout RecordingFilter, now: Date = Date()) {
        self = RecordingsAlert(at: target, now: now)
        filter = RecordingFilter()
    }

    /// Once another day was picked, the alert no longer applies.
    mutating func show(_ day: Date) {
        guard let target = pending ?? missed, !Calendar.current.isDate(target, inSameDayAs: day) else { return }
        pending = nil
        missed = nil
    }

    /// The clip to open. Ask only once a load has succeeded, so that Try Again still opens it.
    mutating func takeClip(from files: [SearchFile]) -> SearchFile? {
        guard let target = pending else { return nil }
        pending = nil
        let clip = RecordingsAutoPlay.bestMatch(for: target, in: files)
        if clip == nil { missed = target }
        return clip
    }
}
