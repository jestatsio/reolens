import Foundation
import ReolinkAPI
import ReolinkBaichuan
import Testing
@testable import AppShared

@MainActor
@Suite("What else is known about a clip", .timeLimit(.minutes(1)))
struct ClipDetailsTests {
    private typealias Camera = CameraChannelKey

    private let door = Camera(deviceID: UUID(), channel: 0, label: "Front Door")
    private let day = Calendar.gregorian.date(from: DateComponents(year: 2025, month: 11, day: 18))!

    private func time(_ hour: Int, _ minute: Int) -> ReolinkTime {
        ReolinkTime(year: 2025, mon: 11, day: 18, hour: hour, min: minute, sec: 0)
    }

    private func file(_ name: String, _ hour: Int, _ minutes: ClosedRange<Int> = 0...1, trigger: DetectionType? = nil) throws -> SearchFile {
        try .made(name, from: time(hour, minutes.lowerBound), to: time(hour, minutes.upperBound), trigger: trigger)
    }

    private func alarm(_ hour: Int, _ tags: String) -> BaichuanAlarmVideoFile {
        BaichuanAlarmVideoFile(fileName: "alarm", startTime: time(hour, 0), endTime: time(hour, 1), alarmType: tags)
    }

    private func found(_ files: SearchFile...) -> RecordingsSearchOutcome {
        .success(files, rawPretty: "", statuses: [])
    }

    private func load(
        _ files: [SearchFile], from hub: Hub, waitWhileBusy: @MainActor () async -> Void = { Issue.record("waited") }
    ) async -> [SearchFile.ID: ClipDetails] {
        await ClipDetails.load(for: files, from: hub, channel: 0, channelUID: "UID", day: day, waitWhileBusy: waitWhileBusy)
    }

    // MARK: - One camera

    @Test("kinds come from the alarm lookup when the file has none, and the file wins when it has some")
    func kinds() async throws {
        let hub = Hub()
        hub.alarmVideos = [alarm(8, "md, people"), alarm(9, "vehicle")]
        let details = await load([try file("a", 8), try file("b", 9, trigger: .pet), try file("c", 10)], from: hub)
        #expect(details.mapValues(\.detections) == ["a": [.motion, .person], "b": [.pet], "c": []])
        #expect(hub.asked == ["alarms 0 UID", "low 0"])
    }

    @Test("clips that all have kinds need no alarm lookup")
    func kindsAlreadyThere() async throws {
        let hub = Hub()
        let details = await load([try file("a", 8, trigger: .pet)], from: hub)
        #expect(details["a"]?.detections == [.pet])
        #expect(hub.asked == ["low 0"])
    }

    @Test("the Low clip is the one that overlaps the longest")
    func lowClip() async throws {
        let hub = Hub()
        let short = try file("short", 8, 0...4), long = try file("long", 8, 3...12)
        hub.lowAnswers = [found(short, long)]
        let details = await load([try file("a", 8, 1...10), try file("b", 9)], from: hub)
        #expect(details["a"]?.low == long)
        #expect(details["b"] == ClipDetails())
    }

    @Test("of two Low clips that overlap equally long the earlier one is taken, in any order")
    func lowClipTie() async throws {
        let clip = [try file("a", 8, 0...10)]
        let early = try file("z early", 8, 0...5), late = try file("b late", 8, 5...10)
        for answer in [found(early, late), found(late, early)] {
            let hub = Hub()
            hub.lowAnswers = [answer]
            let details = await load(clip, from: hub)
            #expect(details["a"]?.low == early)
        }
    }

    @Test("a busy hub is asked once more, after a wait")
    func busyOnce() async throws {
        let hub = Hub(), low = try file("low", 8)
        hub.lowAnswers = [.busy("busy"), found(low)]
        var waits = 0
        let details = await load([try file("a", 8)], from: hub) { waits += 1 }
        #expect(waits == 1)
        #expect(details["a"]?.low == low)
    }

