import Foundation
import Testing
import Synchronization
import ReolinkAPI
@testable import AppShared

@Suite("Saved descriptions") final class EventDescriptionsTests {
    let porch = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
    let file = FileManager.default.temporaryDirectory.appending(path: "descriptions-\(UUID().uuidString).json")
    deinit { try? FileManager.default.removeItem(at: file) }
    func description(_ text: String, ago: TimeInterval, detection: DetectionType = .person, channel: Int = 0) -> EventDescription {
        EventDescription(cameraID: porch, channel: channel, cameraName: "Porch", detection: detection, time: now.addingTimeInterval(-ago), text: text)
    }
    @Test("they survive a restart, newest first, and the same alert arriving again replaces its text") func survives() async {
        let store = EventDescriptions(file: file, isOn: { true })
        await store.add([description("Person walking on path", ago: 60)], now: now)
        await store.add([description("Dog lying on a couch", ago: 5, detection: .pet), description("Person standing by a door", ago: 60)], now: now)
        let texts = await EventDescriptions(file: file, isOn: { true }).all(now: now).map(\.text)
        #expect(texts == ["Dog lying on a couch", "Person standing by a door"])
    }
    @Test("they are dropped after 30 days") func thirtyDays() async {
        let store = EventDescriptions(file: nil, isOn: { true })
        await store.add([description("Old", ago: 30 * 86_400 + 1), description("Kept", ago: 30 * 86_400 - 1)], now: now)
        #expect(await store.all(now: now).map(\.text) == ["Kept"])
        #expect(await store.all(now: now.addingTimeInterval(2)).isEmpty)
    }
    @Test("while off nothing is saved or returned, and deleting removes the file") func off() async {
        let isOn = Mutex(true)
        let store = EventDescriptions(file: file, isOn: { isOn.withLock { $0 } })
        await store.add([description("Person walking on path", ago: 60)], now: now)
        isOn.withLock { $0 = false }
        #expect(await store.all(now: now).isEmpty)
        await store.add([description("Late", ago: 1)], now: now)
        await store.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        isOn.withLock { $0 = true }
        #expect(await store.all(now: now).isEmpty)
    }
    @Test("an alert finds its own text, not a neighbor's") func alertText() {
        let saved = [description("Mine", ago: 100), description("Car", ago: 100, detection: .vehicle), description("Channel 2", ago: 100, channel: 2)]
        func text(_ camera: UUID, _ detection: DetectionType, ago: TimeInterval) -> String? {
            saved.text(cameraID: camera, channel: 0, detection: detection, near: now.addingTimeInterval(-ago))
        }
        #expect(text(porch, .person, ago: 98) == "Mine")
        #expect(text(porch, .pet, ago: 98) == nil)
        #expect(text(UUID(), .person, ago: 98) == nil)
        #expect(text(porch, .person, ago: 89) == nil)
        // "people" is how the Mac records the alert, "person" how the iPhone does.
        for (tag, expected) in [("people", "Mine"), ("person", "Mine"), ("dog_cat", nil), ("motion", nil)] as [(String, String?)] {
            let alert = NotificationRecord(
                timestamp: now.addingTimeInterval(-98), source: .local, cameraID: porch, channel: 0, cameraName: "Porch",
                detectionTag: tag, title: "Person detected", body: "Porch", deliveryStatus: .posted
            )
            #expect(saved.text(for: alert) == expected)
        }
    }
    @Test("a clip shows the first alert inside its time range") func clipText() {
        let saved = [description("Second", ago: 90), description("First", ago: 100), description("Next clip", ago: 60)]
        func text(channel: Int = 0, ago start: TimeInterval) -> String? {
            saved.text(cameraID: porch, channel: channel, from: now.addingTimeInterval(-start), to: now.addingTimeInterval(-60))
        }
        #expect(text(ago: 110) == "First")
        #expect(text(channel: 1, ago: 110) == nil)
        #expect(text(ago: 80) == nil)
    }
    private func setMode(_ mode: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }
    private func saved(in file: URL) throws -> [String] {
        try JSONDecoder().decode([EventDescription].self, from: Data(contentsOf: file)).map(\.text)
    }
    @Test("a read that fails once loses nothing") func unreadable() async throws {
        await EventDescriptions(file: file, isOn: { true }).add([description("Earlier", ago: 60)], now: now)
        let store = EventDescriptions(file: file, isOn: { true })
        try setMode(0o000, of: file)
        await store.add([description("While unreadable", ago: 30)], now: now)
        #expect(await store.all(now: now).isEmpty)
        try setMode(0o600, of: file)
        #expect(await store.all(now: now).map(\.text) == ["Earlier"])
        await store.add([description("Later", ago: 1)], now: now)
        #expect(try saved(in: file) == ["Later", "Earlier"])
    }
    @Test("text older than 30 days leaves the file when it is first loaded") func prunedOnLoad() async throws {
        let written = now.addingTimeInterval(-86_400)
        await EventDescriptions(file: file, isOn: { true })
            .add([description("Old", ago: 30 * 86_400 + 1), description("New", ago: 90_000)], now: written)
        #expect(try saved(in: file) == ["New", "Old"])
        _ = await EventDescriptions(file: file, isOn: { true }).all(now: now)
        #expect(try saved(in: file) == ["New"])
    }
    @Test("a file that can't be deleted is emptied instead") func failedDelete() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "descriptions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? setMode(0o700, of: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = folder.appending(path: "descriptions.json")
        let store = EventDescriptions(file: file, isOn: { true })
        await store.add([description("Person walking on path", ago: 60)], now: now)
        try setMode(0o500, of: folder)
        await store.deleteAll()
        #expect(try saved(in: file).isEmpty)
    }
    @Test("saving says whether the text was kept") func kept() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "descriptions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? setMode(0o700, of: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = EventDescriptions(file: folder.appending(path: "descriptions.json"), isOn: { true })
        #expect(await store.add([description("New", ago: 1)], now: now))
        #expect(await !store.add([description("Too old", ago: 30 * 86_400 + 1)], now: now))
        try setMode(0o500, of: folder)
        #expect(await !store.add([description("Not written", ago: 2)], now: now))
    }
    @Test("a day runs from midnight to midnight in the calendar's time zone") func onDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: -8 * 3600))
        // `now` is exactly midnight there.
        let saved = [description("After", ago: -1), description("Before", ago: 1)]
        #expect(saved.onDay(now, calendar: calendar).map(\.text) == ["After"])
        #expect(saved.onDay(now.addingTimeInterval(-1), calendar: calendar).map(\.text) == ["Before"])
    }
}
