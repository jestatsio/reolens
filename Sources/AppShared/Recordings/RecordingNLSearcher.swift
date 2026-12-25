import Foundation
import ReolensCore
import ReolinkAPI

/// 0.6.0 — Turns prompts like "packages this week" into a structured
/// `RecordingIndex.Query` with plain word rules: detection types, a date
/// phrase and camera names. There is no language model, because its
/// guesses added filters that hid recordings.
public struct RecordingNLSearcher: Sendable {

    /// Cameras the user has in their roster. Used to resolve camera-
    /// name hints in prompts ("front door" → matching cameraIDs). The
    /// caller passes its `CameraStore` state in; we keep this struct
    /// pure (no environment lookups).
    public struct CameraHint: Sendable, Hashable {
        public let cameraID: UUID
        public let name: String

        public init(cameraID: UUID, name: String) {
            self.cameraID = cameraID
            self.name = name
        }
    }

    public init() {}

    /// Translate `prompt` to a `RecordingIndex.Query`. Always returns a
    /// valid query — at worst, "no filters" (the user sees the full
    /// retention window).
    public func plan(
        prompt: String,
        availableCameras: [CameraHint] = [],
        now: Date = Date()
    ) -> RecordingIndex.Query {
        let normalized = prompt
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return RecordingIndex.Query() }

        let tags = Self.parseTags(normalized)
        let dateRange = Self.parseDateRange(normalized, now: now)
        let cameraIDs = Self.parseCameraIDs(normalized, hints: availableCameras)

