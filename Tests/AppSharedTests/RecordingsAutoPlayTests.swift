import Testing
import Foundation
import ReolinkAPI
@testable import AppShared

@Suite("Finding the clip for an alert")
struct RecordingsAutoPlayTests {
    static let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 12))!

    /// A clip that starts `start` seconds after noon.
    static func clip(_ name: String, start: TimeInterval, seconds: TimeInterval = 60) throws -> SearchFile {
        func time(_ date: Date) -> String {
            let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            return #"{"year":\#(c.year!),"mon":\#(c.month!),"day":\#(c.day!),"hour":\#(c.hour!),"min":\#(c.minute!),"sec":\#(c.second!)}"#
        }
        let from = noon.addingTimeInterval(start)
        let json = #"{"name":"\#(name)","StartTime":\#(time(from)),"EndTime":\#(time(from.addingTimeInterval(seconds)))}"#
        return try JSONDecoder().decode(SearchFile.self, from: Data(json.utf8))
    }

    @Test("the clip that covers the alert wins over a nearer start")
    func containing() throws {
        let clips = [try Self.clip("long", start: -600, seconds: 900), try Self.clip("next", start: 310)]
        #expect(RecordingsAutoPlay.bestMatch(for: Self.noon.addingTimeInterval(290), in: clips)?.name == "long")
    }

    @Test("otherwise the nearest clip within five minutes, measured from its nearer end")
    func nearest() throws {
        let clips = [try Self.clip("before", start: -400, seconds: 300), try Self.clip("after", start: 200)]
        #expect(RecordingsAutoPlay.bestMatch(for: Self.noon, in: clips)?.name == "before")
    }

    @Test("no clip close enough means no clip, never an unrelated one")
    func none() throws {
        let clips = [try Self.clip("later", start: 301)]
        #expect(RecordingsAutoPlay.bestMatch(for: Self.noon, in: clips) == nil)
        #expect(RecordingsAutoPlay.bestMatch(for: Self.noon, in: []) == nil)
    }

    @Test("where two clips meet, the one that starts there wins, as the list is newest first")
    func backToBack() throws {
        let clips = [try Self.clip("second", start: 60), try Self.clip("first", start: 0)]
        #expect(RecordingsAutoPlay.bestMatch(for: Self.noon.addingTimeInterval(60), in: clips)?.name == "second")
    }

    @Test("a bookmark accepts a smaller gap")
    func bookmark() throws {
        let clips = [try Self.clip("later", start: 120)]
        #expect(RecordingsAutoPlay.bestMatch(for: Self.noon, in: clips, within: 90) == nil)
    }

    @Test("a bookmark with a file name finds that file only, one without goes by time")
    func bookmarkedRecording() throws {
        let clips = [try Self.clip("neighbor", start: 0), try Self.clip("saved", start: 60)]
        func bookmark(_ name: String?) -> RecordingBookmark {
            let start = Self.noon.addingTimeInterval(10).timeIntervalSince1970
            return RecordingBookmark(cameraID: UUID(), channel: 0, startEpoch: start, endEpoch: start + 5, sourceFileName: name)
        }
        #expect(RecordingsAutoPlay.recording(for: bookmark("saved"), in: clips)?.name == "saved")
        #expect(RecordingsAutoPlay.recording(for: bookmark("deleted"), in: clips) == nil)
        #expect(RecordingsAutoPlay.recording(for: bookmark(nil), in: clips)?.name == "neighbor")
    }

    @Test("a bookmark plays from its offline copy, then from the list, and says why when it can't")
    func bookmarkedClipSource() throws {
        let saved = try Self.clip("saved", start: 0)
        let bookmark = try #require(RecordingBookmark(file: saved, cameraID: UUID(), channel: 0, detections: []))
        let others = [try Self.clip("neighbor", start: 60)]
        func source(_ files: [SearchFile], day: Date?, offline: Bool) -> RecordingsAutoPlay.BookmarkSource {
            RecordingsAutoPlay.source(for: bookmark, in: files, loadedDay: day, hasOfflineCopy: offline)
        }
        #expect(source([saved], day: Self.noon, offline: true) == .offlineCopy)
        #expect(source([saved], day: Self.noon, offline: false) == .recording(saved))
        #expect(source(others, day: Self.noon, offline: true) == .offlineCopy)
        #expect(source(others, day: Self.noon, offline: false) == .goneFromCamera)
        #expect(source(others, day: Self.noon.addingTimeInterval(86_400), offline: false) == .dayNotOpen)
        #expect(source([], day: nil, offline: false) == .dayNotOpen)
        #expect(source([], day: nil, offline: true) == .offlineCopy)

        // Without a name the list is only searched by time, so the bookmark's own copy is safer.
        let start = Self.noon.timeIntervalSince1970
        let unnamed = RecordingBookmark(cameraID: UUID(), channel: 0, startEpoch: start, endEpoch: start + 60)
        #expect(RecordingsAutoPlay.source(for: unnamed, in: others, loadedDay: Self.noon, hasOfflineCopy: true) == .offlineCopy)
        #expect(RecordingsAutoPlay.source(for: unnamed, in: others, loadedDay: Self.noon, hasOfflineCopy: false) == .recording(others[0]))
    }

    @Test("a request for the current time asks for the day, an older one is an alert")
    func requestKind() {
        let old = Self.noon.addingTimeInterval(-EventNotifier.liveTapThreshold)
        #expect(RecordingsAutoPlay.alert(at: old, now: Self.noon) == old)
        #expect(RecordingsAutoPlay.alert(at: Self.noon.addingTimeInterval(-5), now: Self.noon) == nil)
        #expect(RecordingsAutoPlay.alert(at: nil, now: Self.noon) == nil)
    }

    @Test("a bookmark keeps the file name and every known detection")
    func bookmarkFromFile() throws {
        let file = try Self.clip("Rec_01.mp4", start: 0, seconds: 30)
        let camera = UUID()
        let bookmark = try #require(RecordingBookmark(file: file, cameraID: camera, channel: 2, detections: [.person, .packageDelivery]))
        #expect(bookmark.cameraID == camera)
        #expect(bookmark.channel == 2)
        #expect(bookmark.endEpoch - bookmark.startEpoch == 30)
        #expect(bookmark.aiTagsAtMark == ["person", "packageDelivery"])
        #expect(bookmark.sourceFileName == "Rec_01.mp4")
    }

    @Test("the same file name on two hubs is two rows")
    func rowIDs() throws {
        let file = try Self.clip("Rec_01.mp4", start: 0)
        let one = ScopedRecording(file: file, cameraKey: .init(deviceID: UUID(), channel: 0, label: "A"))
        let two = ScopedRecording(file: file, cameraKey: .init(deviceID: UUID(), channel: 0, label: "A"))
        #expect(one.id != two.id)
    }
}
