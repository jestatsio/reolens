import Foundation
import ReolinkAPI
import ReolinkBaichuan
import Testing
@testable import AppShared

@MainActor
@Suite("The clip behind an alert", .timeLimit(.minutes(1)))
struct AlertClipsTests {
    private let camera = UUID()
    private let index = RecordingIndex(storeURL: nil)
    private static let day = Calendar.gregorian.date(byAdding: .day, value: -2, to: Calendar.gregorian.startOfDay(for: Date()))!

    private func time(_ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        Self.day.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60 + second))
    }

    private func makeAlert(at time: Date) -> NotificationRecord {
        NotificationRecord(
            timestamp: time, source: .local, cameraID: camera, channel: 3, cameraName: "Porch",
            detectionTag: "people", title: "Person detected", body: "Porch", deliveryStatus: .posted
        )
    }

    private func file(_ name: String, _ from: Date, seconds: TimeInterval = 30) throws -> SearchFile {
        try .made(name, from: ReolinkTime(date: from), to: ReolinkTime(date: from.addingTimeInterval(seconds)))
    }

    private func makeClips(saved: Set<String> = [], now: @escaping @MainActor () -> Date = { Date() }) -> AlertClips {
        AlertClips(hasPicture: { saved.contains($0.clip) }, now: now, settle: .zero, waitWhileBusy: {})
    }

    @Test("the camera is asked for the clip that covers the alert, and for its Low clip")
    func asks() async throws {
        let hub = AlertHub(), clips = makeClips(), alert = makeAlert(at: time(8, 0, 10))
        hub.high = [try file("before", time(7)), try file("high", time(8))]
        hub.low = [try file("low", time(8, 0, 2))]
        await clips.find(alert, index: index, from: hub)
        let clip = try #require(clips.clips[alert.id])
        #expect(clip.name == "high")
        #expect(clip.low?.name == "low")
        #expect(clip.isSettled)
        #expect(hub.asked == ["main 3", "sub 3"])
        // For the next time.
        #expect(await index.query().map(\.fileName).sorted() == ["before", "high"])
    }

    @Test("alerts of the same camera and day share one search")
    func shares() async throws {
        let hub = AlertHub(), clips = makeClips()
        hub.high = [try file("a", time(8)), try file("b", time(9))]
        let first = makeAlert(at: time(8, 0, 5)), second = makeAlert(at: time(9, 0, 5)), third = makeAlert(at: time(9, 0, 6))
        let one = Task { await clips.find(first, index: index, from: hub) }
        let two = Task { await clips.find(second, index: index, from: hub) }
        _ = await (one.value, two.value)
        await clips.find(third, index: index, from: hub)
        #expect([first, second, third].map { clips.clips[$0.id]?.name } == ["a", "b", "b"])
        #expect(hub.asked == ["main 3", "sub 3"])
    }

    @Test("a saved picture needs no search")
    func saved() async throws {
        let hub = AlertHub(), clips = makeClips(saved: ["known"]), alert = makeAlert(at: time(8, 0, 10))
        await index.add([try file("known", time(8))], cameraID: camera, cameraName: "Porch", channel: 3, day: Self.day)
        await clips.find(alert, index: index, from: hub)
        #expect(clips.clips[alert.id]?.name == "known")
        #expect(clips.clips[alert.id]?.isSettled == true)
        #expect(hub.asked.isEmpty)
    }

    @Test("a camera that mustn't be asked still has the clips this device knows")
    func onlyHere() async throws {
        let clips = makeClips(), known = makeAlert(at: time(8, 0, 10)), unknown = makeAlert(at: time(12))
        await index.add([try file("known", time(8))], cameraID: camera, cameraName: "Porch", channel: 3, day: Self.day)
        await clips.find(known, index: index, from: nil)
        await clips.find(unknown, index: index, from: nil)
        #expect(clips.clips[known.id]?.name == "known")
        #expect(clips.clips[known.id]?.isSettled == true)
        #expect(clips.clips[unknown.id] == nil)
    }

    @Test("no picture of something else: not from a clip a minute away, nor from the start of a long one")
    func nothingElse() async throws {
        let hub = AlertHub(), clips = makeClips()
        hub.high = [try file("near", time(8)), try file("long", time(10), seconds: 3600)]
        let late = makeAlert(at: time(8, 1, 31)), inside = makeAlert(at: time(10, 30))
        await clips.find(late, index: index, from: hub)
        await clips.find(inside, index: index, from: hub)
        #expect(clips.clips.isEmpty)
        // The answer counts, so the camera isn't asked again.
        #expect(hub.asked == ["main 3", "sub 3"])
    }

    @Test("a new alert waits for its clip, and an older answer doesn't count for it")
    func newAlert() async throws {
        let clock = FakeClock(time(9)), hub = AlertHub(), clips = makeClips { clock.now }
        let old = makeAlert(at: time(8, 0, 5)), new = makeAlert(at: time(8, 59, 50))
        hub.high = [try file("old", time(8))]
        await clips.find(old, index: index, from: hub)
        await clips.find(new, index: index, from: hub)
        #expect(clips.clips[new.id] == nil)
        #expect(hub.asked == ["main 3", "sub 3"])

        clock.now = time(9, 2)
        hub.high.append(try file("new", time(8, 59, 45)))
        await clips.find(new, index: index, from: hub)
        #expect(clips.clips[new.id]?.name == "new")
        #expect(hub.asked.count == 4)
    }

    @Test("a camera that didn't answer is left alone for a minute, or until a refresh")
    func failure() async throws {
        let clock = FakeClock(Date()), hub = AlertHub(), clips = makeClips { clock.now }, alert = makeAlert(at: time(8, 0, 10))
        hub.high = [try file("high", time(8))]
        hub.fails = true
        await clips.find(alert, index: index, from: hub)
        await clips.find(alert, index: index, from: hub)
        #expect(hub.asked == ["main 3"])
        clock.now += 61
        await clips.find(alert, index: index, from: hub)
        #expect(hub.asked.count == 2)

        hub.fails = false
        clips.startOver()
        await clips.find(alert, index: index, from: hub)
        #expect(clips.clips[alert.id]?.name == "high")
    }

    @Test("a search ends when no alert waits for it anymore")
    func leaves() async throws {
        let hub = AlertHub(), clips = makeClips()
        hub.gate = AsyncSignal()
        hub.high = [try file("high", time(8))]
        let first = makeAlert(at: time(8, 0, 5)), second = makeAlert(at: time(8, 0, 6))
        let one = Task { await clips.find(first, index: index, from: hub) }
        let two = Task { await clips.find(second, index: index, from: hub) }
        await hub.reached.wait()
        while clips.waiting < 2 { await Task.yield() }
        one.cancel()
        while clips.waiting > 1 { await Task.yield() }
        #expect(!hub.wasCanceled())
        two.cancel()
        while !hub.wasCanceled() { await Task.yield() }
        hub.gate?.release()
        _ = await (one.value, two.value)
        #expect(clips.clips.isEmpty)
        #expect(hub.asked == ["main 3"])
    }
}

