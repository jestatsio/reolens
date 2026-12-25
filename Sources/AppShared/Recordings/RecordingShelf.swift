import Foundation
import ReolinkAPI

/// One picture in Recordings: a clip, or a bookmark, whose clip can be gone from the camera.
struct RecordingItem: Identifiable, Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case clip(SearchFile, ClipDetails)
        case bookmark(RecordingBookmark)
    }

    let id: String
    let camera: CameraChannelKey
    let content: Content
    let isBookmarked: Bool

    /// Nil when the camera sent a time that can't be read.
    var start: Date? {
        switch content {
        case .clip(let file, _): file.startDate
        case .bookmark(let bookmark): bookmark.startDate
        }
    }

    var length: TimeInterval? {
        switch content {
        case .clip(let file, _): file.durationSeconds
        case .bookmark(let bookmark): bookmark.duration
        }
    }

    var detections: [DetectionType] {
        switch content {
        // The clip's own kinds are known before its details are.
        case .clip(let file, let details): details.detections.isEmpty ? file.triggers : details.detections
        case .bookmark(let bookmark): bookmark.aiTagsAtMark.compactMap(DetectionType.init(rawValue:))
        }
    }

    /// "Person, Animal", "Motion", or "Recording" without a kind.
    var title: String { detections.kindsLabel ?? "Recording" }
}

extension [DetectionType] {
    /// "Person, Animal", or "Motion" when nothing says more. Nil without a kind.
    var kindsLabel: String? {
        if isEmpty { return nil }
        let telling = filter { $0 != .motion }
        return (telling.isEmpty ? [.motion] : telling).map(\.label).joined(separator: ", ")
    }
}

extension RecordingItem {
    init(_ recording: ScopedRecording, details: ClipDetails = ClipDetails(), isBookmarked: Bool = false) {
        self.init(
            id: recording.id, camera: recording.cameraKey, content: .clip(recording.file, details), isBookmarked: isBookmarked
        )
    }

    init(_ bookmark: RecordingBookmark, camera: CameraChannelKey) {
        self.init(id: PlayableRecording.id(of: bookmark), camera: camera, content: .bookmark(bookmark), isBookmarked: true)
    }

    /// `recordings` with what is known about them so far. They must be newest first, as
    /// `RecordingsAutoPlay` needs them to find the clip a bookmark was made from.
    static func clips(
        _ recordings: [ScopedRecording],
        details: [CameraChannelKey: [SearchFile.ID: ClipDetails]] = [:],
        bookmarks: [RecordingBookmark] = []
    ) -> [RecordingItem] {
        let clips = Dictionary(grouping: recordings, by: \.cameraKey)
        var bookmarked = Set<ScopedRecording.ID>()
        for bookmark in bookmarks {
            guard let (camera, own) = clips.first(where: { $0.key.isCamera(bookmark.cameraID, channel: bookmark.channel) }),
                  let file = RecordingsAutoPlay.recording(for: bookmark, in: own.map(\.file)) else { continue }
            bookmarked.insert(ScopedRecording(file: file, cameraKey: camera).id)
        }
        return recordings.map {
            RecordingItem(
                $0, details: details[$0.cameraKey]?[$0.file.id] ?? ClipDetails(), isBookmarked: bookmarked.contains($0.id)
            )
        }
    }
}

/// What the person wants to see. Kinds and cameras that are empty mean all of them.
struct RecordingFilter: Equatable {
    var kinds: Set<DetectionType> = []
    var cameras: Set<CameraChannelKey> = []
    var bookmarksOnly = false

    var isOn: Bool { !kinds.isEmpty || !cameras.isEmpty || bookmarksOnly }

    func allows(_ item: RecordingItem) -> Bool {
        if bookmarksOnly, !item.isBookmarked { return false }
        // Not by the whole key: a renamed camera is still the one that was chosen.
        if !cameras.isEmpty, !cameras.contains(where: { $0.isCamera(item.camera.deviceID, channel: item.camera.channel) }) {
            return false
        }
        return kinds.isEmpty || !kinds.isDisjoint(with: item.detections)
    }

    /// A description isn't a bookmark.
    func allows(_ description: EventDescription) -> Bool {
        !bookmarksOnly && (kinds.isEmpty || kinds.contains(description.detection))
            && (cameras.isEmpty || cameras.contains { $0.isCamera(description.cameraID, channel: description.channel) })
    }
}