        return RecordingIndex.Query(
            tagFilter: tags,
            dateRange: dateRange,
            cameraIDs: cameraIDs,
            limit: nil
        )
    }

    // MARK: - Descriptions

    /// The descriptions with every word of `prompt` that means something, newest first.
    /// A word can also be in the camera's name, but not all of them: that finds a camera.
    public func matches(prompt: String, in descriptions: [EventDescription], now: Date = Date()) -> [EventDescription] {
        let words = SearchWords.set(
            SearchWords.split(prompt)
                .filter { $0.count > 2 && !Self.stopwords.contains($0) && !Self.fillers.contains($0) && Int($0) == nil }
                .joined(separator: " ")
        )
        guard !words.isEmpty else { return [] }
        let dates = Self.parseDateRange(prompt.lowercased(), now: now)
        return descriptions.filter { description in
            if let dates, !dates.contains(description.time) { return false }
            let text = SearchWords.set(description.text), name = SearchWords.set(description.cameraName)
            return words.isSubset(of: text.union(name)) && !words.isDisjoint(with: text.subtracting(name))
        }
        .sorted { $0.time > $1.time }
    }

    /// Words for dates, and words that say nothing about what is in a picture.
    private static let fillers = Set("""
        today yesterday last past this week weekend day days
        show find with from clip clips recording recordings video videos all for was were
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    // MARK: - Tag parsing

    /// Tag keyword table. Matched against whole words, so every
    /// accepted form is listed.
    private static let tagKeywords: [String: DetectionType] = [
        "people": .person,
        "person": .person,
        "persons": .person,
        "human": .person,
        "humans": .person,
        "kid": .person,
        "kids": .person,
        "child": .person,
        "children": .person,
        "visitors": .visitor,
        "visitor": .visitor,
        "doorbell": .visitor,
        "doorbells": .visitor,
        "packages": .packageDelivery,
        "package": .packageDelivery,
        "parcels": .packageDelivery,
        "parcel": .packageDelivery,
        "deliveries": .packageDelivery,
        "delivery": .packageDelivery,
        "vehicles": .vehicle,
        "vehicle": .vehicle,
        "cars": .vehicle,
        "car": .vehicle,
        "trucks": .vehicle,
        "truck": .vehicle,
        "vans": .vehicle,
        "van": .vehicle,
        "animals": .pet,
        "animal": .pet,
        "pets": .pet,
        "pet": .pet,
        "dogs": .pet,
        "dog": .pet,
        "cats": .pet,
        "cat": .pet,
        "faces": .face,
        "face": .face,
        "motion": .motion
    ]

    static func parseTags(_ prompt: String) -> Set<DetectionType> {
        Set(SearchWords.split(prompt).compactMap { tagKeywords[$0] })
    }

    // MARK: - Date parsing

    static func parseDateRange(_ prompt: String, now: Date) -> ClosedRange<Date>? {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday)?
            .addingTimeInterval(-1) ?? now

        // Today first — most specific to least specific.
        if prompt.contains("today") {
            return startOfToday...endOfToday
        }
        if prompt.contains("yesterday") {
            let startOfYesterday = cal.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
            let endOfYesterday = startOfToday.addingTimeInterval(-1)
            return startOfYesterday...endOfYesterday
        }
        if prompt.contains("last weekend") {
            // Last fully-completed Sat 00:00 → Sun 23:59:59.
            guard let weekendStart = previousWeekendStart(before: startOfToday, cal: cal),
                  let weekendEnd = cal.date(byAdding: .day, value: 2, to: weekendStart)?
                    .addingTimeInterval(-1) else { return nil }
            return weekendStart...weekendEnd
        }
        if prompt.contains("this weekend") {
            guard let weekendStart = currentOrUpcomingWeekendStart(from: startOfToday, cal: cal),
                  let weekendEnd = cal.date(byAdding: .day, value: 2, to: weekendStart)?
                    .addingTimeInterval(-1) else { return nil }
            return weekendStart...weekendEnd
        }
        if prompt.contains("this week") {
            guard let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start else { return nil }
            return weekStart...endOfToday
        }
        if prompt.contains("last week") {
            guard let thisWeekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start,
                  let lastWeekStart = cal.date(byAdding: .weekOfYear, value: -1, to: thisWeekStart),
                  let lastWeekEnd = cal.date(byAdding: .second, value: -1, to: thisWeekStart) else {
                return nil
            }
            return lastWeekStart...lastWeekEnd
        }
        // "last N days" / "past N days"
        if let n = extractLastNDays(from: prompt) {
            let start = cal.date(byAdding: .day, value: -n, to: startOfToday) ?? startOfToday
            return start...endOfToday
        }
        return nil
    }

    /// Looks for "last 7 days", "past 3 days", etc.
    private static func extractLastNDays(from prompt: String) -> Int? {
        // Minimal pattern: (last|past) <number> days
        let pattern = #/(last|past)\s+(\d+)\s+days?/#
        // safe: regex over user input; no-match is the common path.
        guard let match = try? pattern.firstMatch(in: prompt) else { return nil }
        return Int(match.output.2)
    }

    private static func previousWeekendStart(before day: Date, cal: Calendar) -> Date? {
        // Find the most recent Saturday strictly before `day`.
        let weekday = cal.component(.weekday, from: day)
        // weekday: Sunday=1, Monday=2, ..., Saturday=7
        let daysSinceSaturday: Int
        switch weekday {
        case 1: daysSinceSaturday = 8  // Sunday → previous Saturday (8 days back to "fully completed" Saturday)
        case 7: daysSinceSaturday = 7  // Saturday → previous Saturday
        default: daysSinceSaturday = weekday  // Mon..Fri → most recent Saturday is `weekday` days back
        }
        return cal.date(byAdding: .day, value: -daysSinceSaturday, to: day)
    }

    private static func currentOrUpcomingWeekendStart(from day: Date, cal: Calendar) -> Date? {
        let weekday = cal.component(.weekday, from: day)
        // weekday: Sunday=1, Monday=2, ..., Saturday=7
        switch weekday {
        case 7: return day  // Saturday — "this weekend" starts now
        case 1: return cal.date(byAdding: .day, value: -1, to: day) // Sunday — Saturday was yesterday
        default:
            let daysUntilSaturday = 7 - weekday
            return cal.date(byAdding: .day, value: daysUntilSaturday, to: day)
        }
    }

    // MARK: - Camera parsing

    static func parseCameraIDs(_ prompt: String, hints: [CameraHint]) -> Set<UUID> {
        // Whole words only, so "doorbell" doesn't name "Front Door".
        // "Camera" / "channel" / "the" / very short words are filtered
        // to avoid every prompt matching every camera.
        let promptWords = Set(SearchWords.split(prompt).filter { $0.count > 2 && !stopwords.contains($0) })
        return Set(hints.filter { !promptWords.isDisjoint(with: SearchWords.split($0.name)) }.map(\.cameraID))
    }

    private static let stopwords: Set<String> = [
        "camera", "cameras", "channel", "channels", "the", "and", "any",
        "hub", "home"
    ]
}
