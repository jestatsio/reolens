import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

@Suite("Clips of a day in sections")
struct RecordingShelfTests {
    private typealias Camera = CameraFilterBar.CameraChannelKey

    private static let door = Camera(deviceID: UUID(), channel: 0, label: "Front Door")
    private static let yard = Camera(deviceID: door.deviceID, channel: 1, label: "Backyard")

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    /// A time in November 2026.
    private static func time(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute, second: second))!
    }

    private static let today = time(17, 0)

    private static func recording(_ name: String, at start: Date, seconds: TimeInterval = 30, camera: Camera = door) throws -> ScopedRecording {
        let file = try SearchFile.made(name, from: ReolinkTime(date: start), to: ReolinkTime(date: start.addingTimeInterval(seconds)))
        return ScopedRecording(file: file, cameraKey: camera)
    }

    private static func item(
        _ name: String = "clip", at start: Date = time(17, 9), seconds: TimeInterval = 30,
        kinds: [DetectionType] = [], camera: Camera = door
    ) throws -> RecordingItem {
        RecordingItem(try recording(name, at: start, seconds: seconds, camera: camera), details: ClipDetails(detections: kinds))
    }

    private static func bookmark(at start: Date, camera: Camera = door, tags: [String] = [], file: String? = nil) -> RecordingBookmark {
        RecordingBookmark(
            cameraID: camera.deviceID, channel: camera.channel, startEpoch: start.timeIntervalSince1970,
            endEpoch: start.timeIntervalSince1970 + 30, aiTagsAtMark: tags, sourceFileName: file
        )
    }

    private static func names(_ section: RecordingShelf.Section?) -> [String] {
        (section?.items ?? []).map { item in
            switch item.content {
            case .clip(let file, _): file.name
            case .bookmark(let bookmark): bookmark.sourceFileName ?? "bookmark"
            }
        }
    }

    private func sections(_ items: [RecordingItem], _ filter: RecordingFilter = RecordingFilter()) -> [RecordingShelf.Section] {
        RecordingShelf.day(items, day: Self.today, filter: filter, calendar: Self.calendar)
    }

    // MARK: - One day

    @Test("borders go by the clock", arguments: [
        (23, 59, 59, "Evening"), (18, 0, 0, "Evening"),
        (17, 59, 59, "Afternoon"), (12, 0, 0, "Afternoon"),
        (11, 59, 0, "Morning"), (6, 0, 0, "Morning"),
        (5, 59, 0, "Night"), (0, 0, 0, "Night"),
    ])
    func borders(hour: Int, minute: Int, second: Int, title: String) throws {
        #expect(sections([try Self.item(at: Self.time(17, hour, minute, second))]).map(\.title) == [title])
    }

    @Test("sections and clips are newest first, and empty sections are left out")
    func newestFirst() throws {
        let sections = sections([
            try Self.item("8 AM", at: Self.time(17, 8)),
            try Self.item("7 PM", at: Self.time(17, 19)),
            try Self.item("9 AM", at: Self.time(17, 9)),
        ])
        #expect(sections.map(\.title) == ["Evening", "Morning"])
        #expect(Self.names(sections.last) == ["9 AM", "8 AM"])
    }

    @Test("a clip that began yesterday is under Night, and without a kind it reads \"Recording\"")
    func roundTheClock() throws {
        let sections = sections([
            try Self.item("overnight", at: Self.time(16, 23), seconds: 7_200),
            try Self.item("1 AM", at: Self.time(17, 1), seconds: 7_200, kinds: [.person]),
        ])
        #expect(sections.map(\.title) == ["Night"])
        #expect(Self.names(sections.last) == ["1 AM", "overnight"])
        #expect(sections.last?.items.last?.title == "Recording")
    }

    @Test("a clip whose start can't be read is the last one, not lost")
    func unreadableStart() throws {
        let never = ReolinkTime(year: -1_000_000_000, mon: 1, day: 1, hour: 20, min: 0, sec: 0)
        let broken = RecordingItem(ScopedRecording(file: try .made("broken", from: never, to: never), cameraKey: Self.door))
        #expect(broken.start == nil)
        #expect(broken.length == nil)

        let items = [broken, try Self.item("1 AM", at: Self.time(17, 1)), try Self.item("8 PM", at: Self.time(17, 20))]
        #expect(sections(items).map(\.title) == ["Evening", "Night"])
        #expect(Self.names(sections(items).last) == ["1 AM", "broken"])

        let days = RecordingShelf.byDay(items, filter: RecordingFilter(), calendar: Self.calendar)
        #expect(days.map(\.title) == ["Tuesday, November 17, 2026", "No Date"])
        #expect(Self.names(days.last) == ["broken"])
    }

    /// With bookmarks, because a clip's own time says nothing about which of the two hours it means.
    @Test("a day with a clock change has every clip once", arguments: [
        (DateComponents(year: 2026, month: 11, day: 1), 14),   // 1 AM comes twice
        (DateComponents(year: 2026, month: 3, day: 8), 10),    // no 2 AM
    ])
    func clockChange(day: DateComponents, atNight: Int) throws {
        let start = try #require(Self.calendar.date(from: day))
        let end = try #require(Self.calendar.date(byAdding: .day, value: 1, to: start))
        let items = stride(from: start, to: end, by: 1_800).map { RecordingItem(Self.bookmark(at: $0), camera: Self.door) }

        let sections = RecordingShelf.day(items, day: start, filter: RecordingFilter(), calendar: Self.calendar)
        #expect(sections.map(\.title) == ["Evening", "Afternoon", "Morning", "Night"])
        #expect(sections.map(\.items.count) == [12, 12, 12, atNight])
        #expect(sections.flatMap(\.items).map(\.id) == items.reversed().map(\.id))
    }

    // MARK: - What a clip is called

    @Test("\"Motion\" is left out when there is another kind, and the order is as given")
    func titles() throws {
        func title(_ kinds: [DetectionType]) throws -> String { try Self.item(kinds: kinds).title }
        #expect(try title([.motion, .person, .pet]) == "Person, Animal")
        #expect(try title([.pet, .person]) == "Animal, Person")
        #expect(try title([.motion]) == "Motion")
        #expect(try title([]) == "Recording")
    }

    @Test("a bookmark has the kinds that were saved with it, without the ones this version doesn't know")
    func bookmarkTitle() {
        let item = RecordingItem(Self.bookmark(at: Self.today, tags: ["motion", "pet", "dragon"]), camera: Self.door)
        #expect(item.detections == [.motion, .pet])
        #expect(item.title == "Animal")
        #expect(item.length == 30)
    }

    @Test("a clip shows the kinds of its file until its details are there")
    func kindsOfTheFile() throws {
        let noon = ReolinkTime(date: Self.time(17, 12))
        let file = try SearchFile.made("clip", from: noon, to: noon, trigger: .person)
        #expect(RecordingItem(ScopedRecording(file: file, cameraKey: Self.door)).detections == [.person])
    }

    @Test("\"Animal\" is only the word on screen: the saved value and the search words stay")
    func animal() {
        #expect(DetectionType.pet.label == "Animal")
        #expect(DetectionType.pet.rawValue == "pet")
        for word in ["pets", "animals"] {
            #expect(RecordingNLSearcher().plan(prompt: word).tagFilter == [.pet])
        }
    }

    // MARK: - Filter

    @Test("any of the chosen kinds is enough, and the camera must fit too")
    func filters() throws {
        let items = [
            try Self.item("person", at: Self.time(17, 11), kinds: [.motion, .person]),
            try Self.item("car", at: Self.time(17, 10), kinds: [.vehicle]),
            try Self.item("cat", at: Self.time(17, 9), kinds: [.pet]),
            try Self.item("person in the yard", at: Self.time(17, 8), kinds: [.person], camera: Self.yard),
            try Self.item("nothing", at: Self.time(17, 7)),
        ]
        func names(_ filter: RecordingFilter) -> [String] { sections(items, filter).flatMap { Self.names($0) } }

        #expect(names(RecordingFilter()).count == 5)
        #expect(names(RecordingFilter(kinds: [.person, .vehicle])) == ["person", "car", "person in the yard"])
        #expect(names(RecordingFilter(cameras: [Self.yard])) == ["person in the yard"])
        #expect(names(RecordingFilter(kinds: [.person], cameras: [Self.door])) == ["person"])
        #expect(names(RecordingFilter(kinds: [.face])).isEmpty)

        #expect(!RecordingFilter().isOn)
        #expect(RecordingFilter(kinds: [.person]).isOn)
        #expect(RecordingFilter(cameras: [Self.door]).isOn)
        #expect(RecordingFilter(bookmarksOnly: true).isOn)
    }

    @Test("a camera that was renamed is still the chosen one, and its neighbor on the hub isn't")
    func renamedCamera() throws {
        let before = Camera(deviceID: Self.door.deviceID, channel: Self.door.channel, label: "Porch")
        let items = [try Self.item("door"), try Self.item("yard", camera: Self.yard)]
        #expect(sections(items, RecordingFilter(cameras: [before])).flatMap { Self.names($0) } == ["door"])
    }

    // MARK: - Bookmarks

    @Test("Bookmarks Only has the bookmarks of all days, by day, also when the clip is gone from the camera")
    func bookmarksByDay() throws {
        let items = [
            RecordingItem(Self.bookmark(at: Self.time(3, 9), file: "gone"), camera: Self.yard),
            RecordingItem(Self.bookmark(at: Self.time(17, 8), file: "early"), camera: Self.door),
            RecordingItem(Self.bookmark(at: Self.time(17, 20), file: "late"), camera: Self.door),
            try Self.item("not bookmarked"),
        ]
        let days = RecordingShelf.byDay(items, filter: RecordingFilter(bookmarksOnly: true), calendar: Self.calendar)
        #expect(days.map(\.title) == ["Tuesday, November 17, 2026", "Tuesday, November 3, 2026"])
        #expect(days.map { Self.names($0) } == [["late", "early"], ["gone"]])
        #expect(Set(days.map(\.id)).count == 2)
    }

    @Test("a clip is bookmarked when the bookmark names it, or began at its time and names none")
    func bookmarkedClips() throws {
        let nine = Self.time(17, 9), ten = Self.time(17, 10), eleven = Self.time(17, 11)
        let clips = [
            try Self.recording("c", at: eleven), try Self.recording("b", at: ten), try Self.recording("a", at: nine),
            // The same file name on another camera.
            try Self.recording("a", at: nine, camera: Self.yard),
        ]
        func bookmarked(_ bookmarks: RecordingBookmark...) -> [String] {
            RecordingItem.clips(clips, bookmarks: bookmarks).filter(\.isBookmarked).map(\.id)
        }
        #expect(bookmarked(Self.bookmark(at: nine, file: "a")) == [clips[2].id])
        #expect(bookmarked(Self.bookmark(at: nine, camera: Self.yard, file: "a")) == [clips[3].id])
        #expect(bookmarked(Self.bookmark(at: ten.addingTimeInterval(5))) == [clips[1].id])
        // Its clip is gone, so the one at the same time is another one.
        #expect(bookmarked(Self.bookmark(at: eleven, file: "gone")) == [])
        #expect(bookmarked(Self.bookmark(at: Self.time(16, 9))) == [])
    }

    @Test("clips get the details of their own camera")
    func details() throws {
        let clips = [try Self.recording("a", at: Self.today), try Self.recording("a", at: Self.today, camera: Self.yard)]
        let items = RecordingItem.clips(clips, details: [Self.yard: ["a": ClipDetails(detections: [.vehicle])]])
        #expect(items.map(\.title) == ["Recording", "Vehicle"])
        #expect(items.map(\.id) == clips.map(\.id))
    }

    // MARK: - Arrow keys

    @Test("arrow keys go through rows and sections, and nowhere at the edges")
    func arrowKeys() {
        func section(_ name: String, _ count: Int) -> RecordingShelf.Section {
            let items = (0..<count).map {
                RecordingItem(id: "\(name)\($0)", camera: Self.door, content: .bookmark(Self.bookmark(at: Self.today)), isBookmarked: true)
            }
            return RecordingShelf.Section(id: name, title: name, items: items)
        }
        // a0 a1 a2   b0 b1   c0 c1 c2
        // a3 a4              c3
        let sections = [section("a", 5), section("b", 2), section("c", 4)]
        let steps: [(from: String?, move: RecordingShelf.Move, to: String?)] = [
            ("a2", .right, "a3"), ("a4", .right, "b0"), ("c3", .right, nil),
            ("a3", .left, "a2"), ("b0", .left, "a4"), ("a0", .left, nil),
            ("a0", .down, "a3"), ("a2", .down, "a4"), ("a4", .down, "b1"), ("b1", .down, "c1"), ("c0", .down, "c3"), ("c3", .down, nil),
            ("a4", .up, "a1"), ("b1", .up, "a4"), ("c2", .up, "b1"), ("c0", .up, "b0"), ("a1", .up, nil),
            (nil, .down, "a0"), ("filtered out", .right, "a0"),
        ]
        for step in steps {
            #expect(
                RecordingShelf.step(from: step.from, step.move, in: sections, columns: 3) == step.to,
                "\(step.move) from \(step.from ?? "nothing")"
            )
        }
        #expect(RecordingShelf.step(from: nil, .down, in: [], columns: 3) == nil)
    }
}

extension SearchFile {
    /// A clip as `Search` returns it.
    static func made(_ name: String, from start: ReolinkTime, to end: ReolinkTime, trigger: DetectionType? = nil) throws -> SearchFile {
        struct Wire: Encodable {
            let name: String, StartTime: ReolinkTime, EndTime: ReolinkTime, trigger: Int
        }
        let wire = Wire(name: name, StartTime: start, EndTime: end, trigger: trigger?.bit ?? 0)
        return try JSONDecoder().decode(SearchFile.self, from: JSONEncoder().encode(wire))
    }
}