/// Clips and bookmarks in sections, newest first.
enum RecordingShelf {
    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let items: [RecordingItem]
    }

    /// An arrow key. SwiftUI's `MoveCommandDirection` doesn't exist on iPhone and iPad.
    enum Move {
        case up, down, left, right
    }

    private enum PartOfDay: String, CaseIterable {
        case evening = "Evening", afternoon = "Afternoon", morning = "Morning", night = "Night"
    }

    /// One day's clips: Evening, Afternoon, Morning, Night. Empty ones are left out.
    static func day(
        _ items: [RecordingItem], day: Date, filter: RecordingFilter, calendar: Calendar = .current
    ) -> [Section] {
        let midnight = calendar.startOfDay(for: day)
        let parts = Dictionary(grouping: newestFirst(items, filter)) { _, start in
            partOfDay(of: start, after: midnight, calendar: calendar)
        }
        return PartOfDay.allCases.compactMap { part in
            parts[part].map { Section(id: part.rawValue, title: part.rawValue, items: $0.map(\.item)) }
        }
    }

    /// A section for each day, for bookmarks and search. For Bookmarks Only pass only the
    /// items made from bookmarks, or a bookmarked clip shows twice.
    static func byDay(_ items: [RecordingItem], filter: RecordingFilter, calendar: Calendar = .current) -> [Section] {
        let days = Dictionary(grouping: newestFirst(items, filter)) { $0.start.map(calendar.startOfDay(for:)) }
        let style = Date.FormatStyle(
            date: .complete, time: .omitted,
            locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone
        )
        return days
            .sorted { ($0.key ?? .distantPast) > ($1.key ?? .distantPast) }
            .map { day, found in
                Section(
                    id: day.map { "\($0.timeIntervalSinceReferenceDate)" } ?? "none",
                    title: day?.formatted(style) ?? "No Date",
                    items: found.map(\.item)
                )
            }
    }

    /// Where an arrow key leads from `id`, in rows of `columns`. Nil at the edges. The
    /// first clip when nothing is selected, or the selected clip isn't shown anymore.
    static func step(from id: String?, _ move: Move, in sections: [Section], columns: Int) -> String? {
        let columns = max(1, columns)
        let shown = sections.map { $0.items.map(\.id) }.filter { !$0.isEmpty }
        guard let id, let section = shown.firstIndex(where: { $0.contains(id) }),
              let position = shown[section].firstIndex(of: id) else { return shown.first?.first }

        let ids = shown[section], column = position % columns
        let above = section > 0 ? shown[section - 1] : []
        let below = section + 1 < shown.count ? shown[section + 1] : []
        func startOfLastRow(_ ids: [String]) -> Int { (ids.count - 1) / columns * columns }

        switch move {
        case .left:
            return position > 0 ? ids[position - 1] : above.last
        case .right:
            return position + 1 < ids.count ? ids[position + 1] : below.first
        case .up:
            if position >= columns { return ids[position - columns] }
            return above.isEmpty ? nil : above[min(startOfLastRow(above) + column, above.count - 1)]
        case .down:
            // The last row can be too short to have a clip right below.
            if position < startOfLastRow(ids) { return ids[min(position + columns, ids.count - 1)] }
            return below.isEmpty ? nil : below[min(column, below.count - 1)]
        }
    }

    // MARK: - Internals

    /// A clip whose start can't be read comes last. Starts are read once, because that is slow.
    private static func newestFirst(
        _ items: [RecordingItem], _ filter: RecordingFilter
    ) -> [(item: RecordingItem, start: Date?)] {
        items
            .filter(filter.allows)
            .map { (item: $0, start: $0.start) }
            // By ID when they start together, so they don't change places as cameras answer.
            .sorted { ($0.start ?? .distantPast, $0.item.id) > ($1.start ?? .distantPast, $1.item.id) }
    }

    private static func partOfDay(of start: Date?, after midnight: Date, calendar: Calendar) -> PartOfDay {
        // One that began before the day goes with the day's first hours.
        guard let start, start >= midnight else { return .night }
        return switch calendar.component(.hour, from: start) {
        case 18...: .evening
        case 12...: .afternoon
        case 6...: .morning
        default: .night
        }
    }
}
