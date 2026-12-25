import Foundation
import ReolinkAPI

/// One recording the user wants to play. Every way into the player uses it.
///
/// The struct is content-stable: two recordings with the same `id`
/// represent the same clip even if their variants resolve at
/// different times (e.g. a token refresh re-signs the URL). This is
/// what makes `.sheet(item:)` reliable — SwiftUI uses `Identifiable`
/// to decide whether to rebuild the sheet on a swap.
///
/// Construction belongs to the entry-point views, which already hold
/// the camera session and credentials needed to sign the Reolink
/// `cmd=Download` URLs. The engine consumes the value type as read-
/// only: it never re-signs URLs or talks to a session.
public struct PlayableRecording: Identifiable, Hashable, Sendable {

    /// Stable identity. For per-camera recordings this is the source
    /// filename (`SearchFile.name`). For cross-camera rows (which can
    /// share filenames across channels) callers pass a namespaced ID
    /// like `"<channel>:<name>"`. SwiftUI uses this to gate `.sheet(
    /// item:)` rebuilds.
    public let id: String

    /// Human-readable title for the sheet header. Falls back to the
    /// filename if the camera doesn't have a display name.
    public let displayName: String

    /// Originating camera. Carried so the export router can pick a
    /// sensible suggested filename and so future deep-links (e.g.
    /// "Open Camera" from the player) know where to land.
    public let cameraID: UUID
    public let cameraName: String
    public let channel: Int

    /// Wall-clock recording window. Either bound can be nil on older
    /// firmware that omits the field.
    public let startDate: Date?
    public let endDate: Date?

    /// AI / motion detection tags surfaced in the header.
    public let detections: [DetectionType]

    /// Available quality variants. At least one is required; the
    /// initializer enforces it.
    public private(set) var highQuality: Variant?
    public private(set) var lowQuality: Variant?

    /// A Low clip that the camera has, but whose address isn't known: getting it may need
    /// a login, and a clip that plays from this device doesn't wait for that.
    private(set) var lowOnCamera: SearchFile?

    /// The High clip's name on the camera, also when only a bookmark knows it.
    var highName: String? { highQuality?.file?.name ?? bookmarkedName }
    private var bookmarkedName: String?

    /// The person asked for `initialQuality`. Otherwise it comes from Settings, and a window
    /// that has this clip already keeps its own.
    var isQualityChosen = false

    /// Which variant the sheet should start with. Engine still allows
    /// the user to flip mid-playback. Callers typically read
    /// `AppPreferences.defaultRecordingQuality` and fall through to
    /// `.low` if the chosen quality isn't available for this clip.
    public let initialQuality: RecordingQuality

    /// Optional trim — when set, exports limit the output to this
    /// range (seconds from the file's start). Playback itself isn't
    /// trimmed; the engine just keeps the value so the export router
    /// can honor it. Carries the bookmark-replay path.
    public let initialTrim: ClosedRange<TimeInterval>?

    /// A playable variant: where to fetch the bytes from, plus a
    /// progress hint. `url` may be `file://` (already-cached
    /// bookmark clip) or `https?://` (live Reolink CGI download URL,
    /// pre-signed with credentials or token).
    public struct Variant: Sendable, Hashable {
        public let url: URL
        public let file: SearchFile?
        /// Expected byte size if known. Reolink Search results carry
        /// this for files >0 bytes; bookmarks may not.
        public let expectedSize: Int64?

        public init(url: URL, file: SearchFile?, expectedSize: Int64? = nil) {
            self.url = url
            self.file = file
            // Prefer the explicit hint; fall back to the SearchFile.
            self.expectedSize = expectedSize
                ?? file?.size.map(Int64.init).flatMap { $0 > 0 ? $0 : nil }
        }
    }

    public init(
        id: String,
        displayName: String,
        cameraID: UUID,
        cameraName: String,
        channel: Int,
        startDate: Date?,
        endDate: Date?,
        detections: [DetectionType] = [],
        highQuality: Variant?,
        lowQuality: Variant?,
        initialQuality: RecordingQuality,
        initialTrim: ClosedRange<TimeInterval>? = nil
    ) {
        precondition(
            highQuality != nil || lowQuality != nil,
            "PlayableRecording must carry at least one quality variant"
        )
        self.id = id
        self.displayName = displayName
        self.cameraID = cameraID
        self.cameraName = cameraName
        self.channel = channel
        self.startDate = startDate
        self.endDate = endDate
        self.detections = detections
        self.highQuality = highQuality
        self.lowQuality = lowQuality
        // Honor the caller's preferred quality only if that variant
        // exists; otherwise fall through to whichever is available.
        let preferredAvailable = (initialQuality == .high && highQuality != nil)
            || (initialQuality == .low && lowQuality != nil)
        if preferredAvailable {
            self.initialQuality = initialQuality
        } else if highQuality != nil {
            self.initialQuality = .high
        } else {
            self.initialQuality = .low
        }
        self.initialTrim = initialTrim
    }