    @Test("after a second refusal the clips stay, without details")
    func busyTwice() async throws {
        let hub = Hub()
        hub.lowAnswers = [.busy("busy"), .busy("busy"), found(try file("low", 8))]
        let details = await load([try file("a", 8)], from: hub, waitWhileBusy: {})
        #expect(details == ["a": ClipDetails()])
        #expect(hub.asked == ["alarms 0 UID", "low 0", "low 0"])
    }

    @Test("one lookup that fails doesn't cost the other, and only a busy hub is asked again")
    func failures() async throws {
        let hub = Hub(), files = [try file("a", 8)], low = try file("low", 8)
        hub.alarmError = URLError(.timedOut)
        hub.lowAnswers = [found(low), .failure("no answer")]
        #expect(await load(files, from: hub) == ["a": ClipDetails(low: low)])

        hub.alarmError = nil
        hub.alarmVideos = [alarm(8, "people")]
        #expect(await load(files, from: hub) == ["a": ClipDetails(detections: [.person])])
        #expect(hub.asked.count == 4)
    }

    @Test("a camera that isn't connected isn't asked, and its clips stay")
    func notConnected() async throws {
        let hub = Hub(), files = [try file("a", 8)]
        hub.isConnected = false
        #expect(await load(files, from: hub) == ["a": ClipDetails()])
        #expect(hub.asked.isEmpty)
    }

    @Test("canceling stops before the next request")
    func canceled() async throws {
        let hub = Hub(), gate = AsyncSignal(), files = [try file("a", 8)]
        hub.gate = gate
        let loading = Task { await load(files, from: hub) }
        await hub.reached.wait()
        loading.cancel()
        gate.release()
        _ = await loading.value
        #expect(hub.asked == ["alarms 0 UID"])

        let busy = Hub()
        busy.lowAnswers = [.busy("busy")]
        await Task { _ = await load(files, from: busy) { withUnsafeCurrentTask { $0?.cancel() } } }.value
        #expect(busy.asked == ["alarms 0 UID", "low 0"])
    }

    // MARK: - All cameras

    private func stream(
        _ recordings: [ScopedRecording], _ sources: [(Hub, Camera)], index: RecordingIndex? = nil
    ) -> AsyncStream<(camera: CameraChannelKey, details: [SearchFile.ID: ClipDetails])> {
        AllRecordingsLoader.detailsStream(
            for: recordings,
            from: sources.map { AllRecordingsLoader.ChannelSource(source: $0.0, camera: $0.1, channelUID: nil) },
            day: day, index: index, waitWhileBusy: {}
        )
    }

    @Test("two cameras of one hub are never asked at the same time, and one without clips not at all")
    func oneHub() async throws {
        let hub = Hub()
        let yard = Camera(deviceID: door.deviceID, channel: 1, label: "Backyard")
        let quiet = Camera(deviceID: door.deviceID, channel: 2, label: "Driveway")
        hub.alarmVideos = [alarm(9, "people")]
        let recordings = [
            ScopedRecording(file: try file("a", 9), cameraKey: yard), ScopedRecording(file: try file("a", 8), cameraKey: door),
        ]

        var answers: [Camera] = [], details: [Camera: [SearchFile.ID: ClipDetails]] = [:]
        for await answer in stream(recordings, [(hub, door), (hub, yard), (hub, quiet)]) {
            answers.append(answer.camera)
            details[answer.camera] = answer.details
        }
        // The clip at the top of the screen is the yard's.
        #expect(answers == [yard, door])
        // Nothing was found for the door, and it says so.
        #expect(details == [door: ["a": ClipDetails()], yard: ["a": ClipDetails(detections: [.person])]])
        #expect(hub.asked == ["alarms 1", "low 1", "alarms 0", "low 0"])
        #expect(hub.mostAtOnce == 1)
    }

    @Test("a slow hub doesn't hold up another device")
    func sideBySide() async throws {
        let slow = Hub(), fast = Hub(), gate = AsyncSignal()
        slow.gate = gate
        let driveway = Camera(deviceID: UUID(), channel: 0, label: "Driveway")
        let recordings = try [door, driveway].map { ScopedRecording(file: try file("a", 8), cameraKey: $0) }

        var answers: [Camera] = []
        for await answer in stream(recordings, [(slow, door), (fast, driveway)]) {
            answers.append(answer.camera)
            gate.release()
        }
        #expect(answers == [driveway, door])
    }

