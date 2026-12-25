import Foundation
import ReolinkAPI
import SwiftUI
import Testing
@testable import AppShared

@Suite("The grid of clips")
struct RecordingGridTests {
    private static let door = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Front Door")

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    private static func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// Begins at 3:26 PM in New York.
    private static func bookmark(seconds: TimeInterval) -> RecordingBookmark {
        let start = date(12, 24, 15, 26).timeIntervalSince1970
        return RecordingBookmark(
            cameraID: door.deviceID, channel: 0, startEpoch: start, endEpoch: start + seconds, aiTagsAtMark: ["person"]
        )
    }

    private static func clip(
        _ kinds: [DetectionType] = [.person], isBookmarked: Bool = false
    ) -> RecordingItem {
        let start = ReolinkTime(year: 2026, mon: 12, day: 24, hour: 15, min: 26, sec: 0)
        let end = ReolinkTime(year: 2026, mon: 12, day: 24, hour: 15, min: 26, sec: 36)
        let file = SearchFile(name: "high", StartTime: start, EndTime: end)
        return RecordingItem(
            ScopedRecording(file: file, cameraKey: door), details: ClipDetails(detections: kinds),
            isBookmarked: isBookmarked
        )
    }

    /// The system puts a narrow space before "PM".
    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ") }

    // MARK: - Pictures

    @Test("columns fit the drawings", arguments: [
        (1_060, false, 4), (934, false, 3), (390, false, 2), (320, false, 1), (390, true, 1), (1_060, true, 3), (2_200, false, 8),
    ])
    func columns(width: CGFloat, largeText: Bool, count: Int) {
        #expect(RecordingGrid<EmptyView>.columns(width: width, largeText: largeText).count == count)
    }

    @Test("a grid that has no width yet still has a column")
    func noWidth() {
        #expect(RecordingGrid<EmptyView>.columns(width: 0, largeText: false).count == 1)
    }

