import Testing
import Foundation
@testable import AppShared
import ReolinkAPI

/// 0.6.0 — `RecordingNLSearcher` is the deterministic prompt → query
/// translator. These tests pin it against the documented prompt forms.
@Suite("RecordingNLSearcher (deterministic)")
struct RecordingNLSearcherTests {

    // MARK: - Tag parsing

    @Test("\"packages this week\" extracts the packageDelivery tag")
    func tagSingularPlural() {
        let searcher = RecordingNLSearcher()
        let q = searcher.plan(prompt: "packages this week")
        #expect(q.tagFilter == [.packageDelivery])
    }

    @Test("\"any vehicles or people yesterday\" extracts both tags")
    func tagMultiple() {
        let searcher = RecordingNLSearcher()
        let q = searcher.plan(prompt: "any vehicles or people yesterday")
        #expect(q.tagFilter == [.vehicle, .person])
    }

    @Test("\"visitor at the door\" maps doorbell-style language to visitor tag")
    func tagDoorbellSynonym() {
        let searcher = RecordingNLSearcher()
        let q = searcher.plan(prompt: "any visitor at the door")
        #expect(q.tagFilter.contains(.visitor))
    }

    @Test("Empty prompt produces an empty (= unfiltered) query")
    func emptyPrompt() {
        let searcher = RecordingNLSearcher()
        let q = searcher.plan(prompt: "   ")
        #expect(q.tagFilter.isEmpty)
        #expect(q.dateRange == nil)
        #expect(q.cameraIDs.isEmpty)
    }

    // MARK: - Date parsing

    @Test("\"today\" yields a today-anchored range covering the full day")
    func dateToday() {
        let searcher = RecordingNLSearcher()
        let now = anchorDate(hour: 14)
        let q = searcher.plan(prompt: "people today", now: now)
        let range = q.dateRange
        try? #require(range != nil)
        let cal = Calendar.current
        #expect(cal.isDate(range!.lowerBound, inSameDayAs: now))
        #expect(cal.isDate(range!.upperBound, inSameDayAs: now))
    }

    @Test("\"yesterday\" yields a yesterday-anchored range")
    func dateYesterday() {
        let searcher = RecordingNLSearcher()
        let now = anchorDate(hour: 14)
        let q = searcher.plan(prompt: "vehicles yesterday", now: now)
        let range = q.dateRange
        try? #require(range != nil)
        let cal = Calendar.current
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
        #expect(cal.isDate(range!.lowerBound, inSameDayAs: yesterday))
        #expect(cal.isDate(range!.upperBound, inSameDayAs: yesterday))
    }

    @Test("\"last 7 days\" yields a week-anchored range")
    func dateLastNDays() {
        let searcher = RecordingNLSearcher()
        let now = anchorDate(hour: 14)
        let q = searcher.plan(prompt: "any people last 7 days", now: now)
        let range = q.dateRange
        try? #require(range != nil)
        let days = Calendar.current.dateComponents(
            [.day],
            from: range!.lowerBound,
            to: range!.upperBound
        ).day ?? 0
        #expect(days == 7)
    }

    @Test("\"this week\" yields a range starting at the week's start")
    func dateThisWeek() {
        let searcher = RecordingNLSearcher()
        let now = anchorDate(hour: 14)
        let q = searcher.plan(prompt: "anything this week", now: now)
        let range = q.dateRange
        try? #require(range != nil)
        // Lower bound must be the start of the week containing `now`.
        let weekStart = Calendar.current.dateInterval(of: .weekOfYear, for: now)!.start
        #expect(range!.lowerBound == weekStart)
    }

    // MARK: - Camera parsing

    @Test("Camera name token in prompt restricts to that camera's ID")
    func cameraTokenMatch() {
        let searcher = RecordingNLSearcher()
        let driveway = RecordingNLSearcher.CameraHint(cameraID: UUID(), name: "Driveway")
        let porch = RecordingNLSearcher.CameraHint(cameraID: UUID(), name: "Porch")
        let q = searcher.plan(
            prompt: "people at the driveway",
            availableCameras: [driveway, porch]
        )
        #expect(q.cameraIDs == [driveway.cameraID])
    }

    @Test("Generic camera words (\"camera\", \"channel\") don't match every camera")
    func cameraStopwordsFilter() {
        let searcher = RecordingNLSearcher()
        let hint = RecordingNLSearcher.CameraHint(cameraID: UUID(), name: "Camera 1")
        let q = searcher.plan(
            prompt: "anything on the camera",
            availableCameras: [hint]
        )
        #expect(q.cameraIDs.isEmpty)
    }

    @Test("A camera name matches whole words only")
    func wholeWordCameraNames() {
        let door = RecordingNLSearcher.CameraHint(cameraID: UUID(), name: "Front Door")
        let searcher = RecordingNLSearcher()
        #expect(searcher.plan(prompt: "who rang the doorbell", availableCameras: [door]).cameraIDs.isEmpty)
        #expect(searcher.plan(prompt: "front door", availableCameras: [door]).cameraIDs == [door.cameraID])
    }

    // MARK: - Whole phrases

    @Test("Accents don't matter in a camera name")
    func accents() {
        let cafe = RecordingNLSearcher.CameraHint(cameraID: UUID(), name: "Caf\u{E9}")
        #expect(RecordingNLSearcher().plan(prompt: "people at the cafe", availableCameras: [cafe]).cameraIDs == [cafe.cameraID])
    }

    @Test("A phrase filters only by what its words say", arguments: [
        ("people in the driveway today", [.person], "Driveway", "today"),
        ("any deliveries yesterday", [.packageDelivery], nil, "yesterday"),
        ("dogs in the backyard this week", [.pet], "Backyard", "this week"),
        ("who rang the doorbell last weekend", [.visitor], nil, "last weekend"),
        ("cars last 3 days", [.vehicle], nil, "last 3 days"),
        ("front door", [], "Front Door", ""),
        ("trucks last week", [.vehicle], nil, "last week"),
        ("kids in the back yard today", [.person], nil, "today"),
        ("anything yesterday", [], nil, "yesterday"),
        ("recordings from this weekend", [], nil, "this weekend"),
        ("what happened last week", [], nil, "last week"),
        ("carport today", [], nil, "today"),
        ("doorbells yesterday", [.visitor], nil, "yesterday"),
        ("persons today", [.person], nil, "today")
    ] as [(String, Set<DetectionType>, String?, String)])
    func wholePhrase(phrase: String, types: Set<DetectionType>, camera: String?, dates: String) throws {
        let cameras = ["Driveway", "Front Door", "Backyard"].map {
            RecordingNLSearcher.CameraHint(cameraID: UUID(), name: $0)
        }
        let now = try #require(Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 16, hour: 14)
        ))
        let query = RecordingNLSearcher().plan(prompt: phrase, availableCameras: cameras, now: now)
        #expect(query.tagFilter == types)
        #expect(query.cameraIDs == Set(cameras.filter { $0.name == camera }.map(\.cameraID)))
        #expect(query.dateRange == RecordingNLSearcher.parseDateRange(dates, now: now))
    }

    // MARK: - Helpers

    /// Construct a Date anchored to a known hour of today so the
    /// today / yesterday / week tests are stable.
    private func anchorDate(hour: Int) -> Date {
        let cal = Calendar.current
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
    }
}
