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
