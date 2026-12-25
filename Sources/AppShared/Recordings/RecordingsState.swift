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
    ///   - missing: Which cameras' clips couldn't be loaded. Clips of the others still show.
    ///   - error: Why the whole day couldn't be loaded.
    init(
        shown: Int, hasClips: Bool, filter: RecordingFilter, isLoading: Bool, isLoadingDetails: Bool,
        hasLoadedBookmarks: Bool, missing: String? = nil, error: String? = nil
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
        } else if hasClips, !filter.kinds.isEmpty, isLoadingDetails {
            self = .loading
        } else if let missing {
            // "No Clips" would say that nothing was recorded.
            self = .failed(missing)
        } else {
            self = hasClips ? .noMatch : .noClips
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

/// The cameras whose clips of a day couldn't be loaded.
struct MissingClips: Equatable {
    struct Device {
        let name: String
        let id: UUID
        let status: ConnectionStatus
        /// Empty until it has connected once.
        let cameras: [CameraChannelKey]
    }

    let names: [String]

    /// Only those that the filter lets through. A device whose cameras aren't known counts as one.
    init(devices: [Device], unanswered: Set<CameraChannelKey>, filter: RecordingFilter) {
        names = devices.flatMap { device -> [String] in
            guard device.cameras.isEmpty else {
                return device.cameras.filter { camera in
                    (filter.cameras.isEmpty || filter.shows(camera))
                        && unanswered.contains { $0.isCamera(camera.deviceID, channel: camera.channel) }
                }.map(\.label)
            }
            guard filter.cameras.isEmpty || filter.cameras.contains(where: { $0.deviceID == device.id }) else { return [] }
            switch device.status {
            case .disconnected, .error: return [device.name]
            case .connecting, .connected: return []
            }
        }
    }

    /// Nil when nothing is missing.
    var text: String? {
        switch names.count {
        case 0: nil
        case 1: "Couldn't load clips from \(names[0])."
        default: "Couldn't load clips from \(names.count) cameras."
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