    @Test("a camera that was renamed since its clips were listed still gets its details")
    func renamed() async throws {
        let before = Camera(deviceID: door.deviceID, channel: door.channel, label: "Porch")
        var answers: [Camera] = []
        for await answer in stream([ScopedRecording(file: try file("a", 8), cameraKey: before)], [(Hub(), door)]) {
            answers.append(answer.camera)
        }
        #expect(answers == [before])
    }

    @Test("the work is canceled when nobody reads the stream anymore")
    func consumerGone() async throws {
        let hub = Hub(), gate = AsyncSignal()
        hub.gate = gate
        let details = stream([ScopedRecording(file: try file("a", 8), cameraKey: door)], [(hub, door)])
        let reader = Task { for await _ in details { Issue.record("answered") } }
        await hub.reached.wait()
        reader.cancel()
        await reader.value
        gate.release()
        await hub.answered.wait()
        #expect(hub.wasCanceled)
    }

    @Test("the kinds that were found can be searched for")
    func intoTheIndex() async throws {
        let hub = Hub(), files = [try file("a", 8)]
        hub.alarmVideos = [alarm(8, "people")]
        // Kept long enough for a fixed day.
        let index = RecordingIndex(storeURL: nil, retentionDays: 36_500)
        await index.ingest(files, cameraID: door.deviceID, cameraName: door.label, channel: door.channel, day: day)

        for await _ in stream(files.map { ScopedRecording(file: $0, cameraKey: door) }, [(hub, door)], index: index) {}
        #expect(await index.query(.init(tagFilter: [.person])).map(\.fileName) == ["a"])
    }

    // MARK: - The list of clips

    private func clips(
        _ sources: [(Hub, Camera)], waitWhileBusy: @escaping @MainActor () async -> Void = { Issue.record("waited") }
    ) async -> [Camera: [String]?] {
        var answers: [Camera: [String]?] = [:]
        let stream = AllRecordingsLoader.clipsStream(
            from: sources.map { AllRecordingsLoader.ChannelSource(source: $0.0, camera: $0.1, channelUID: nil) },
            day: day, waitWhileBusy: waitWhileBusy
        )
        for await answer in stream { answers.updateValue(answer.clips?.map(\.file.name), forKey: answer.camera) }
        return answers
    }

    @Test("a camera that didn't answer isn't one without clips, and a hub is asked for one camera at a time")
    func list() async throws {
        let hub = Hub(), yard = Camera(deviceID: door.deviceID, channel: 1, label: "Backyard")
        let garage = Camera(deviceID: door.deviceID, channel: 2, label: "Garage")
        hub.highAnswers = [found(try file("a", 8)), .failure("no answer"), found()]
        #expect(await clips([(hub, door), (hub, yard), (hub, garage)]) == [door: ["a"], yard: nil, garage: []])
        #expect(hub.asked == ["main 0", "main 1", "main 2"])
        #expect(hub.mostAtOnce == 1)
    }

    @Test("the list asks a busy hub once more, and then counts it as no answer")
    func listBusy() async throws {
        let hub = Hub()
        var waits = 0
        hub.highAnswers = [.busy("busy"), found(try file("a", 8))]
        let second = await clips([(hub, door)]) { waits += 1 }
        #expect(second == [door: ["a"]])
        hub.highAnswers = [.busy("busy"), .busy("busy"), found()]
        let none = await clips([(hub, door)]) { waits += 1 }
        #expect(none == [door: nil])
        #expect(waits == 2)
        #expect(hub.asked.count == 4)
    }

