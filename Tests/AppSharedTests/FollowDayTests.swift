import Foundation
import ReolinkAPI
import ReolinkBaichuan
import Testing
@testable import AppShared

/// A hub that logs what it is asked.
@MainActor
private final class Hub: RecordingsDataSource {
    struct NoAnswer: Error {}

    /// As "sub 0", for a stream and a channel.
    var files: [String: [SearchFile]] = [:]
    var refuses: Set<String> = []
    /// By channel. Nil when it never answers.
    var alarms: [Int: [BaichuanAlarmVideoFile]]? = [:]
    var isConnected = true
    var currentAIEventLog: [TimestampedAIEvent] = []
    var asked: [String] = []

    func ensureConnectedBeforeFetch() async -> Bool { isConnected }

    func search(channel: Int, streamType: String, start: Date, end: Date, captureRaw: Bool) async -> RecordingsSearchOutcome {
        let name = "\(streamType) \(channel)"
        asked.append(name)
        return refuses.contains(name) ? .failure("No") : .success(files[name] ?? [], rawPretty: "", statuses: [])
    }

    func findAlarmVideos(channel: Int, start: Date, end: Date, channelUID: String?) async throws -> [BaichuanAlarmVideoFile] {
        asked.append("times \(channel)")
        guard let alarms else { throw NoAnswer() }
        return alarms[channel] ?? []
    }

    func days(withClipsIn month: Date, channel: Int) async -> Set<Int> { [] }
    func getEvents(channel: Int, start: Date, end: Date) async -> RecordingsEventsOutcome { .unsupported }
}

@MainActor
private final class Shown {
    var rows: [FollowRow] = []
}

extension FollowSample {
    @MainActor
    @Suite("A day for Follow the Action") struct FollowDayTests {
        private let hub = Hub()

        private func load(
            cameras count: Int, quality: RecordingQuality = .low, alerts: [MotionTimes.Alert] = []
        ) async -> [FollowRow] {
            let cameras = [door, drive, yard, camera(3, "Garage")].prefix(count)
            let shown = Shown()
            await FollowDay.load(
                cameras.map { .init(camera: $0, uid: nil, session: hub) }, day: day, until: day.end,
                quality: quality, alerts: [door: alerts]) { shown.rows.append($0) }
            return shown.rows
        }

        @Test("a hub is asked about one camera after another, small files first")
        func order() async {
            hub.files = ["sub 0": [file("a", 0, 20)], "main 1": [file("b", 30, 50)]]
            let rows = await load(cameras: 2)
            #expect(hub.asked == ["sub 0", "times 0", "sub 1", "main 1", "times 1"])
            #expect(rows.map(\.spans.count) == [1, 1])
            hub.asked = []
            _ = await load(cameras: 1, quality: .high)
            #expect(hub.asked == ["main 0", "sub 0", "times 0"])
        }

        @Test("a camera that can't be asked is not a camera that saw nothing")
        func failures() async {
            hub.refuses = ["sub 0", "main 0"]
            #expect(await load(cameras: 2).map(\.state) == [.failed, .ready])
            hub.isConnected = false
            #expect(await load(cameras: 1).map(\.state) == [.failed])
        }

        @Test("after two lookups without an answer the hub isn't asked for times again")
        func noTimes() async {
            hub.alarms = nil
            for channel in 0..<4 { hub.files["sub \(channel)"] = [file("c\(channel)", 0, 20)] }
            let rows = await load(cameras: 4)
            #expect(hub.asked.filter { $0.hasPrefix("times") } == ["times 0", "times 1"])
            #expect(rows.map(\.spans.count) == [1, 1, 1, 1])
        }

        @Test("round-the-clock recording gets its times from the hub, or else from alerts")
        func times() async {
            hub.files = ["sub 0": [file("hour", 0, 3600)]]
            hub.alarms = [0: [alarm("other", 100, 130)]]
            #expect(await load(cameras: 1)[0].spans.map(\.start) == [ten + 100])
            hub.alarms = nil
            hub.currentAIEventLog = [(500, 0), (900, 3)].map {
                .init(timestamp: ten + $0.0, channelID: $0.1, kind: .ai("people"), aiTag: "people")
            }
            let rows = await load(cameras: 1, alerts: [.init(time: ten + 200, detection: .vehicle)])
            #expect(rows[0].spans.map(\.start) == [ten + 195, ten + 495])
            #expect(rows[0].spans.map(\.detections) == [[.vehicle], [.person]])
        }
    }
}