    @Test("VoiceOver hears what was seen, the camera, the time, the length and the bookmark")
    func spoken() {
        let locale = Locale(identifier: "en_US"), zone = Self.calendar.timeZone
        let marked = RecordingItem(Self.bookmark(seconds: 36), camera: Self.door)
        #expect(plain(marked.spoken(showsCamera: true, locale: locale, timeZone: zone))
            == "Person, Front Door, 3:26 PM, 36 seconds, bookmarked")
        #expect(plain(marked.spoken(showsCamera: false, locale: locale, timeZone: zone))
            == "Person, 3:26 PM, 36 seconds, bookmarked")
        // The device's own time zone, because a camera's times have none.
        #expect(plain(Self.clip().spoken(showsCamera: true, locale: locale)) == "Person, Front Door, 3:26 PM, 36 seconds")
    }

    @Test("a clip whose times can't be read has neither time nor length")
    func unreadable() {
        // An end before the start.
        let item = RecordingItem(Self.bookmark(seconds: -5), camera: Self.door)
        #expect(item.lengthLabel == nil)
        #expect(!item.spoken(showsCamera: true).contains("second"))
    }

    @Test("the menu offers Low only when there is a Low clip, and saving only for a bookmark")
    func menu() {
        #expect(RecordingAction.all(for: Self.clip(), hasLow: false) == [.play(.high), .bookmark])
        #expect(RecordingAction.all(for: Self.clip(), hasLow: true) == [.play(.low), .play(.high), .bookmark])
        #expect(RecordingAction.all(for: Self.clip(isBookmarked: true), hasLow: false) == [.play(.high), .save, .removeBookmark])
    }

    @Test("a bookmark shares the picture of its clip")
    func picture() {
        let start = Self.date(12, 24).timeIntervalSince1970
        let bookmark = RecordingBookmark(
            cameraID: Self.door.deviceID, channel: 0, startEpoch: start, endEpoch: start + 30, sourceFileName: "high"
        )
        #expect(RecordingItem(bookmark, camera: Self.door).pictureRequest == Self.clip().pictureRequest)
    }

    // MARK: - Filter

    @Test("the filter menu says that it is on only when a filter is set")
    func filterLabel() {
        #expect(RecordingFilter().menuLabel == "Filter")
        #expect(RecordingFilter(kinds: [.person]).menuLabel == "Filter, on")
        #expect(RecordingFilter(cameras: [Self.door]).menuLabel == "Filter, on")
        #expect(RecordingFilter(bookmarksOnly: true).menuLabel == "Filter, on")
    }

    @Test("a camera that was chosen under an older name can be turned off")
    func renamedCamera() {
        let before = CameraChannelKey(deviceID: Self.door.deviceID, channel: 0, label: "Porch")
        var filter = RecordingFilter(cameras: [before])
        #expect(filter.shows(Self.door))
        filter.show(Self.door, false)
        #expect(!filter.isOn)
        filter.show(Self.door, true)
        #expect(filter.cameras == [Self.door])
    }

    // MARK: - Day

    @Test("the arrows go a day back and forth, and not past today")
    func step() {
        let now = Self.date(12, 24, 15)
        func step(_ day: Date, _ days: Int) -> Date? { RecordingDays.step(from: day, by: days, now: now, calendar: Self.calendar) }
        #expect(step(now, -1) == Self.date(12, 23))
        #expect(step(Self.date(12, 23, 9), 1) == Self.date(12, 24))
        #expect(step(now, 1) == nil)
        #expect(step(Self.date(12, 24), 1) == nil)
    }

    @Test("a day across the clock change is still one day")
    func clockChange() {
        // 25 hours long.
        let day = Self.date(11, 1)
        #expect(RecordingDays.step(from: day, by: 1, now: Self.date(12, 24), calendar: Self.calendar) == Self.date(11, 2))
    }

    @Test("today and yesterday have names, and another year is named")
    func dayTitle() {
        let now = Self.date(12, 24, 15)
        func title(_ day: Date) -> String {
            RecordingDays.title(of: day, now: now, calendar: Self.calendar, locale: Locale(identifier: "en_US"))
        }
        #expect(title(Self.date(12, 24, 1)) == "Today")
        #expect(title(Self.date(12, 23, 23)) == "Yesterday")
        #expect(title(Self.date(12, 22)) == "Tue, Dec 22")
        #expect(title(Self.date(12, 24, year: 2025)) == "Dec 24, 2025")
    }

    @Test("a month has its days under the right weekdays", arguments: [(1, 2), (2, 1)])
    func month(firstWeekday: Int, blanks: Int) {
        var calendar = Self.calendar
        calendar.firstWeekday = firstWeekday
        // December 1, 2026 is a Tuesday.
        let month = RecordingMonth(of: Self.date(12, 24), calendar: calendar)
        #expect(month.start == Self.date(12, 1))
        #expect(month.days.count == 31)
        #expect(month.days.last == Self.date(12, 31))
        #expect(month.blanks == blanks)
    }

    @Test("the calendar turns back, and not to a month that hasn't begun")
    func turning() {
        let now = Self.date(12, 24), month = RecordingMonth(of: now, calendar: Self.calendar)
        let before = month.turned(by: -1, now: now, calendar: Self.calendar)
        #expect(before?.start == Self.date(11, 1))
        #expect(before?.turned(by: 1, now: now, calendar: Self.calendar) == month)
        #expect(month.turned(by: 1, now: now, calendar: Self.calendar) == nil)
    }

    // MARK: - What shows

    private func state(
        _ shown: Int, hasClips: Bool = false, _ filter: RecordingFilter = RecordingFilter(), isLoading: Bool = false,
        isLoadingDetails: Bool = false, hasLoadedBookmarks: Bool = true, missing: String? = nil, error: String? = nil,
        cannotSearch: String? = nil
    ) -> RecordingsState {
        RecordingsState(
            shown: shown, hasClips: hasClips, filter: filter, isLoading: isLoading, isLoadingDetails: isLoadingDetails,
            hasLoadedBookmarks: hasLoadedBookmarks, missing: missing, error: error, cannotSearch: cannotSearch
        )
    }

    @Test("an empty day says so only once nothing can come anymore")
    func emptyDay() {
        #expect(state(0, isLoading: true) == .loading)
        #expect(state(0) == .noClips)
        // Clips that are there show, whatever else is coming.
        #expect(state(3, hasClips: true, isLoading: true) == .clips)
    }

    @Test("a filter that hides every clip isn't an empty day, and waits for the kinds")
    func nothingMatches() {
        let people = RecordingFilter(kinds: [.person]), door = RecordingFilter(cameras: [Self.door])
        #expect(state(0, hasClips: true, people) == .noMatch)
        #expect(state(0, hasClips: true, people, isLoadingDetails: true) == .loading)
        // The camera of a clip is known from the start.
        #expect(state(0, hasClips: true, door, isLoadingDetails: true) == .noMatch)
        #expect(state(0, people) == .noClips)
    }

    @Test("bookmarks don't wait for the day, nor fail with it")
    func bookmarksOnly() {
        let filter = RecordingFilter(bookmarksOnly: true)
        #expect(state(2, filter, isLoading: true, error: "no answer") == .clips)
        #expect(state(0, filter, isLoading: true) == .noMatch)
        #expect(state(0, filter, hasLoadedBookmarks: false) == .loading)
    }

    @Test("a camera that didn't answer isn't an empty day, but the clips of the others still show")
    func missingCamera() {
        let text = "Couldn't load clips from Front Door."
        #expect(state(0, missing: text) == .failed(text))
        #expect(state(0, isLoading: true, missing: text) == .loading)
        #expect(state(3, hasClips: true, missing: text) == .clips)
        // The filter can be on that camera only.
        #expect(state(0, hasClips: true, RecordingFilter(cameras: [Self.door]), missing: text) == .failed(text))
        #expect(state(0, hasClips: true, RecordingFilter(kinds: [.person]), isLoadingDetails: true, missing: text) == .loading)
        #expect(state(0, RecordingFilter(bookmarksOnly: true), missing: text) == .noMatch)
    }

    @Test("an error takes the place of the clips")
    func failed() {
        #expect(state(3, hasClips: true, error: "no answer") == .failed("no answer"))
    }

    @Test("cameras that can't be searched aren't loading and haven't failed, and their bookmarks still show")
    func cannotSearch() {
        let text = "Reolens can't look up recordings on Front Door, because its web access is off or missing."
        #expect(state(0, cannotSearch: text) == .cannotSearch(text))
        #expect(state(0, isLoading: true, missing: "missing", error: "no answer", cannotSearch: text) == .cannotSearch(text))
        #expect(state(2, RecordingFilter(bookmarksOnly: true), cannotSearch: text) == .clips)
        #expect(state(0, RecordingFilter(bookmarksOnly: true), cannotSearch: text) == .noMatch)
        #expect(RecordingsState.cannotSearch(text).subtitle(shown: 0, isLoading: true).isEmpty)
    }

    // MARK: - Alerts

    @Test("an alert that arrives turns the filter off, so that its clip or the error shows")
    func alertArrives() {
        let now = Self.date(12, 24, 15), target = Self.date(12, 24, 9)
        var filter = RecordingFilter(kinds: [.vehicle], bookmarksOnly: true), alert = RecordingsAlert(at: nil, now: now)
        alert.arrive(at: target, filter: &filter, now: now)
        #expect(alert.pending == target)
        #expect(!filter.isOn)
        #expect(state(0, filter, error: "no answer") == .failed("no answer"))
        #expect(state(3, hasClips: true, filter) == .clips)
    }

    @Test("an alert's clip opens once, and without one that is said until another day is picked")
    func alertClip() {
        let now = Date(), target = now.addingTimeInterval(-3600)
        let file = SearchFile(
            name: "a", StartTime: ReolinkTime(date: target), EndTime: ReolinkTime(date: target.addingTimeInterval(30))
        )
        var alert = RecordingsAlert(at: target, now: now)
        let first = alert.takeClip(from: [file]), second = alert.takeClip(from: [file])
        #expect(first == file)
        #expect(second == nil)
        #expect(alert.missed == nil)

        alert = RecordingsAlert(at: target, now: now)
        let none = alert.takeClip(from: [])
        #expect(none == nil)
        #expect(alert.missed == target)
        alert.show(target)
        #expect(alert.missed == target)
        alert.show(target.addingTimeInterval(-3 * 86_400))
        #expect(alert.missed == nil)
    }

    @MainActor
    @Test("clips are sorted again only when something about them has changed")
    func remembered() {
        let shelf = Remembered<Int, String>()
        var made = 0
        func output(_ input: Int) -> String {
            shelf.output(for: input) {
                made += 1
                return "\(input)"
            }
        }
        #expect(output(1) == "1")
        #expect(output(1) == "1")
        #expect(made == 1)
        #expect(output(2) == "2")
        #expect(made == 2)
    }

    @Test("the number of clips is under the title, or that more can come")
    func subtitle() {
        #expect(RecordingsState.clips.subtitle(shown: 14, isLoading: false) == "14 clips")
        #expect(RecordingsState.clips.subtitle(shown: 1, isLoading: false) == "1 clip")
        #expect(RecordingsState.clips.subtitle(shown: 3, isLoading: true) == "Loading…")
        #expect(RecordingsState.loading.subtitle(shown: 0, isLoading: false) == "Loading…")
        #expect(RecordingsState.failed("no answer").subtitle(shown: 0, isLoading: false).isEmpty)
    }
}