    @Test("a hub that can't be reached is given up on at its first camera, and another device isn't")
    func listUnreachable() async throws {
        let hub = Hub(), other = Hub()
        let yard = Camera(deviceID: door.deviceID, channel: 1, label: "Backyard")
        let garage = Camera(deviceID: UUID(), channel: 0, label: "Garage")
        hub.highAnswers = [.unreachable("no connection"), found(try file("a", 8))]
        other.highAnswers = [found(try file("b", 8))]
        #expect(await clips([(hub, door), (hub, yard), (other, garage)]) == [door: nil, yard: nil, garage: ["b"]])
        #expect(hub.asked == ["main 0"])
    }

    @Test("a device that isn't connected isn't searched, and none of its cameras has answered")
    func listNotConnected() async {
        let hub = Hub(), yard = Camera(deviceID: door.deviceID, channel: 1, label: "Backyard")
        hub.isConnected = false
        #expect(await clips([(hub, door), (hub, yard)]) == [door: nil, yard: nil])
        #expect(hub.asked.isEmpty)
    }

    // MARK: - Calendar

    @Test("the calendar marks the days of any camera, and asks a hub for one camera at a time")
    func daysWithClips() async {
        let hub = Hub(), other = Hub()
        hub.clipDays = [0: [1, 5], 1: [5, 9]]
        other.clipDays = [0: [20]]
        let sources = [(hub, 0), (hub, 1), (other, 0)].map { hub, channel in
            AllRecordingsLoader.ChannelSource(
                source: hub, camera: Camera(deviceID: door.deviceID, channel: channel, label: "Camera"), channelUID: nil
            )
        }
        #expect(await AllRecordingsLoader.daysWithClips(in: day, from: sources) == [1, 5, 9, 20])
        #expect(hub.asked == ["days 0", "days 1"])
        #expect(hub.mostAtOnce == 1)
    }
}

/// A hub that notes what it is asked, and how many questions it has at a time.
@MainActor
private final class Hub: RecordingsDataSource {
    var isConnected = true
    var alarmVideos: [BaichuanAlarmVideoFile] = []
    var alarmError: (any Error)?
    /// Days with clips, by channel.
    var clipDays: [Int: Set<Int>] = [:]
    /// In order. After the last one nothing is found.
    var lowAnswers: [RecordingsSearchOutcome] = []
    var highAnswers: [RecordingsSearchOutcome] = []
    /// Holds back every answer.
    var gate: AsyncSignal?
    var currentAIEventLog: [TimestampedAIEvent] = []

    /// The first question is here, and the first one is answered.
    let reached = AsyncSignal(), answered = AsyncSignal()
    private(set) var asked: [String] = []
    private(set) var mostAtOnce = 0
    private(set) var wasCanceled = false
    private var atOnce = 0

    private func answer(_ question: String) async {
        asked.append(question)
        atOnce += 1
        mostAtOnce = max(mostAtOnce, atOnce)
        reached.release()
        await gate?.wait()
        // Leaves time for a second question to come in.
        for _ in 0..<10 { await Task.yield() }
        atOnce -= 1
        wasCanceled = Task.isCancelled
        answered.release()
    }

    func ensureConnectedBeforeFetch() async -> Bool { isConnected }

    func search(channel: Int, streamType: String, start: Date, end: Date, captureRaw: Bool) async -> RecordingsSearchOutcome {
        await answer("\(streamType == "sub" ? "low" : streamType) \(channel)")
        if streamType == "main", !highAnswers.isEmpty { return highAnswers.removeFirst() }
        return lowAnswers.isEmpty ? .success([], rawPretty: "", statuses: []) : lowAnswers.removeFirst()
    }

    func findAlarmVideos(channel: Int, start: Date, end: Date, channelUID: String?) async throws -> [BaichuanAlarmVideoFile] {
        await answer(["alarms \(channel)", channelUID].compactMap(\.self).joined(separator: " "))
        if let alarmError { throw alarmError }
        return alarmVideos
    }

    func getEvents(channel: Int, start: Date, end: Date) async -> RecordingsEventsOutcome { .unsupported }

    func days(withClipsIn month: Date, channel: Int) async -> Set<Int> {
        await answer("days \(channel)")
        return clipDays[channel] ?? []
    }
}
