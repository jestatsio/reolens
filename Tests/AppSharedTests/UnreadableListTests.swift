import Foundation
import Testing
import ReolinkAPI
@testable import AppShared

/// Keeps a test's bookmarks and clips out of the real folders.
struct RecordingFolderTrait: SuiteTrait, TestTrait, TestScoping {
    let isRecursive = true

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "recordings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await RecordingFiles.$testFolder.withValue(folder) { try await function() }
    }
}

extension Trait where Self == RecordingFolderTrait {
    static var ownRecordingFolder: Self { Self() }
}

/// A saved list that is there but can't be read is never saved over.
@Suite("Saved lists that can't be read")
final class UnreadableListTests {

    enum Damage: CaseIterable { case broken, newerVersion, noPermission }

    private let camera = UUID()
    private let errors = AppErrorRecorder(storeURL: nil)
    private let file = FileManager.default.temporaryDirectory.appending(path: "unreadable-\(UUID().uuidString).json")

    deinit { try? FileManager.default.removeItem(at: file) }

    /// Damages the file, makes the changes, checks that the file is as it was, and repairs it.
    private func damaging(_ file: URL, _ damage: Damage, while change: () async throws -> Void) async throws {
        let good = try Data(contentsOf: file)
        let damaged = switch damage {
        case .broken: Data("{".utf8)
        case .newerVersion: Data(#"{"version":999,"records":[],"rows":[]}"#.utf8)
        case .noPermission: good
        }
        try damaged.write(to: file)
        try setMode(damage == .noPermission ? 0o000 : 0o600)
        try await change()
        try setMode(0o600)
        #expect(try Data(contentsOf: file) == damaged)
        try good.write(to: file)

        func setMode(_ mode: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        }
    }

    @Test("Bookmarks: adding and removing fail, and nothing is lost", .ownRecordingFolder, arguments: Damage.allCases)
    func bookmarks(damage: Damage) async throws {
        let first = RecordingBookmark(cameraID: camera, channel: 0, startEpoch: 0, endEpoch: 60)
        let second = RecordingBookmark(cameraID: camera, channel: 0, startEpoch: 100, endEpoch: 160)
        let clip = BookmarkAutoDownloader.localFileURL(for: first)
        try RecordingBookmarkStore.add(first)
        try Data("clip".utf8).write(to: clip)

        try await damaging(RecordingBookmarkStore.bookmarksURL(for: camera), damage) {
            #expect(throws: (any Error).self) { try RecordingBookmarkStore.add(second) }
            #expect(await BookmarkAutoDownloader.shared.removeBookmark(first) == false)
        }

        #expect(FileManager.default.fileExists(atPath: clip.path))
        #expect(RecordingBookmarkStore.read(cameraID: camera) == [first])
        try RecordingBookmarkStore.add(second)
        #expect(RecordingBookmarkStore.read(cameraID: camera) == [first, second])
    }

    private func alert() -> NotificationRecord {
        NotificationRecord(
            timestamp: Date(timeIntervalSince1970: 1_800_000_000), source: .local, cameraID: camera, channel: 0,
            cameraName: "Porch", detectionTag: "people", title: "Person detected", body: "Porch"
        )
    }

    @Test("Notification log: a failed read loses nothing, and the next one tries again", arguments: Damage.allCases)
    func notifications(damage: Damage) async throws {
        let earlier = alert(), later = alert()
        await NotificationHistory(storeURL: file, errors: errors).record(earlier)
        let history = NotificationHistory(storeURL: file, errors: errors)

        try await damaging(file, damage) {
            await history.record(alert())
            await history.markTapped(id: earlier.id)
            #expect(await history.snapshot().isEmpty)
            #expect(await history.load() == nil)
        }

        #expect(await history.load() == [earlier])
        await history.record(later)
        #expect(await NotificationHistory(storeURL: file, errors: errors).snapshot() == [later, earlier])
    }

    @Test("Notification log: Clear all replaces a file that can't be read", arguments: ["{", #"{"version":999,"records":[]}"#])
    func clearNotifications(content: String) async throws {
        try Data(content.utf8).write(to: file)
        let new = alert()

        let history = NotificationHistory(storeURL: file, errors: errors)
        #expect(await history.load() == nil)
        await history.clear()
        #expect(await history.load() == [])
        await history.record(new)

        #expect(await NotificationHistory(storeURL: file, errors: errors).snapshot() == [new])
    }

    @Test("Recording index: a failed read loses nothing, and the next one tries again", arguments: Damage.allCases)
    func recordingIndex(damage: Damage) async throws {
        let now = Date()
        let search = try JSONDecoder().decode(SearchFile.self, from: JSONSerialization.data(withJSONObject: [
            "name": "clip.mp4", "size": 1, "type": "main", "frameRate": 30, "width": 1, "height": 1,
            "StartTime": Self.reolinkTime(now), "EndTime": Self.reolinkTime(now), "PlaybackTime": Self.reolinkTime(now),
        ] as [String: Any]))
        func ingest(into index: RecordingIndex, _ camera: UUID) async {
            await index.ingest([search], cameraID: camera, cameraName: "Porch", channel: 0, day: now)
        }
        await ingest(into: RecordingIndex(storeURL: file, errors: errors), camera)
        let index = RecordingIndex(storeURL: file, errors: errors)

        try await damaging(file, damage) {
            await ingest(into: index, UUID())
            #expect(await index.count() == 0)
        }

        #expect(await index.query().map(\.cameraID) == [camera])
        await ingest(into: index, UUID())
        #expect(await RecordingIndex(storeURL: file, errors: errors).count() == 2)
    }

    private static func reolinkTime(_ date: Date) -> [String: Int] {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return ["year": parts.year!, "mon": parts.month!, "day": parts.day!, "hour": parts.hour!, "min": parts.minute!, "sec": parts.second!]
    }

    @Test("Descriptions: a failed read loses nothing, and the next one tries again", arguments: Damage.allCases)
    func descriptions(damage: Damage) async throws {
        func description(_ text: String) -> EventDescription {
            EventDescription(cameraID: camera, channel: 0, cameraName: "Porch", detection: .person, time: Date(), text: text)
        }
        await EventDescriptions(file: file, isOn: { true }).add([description("Earlier")])
        let store = EventDescriptions(file: file, isOn: { true })

        try await damaging(file, damage) {
            await store.add([description("Lost")])
            #expect(await store.all().isEmpty)
        }

        #expect(await store.all().map(\.text) == ["Earlier"])
    }
}