@MainActor
private final class FakeClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
private final class AlertHub: RecordingsDataSource {
    var high: [SearchFile] = [], low: [SearchFile] = []
    var fails = false
    /// Holds back every answer.
    var gate: AsyncSignal?
    let reached = AsyncSignal()
    private(set) var asked: [String] = []
    private var canceled = false
    let currentAIEventLog: [TimestampedAIEvent] = []

    func wasCanceled() -> Bool { canceled }

    func ensureConnectedBeforeFetch() async -> Bool { true }

    func search(channel: Int, streamType: String, start: Date, end: Date, captureRaw: Bool) async -> RecordingsSearchOutcome {
        asked.append("\(streamType) \(channel)")
        reached.release()
        if let gate {
            await withTaskCancellationHandler {
                await gate.wait()
            } onCancel: {
                Task { @MainActor in self.canceled = true }
            }
        }
        if fails { return .failure("no") }
        return .success(streamType == "main" ? high : low, rawPretty: "", statuses: [])
    }

    func findAlarmVideos(channel: Int, start: Date, end: Date, channelUID: String?) async throws -> [BaichuanAlarmVideoFile] { [] }
    func getEvents(channel: Int, start: Date, end: Date) async -> RecordingsEventsOutcome { .unsupported }
    func days(withClipsIn month: Date, channel: Int) async -> Set<Int> { [] }
}