    /// That of its picture in Bookmarks Only.
    static func id(of bookmark: RecordingBookmark) -> ID { "bm:\(bookmark.id.uuidString)" }

    /// A bookmark's clip, on this device or on the camera. Only the main stream is ever bookmarked.
    /// - Parameters:
    ///   - id: That of the picture it was opened from, if that isn't the bookmark's own.
    ///   - file: The clip on the camera, as far as it is known.
    ///   - low: Its Low clip on the camera.
    ///   - detections: What was seen, if more is known by now than when it was bookmarked.
    init(
        bookmark: RecordingBookmark, id: String? = nil, cameraName: String, url: URL, fileName: String? = nil,
        file: SearchFile? = nil, low: SearchFile? = nil, detections: [DetectionType]? = nil
    ) {
        self.init(
            id: id ?? Self.id(of: bookmark),
            displayName: fileName ?? bookmark.sourceFileName ?? "Bookmark",
            cameraID: bookmark.cameraID,
            cameraName: cameraName,
            channel: bookmark.channel,
            startDate: file?.startDate ?? bookmark.startDate,
            endDate: file?.endDate ?? bookmark.endDate,
            detections: detections ?? bookmark.aiTagsAtMark.compactMap(DetectionType.init(rawValue:)),
            highQuality: .init(url: url, file: file),
            lowQuality: nil,
            initialQuality: .high
        )
        lowOnCamera = low
        bookmarkedName = fileName ?? bookmark.sourceFileName
    }

    /// The clip whose address the camera has to be asked for before `quality` can play. Nil
    /// when there is nothing to ask. A copy on this device goes when its bookmark is removed.
    func missingFile(for quality: RecordingQuality) throws -> SearchFile? {
        switch quality {
        case .low:
            return lowQuality == nil ? lowOnCamera : nil
        case .high:
            guard let high = highQuality, high.url.isFileURL, !FileManager.default.fileExists(atPath: high.url.path) else { return nil }
            guard let file = high.file else { throw ClipProblem.notOnDevice }
            return file
        }
    }

    /// Once the address of the `missingFile` is known.
    mutating func add(_ quality: RecordingQuality, at url: URL) {
        switch quality {
        case .low:
            guard let file = lowOnCamera else { return }
            lowQuality = Variant(url: url, file: file)
            lowOnCamera = nil
        case .high:
            highQuality = Variant(url: url, file: highQuality?.file)
        }
    }

    /// What is known by now about the same clip, when it is opened again.
    mutating func add(from newer: PlayableRecording) {
        if highQuality?.file == nil, let high = newer.highQuality { highQuality = high }
        guard lowQuality == nil else { return }
        lowQuality = newer.lowQuality
        lowOnCamera = newer.lowQuality == nil ? newer.lowOnCamera ?? lowOnCamera : nil
    }

    // MARK: - Convenience

    /// The variant for `quality`, or nil if this recording doesn't
    /// have that variant available.
    public func variant(for quality: RecordingQuality) -> Variant? {
        switch quality {
        case .low: lowQuality
        case .high: highQuality
        }
    }

    /// How many seconds into the file of `quality` this recording starts. The
    /// camera cuts its two streams at different moments, so the low-quality file
    /// can begin earlier or later. Negative when it begins later.
    func start(in quality: RecordingQuality) -> TimeInterval {
        guard let startDate, let fileStart = variant(for: quality)?.file?.startDate else { return 0 }
        return startDate.timeIntervalSince(fileStart)
    }

    /// Qualities the user can toggle between in the player. Order is
    /// stable (low, high) so the UI can render a segmented control
    /// consistently.
    public var availableQualities: [RecordingQuality] {
        var qs: [RecordingQuality] = []
        if lowQuality != nil { qs.append(.low) }
        if highQuality != nil { qs.append(.high) }
        return qs
    }

    /// `true` when the user can switch between low and high. False on
    /// camera/firmware combinations that only record one stream.
    public var canSwitchQuality: Bool { availableQualities.count > 1 }
}
