import Foundation
import Testing
import ReolinkAPI
import ReolinkBaichuan
import ReolensCore
@testable import AppShared

/// Phase 2 — pure mapping + event-bus tests for the in-process `CameraAPI`
/// adapter. No network, no real cameras (AGENTS.md §12). The HTTP-facade
/// integration is covered separately against a fake `CameraAPI` (Phase 3).
@Suite("LiveCameraAPI mapping")
struct ResourceMappingTests {

    @Test("Reolink AI tags map to the normalized vocabulary")
    func detectionFromTag() {
        #expect(ResourceMapping.detection(fromReolinkTag: "people") == .person)
        #expect(ResourceMapping.detection(fromReolinkTag: "dog_cat") == .pet)
        #expect(ResourceMapping.detection(fromReolinkTag: "vehicle") == .vehicle)
        #expect(ResourceMapping.detection(fromReolinkTag: "face") == .face)
        #expect(ResourceMapping.detection(fromReolinkTag: "something_new") == .other)
    }

    @Test("Trigger categories map, including packageDelivery → package")
    func detectionFromType() {
        #expect(ResourceMapping.detection(.packageDelivery) == .package)
        #expect(ResourceMapping.detection(.pet) == .pet)
        #expect(ResourceMapping.detection(.motion) == .motion)
        // Every Reolink trigger type has a contract mapping.
        for type in DetectionType.allCases {
            _ = ResourceMapping.detection(type)
        }
    }

    @Test("Every contract PTZ op maps to a Reolink PtzOp")
    func ptzMapping() {
        #expect(ResourceMapping.ptzOp(.focusNear) == .focusIn)
        #expect(ResourceMapping.ptzOp(.focusFar) == .focusOut)
        #expect(ResourceMapping.ptzOp(.autoScan) == .auto)
        #expect(ResourceMapping.ptzOp(.toPreset) == .toPos)
        #expect(ResourceMapping.ptzOp(.left) == .left)
        for op in PTZOp.allCases {
            _ = ResourceMapping.ptzOp(op)   // total — no crash
        }
    }

    @Test("AI support flags decode to the supported categories")
    func aiSupportMapping() throws {
        let json = Data(#"""
        {"channel":0,"people":{"support":1,"alarm_state":0},
         "vehicle":{"support":0},"dog_cat":{"support":1},"face":{"support":1}}
        """#.utf8)
        let state = try JSONDecoder().decode(AIStateValue.self, from: json)
        let supported = ResourceMapping.aiSupport(state)
        #expect(supported.contains(.person))
        #expect(supported.contains(.pet))
        #expect(supported.contains(.face))
        #expect(!supported.contains(.vehicle))
    }

    @Test("Device kind resolves from GetDevInfo shape")
    func deviceKind() throws {
        func info(_ json: String) throws -> DeviceInfo {
            try JSONDecoder().decode(DeviceInfo.self, from: Data(json.utf8))
        }
        #expect(ResourceMapping.deviceKind(nil) == .camera)
        #expect(try ResourceMapping.deviceKind(info(#"{"type":"Hub"}"#)) == .hub)
        #expect(try ResourceMapping.deviceKind(info(#"{"type":"nvr","channelNum":8}"#)) == .nvr)
        #expect(try ResourceMapping.deviceKind(info(#"{"channelNum":8}"#)) == .nvr)
        #expect(try ResourceMapping.deviceKind(info(#"{"type":"camera","channelNum":1}"#)) == .camera)
    }
}

@Suite("LiveCameraAPI helpers")
struct LiveCameraAPIHelperTests {

    @Test("Recording cursor round-trips and tolerates junk")
    func cursorRoundTrip() {
        for offset in [0, 1, 42, 1000] {
            let cursor = LiveCameraAPI.encodeCursor(offset)
            #expect(LiveCameraAPI.decodeCursor(cursor) == offset)
        }
        #expect(LiveCameraAPI.decodeCursor(nil) == 0)
        #expect(LiveCameraAPI.decodeCursor("not-base64!!") == 0)
    }

    @Test("A search window splits at local midnight, clock changes included")
    func searchDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        func date(_ iso: String) throws -> Date { try #require(APITime.parseISO8601(iso)) }
        let night = try LiveCameraAPI.days(from: date("2026-12-22T20:00:00-08:00"), to: date("2026-12-23T07:00:00-08:00"), calendar: calendar)
        #expect(night == [
            DateInterval(start: try date("2026-12-22T20:00:00-08:00"), end: try date("2026-12-22T23:59:59-08:00")),
            DateInterval(start: try date("2026-12-23T00:00:00-08:00"), end: try date("2026-12-23T07:00:00-08:00")),
        ])
        // November 1, 2026 has 25 hours there.
        let long = try LiveCameraAPI.days(from: date("2026-11-01T00:00:00-07:00"), to: date("2026-11-01T23:30:00-08:00"), calendar: calendar)
        #expect(long.count == 1)
        // The last fraction of a second of a day is still a valid window.
        let edge = try date("2026-12-22T23:59:59-08:00").addingTimeInterval(0.5)
        #expect(try LiveCameraAPI.days(from: edge, to: edge, calendar: calendar).count == 1)
        #expect(throws: APIError.self) { try LiveCameraAPI.days(from: edge, to: edge.addingTimeInterval(-1), calendar: calendar) }
        #expect(throws: APIError.self) { try LiveCameraAPI.days(from: edge, to: edge.addingTimeInterval(32 * 86_400), calendar: calendar) }
    }

    // MARK: What triggered a clip

    private static let noon = Calendar(identifier: .gregorian).startOfDay(for: Date()).addingTimeInterval(-43_200)
    private static let day = DateInterval(start: noon.addingTimeInterval(-3600), duration: 7200)

    /// A one-minute clip starting `offset` seconds after noon, as `Search` returns it.
    private func clip(_ name: String, at offset: TimeInterval, trigger: Int? = nil) throws -> SearchFile {
        func time(_ date: Date) -> String {
            let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            return #"{"year":\#(c.year!),"mon":\#(c.month!),"day":\#(c.day!),"hour":\#(c.hour!),"min":\#(c.minute!),"sec":\#(c.second!)}"#
        }
        let start = Self.noon.addingTimeInterval(offset)
        let label = trigger.map { #","trigger":\#($0)"# } ?? ""
        return try JSONDecoder().decode(SearchFile.self, from: Data(
            #"{"name":"\#(name)","StartTime":\#(time(start)),"EndTime":\#(time(start.addingTimeInterval(60)))\#(label)}"#.utf8
        ))
    }

    private func alarm(at offset: TimeInterval, _ tags: String) -> BaichuanAlarmVideoFile {
        let start = Self.noon.addingTimeInterval(offset)
        return BaichuanAlarmVideoFile(
            fileName: "alarm", startTime: ReolinkTime(date: start),
            endTime: ReolinkTime(date: start.addingTimeInterval(20)), alarmType: tags
        )
    }

    @Test("A hub that leaves labels out of Search is asked for its alarm clips")
    @MainActor
    func labelsFromAlarmClips() async throws {
        let hub = FakeRecordingsDataSource()
        hub.alarmVideosForFindCall = [alarm(at: 10, "md, people"), alarm(at: 310, "vehicle")]
        var ask = true
        let clips = try await LiveCameraAPI.labeled(
            [clip("a", at: 0), clip("b", at: 300), clip("c", at: 600)],
            day: Self.day, channel: 2, uid: "CAM-UID", source: hub, needed: true, askDevice: &ask
        )
        #expect(clips.map(\.triggers) == [[.motion, .person], [.vehicle], []])
        #expect(hub.findCalls == [.init(channel: 2, start: Self.day.start, end: Self.day.end, uid: "CAM-UID")])
    }

    @Test("Alerts the app saw live label a clip the hub says nothing about")
    @MainActor
    func labelsFromLiveAlerts() async throws {
        let hub = FakeRecordingsDataSource()
        hub.currentAIEventLog = [0, 1].map {
            TimestampedAIEvent(timestamp: Self.noon.addingTimeInterval(30), channelID: $0, kind: .ai($0 == 0 ? "people" : "dog_cat"), aiTag: $0 == 0 ? "people" : "dog_cat")
        }
        var ask = true
        let clips = try await LiveCameraAPI.labeled([clip("a", at: 0)], day: Self.day, channel: 1, uid: nil, source: hub, needed: false, askDevice: &ask)
        #expect(clips.map(\.triggers) == [[.pet]])   // channel 1's alert, not channel 0's
    }

    @Test("A hub that labels its clips isn't asked twice")
    @MainActor
    func labelsAlreadyThere() async throws {
        let hub = FakeRecordingsDataSource()
        var ask = true
        let clips = try await LiveCameraAPI.labeled([clip("a", at: 0, trigger: 2)], day: Self.day, channel: 0, uid: nil, source: hub, needed: true, askDevice: &ask)
        #expect(clips.map(\.triggers) == [[.person]])
        #expect(hub.findCalls.isEmpty)
    }

    @Test("When the lookup fails, clips still list, but a search by label says so")
    @MainActor
    func labelLookupFails() async throws {
        let hub = FakeRecordingsDataSource()
        hub.findAlarmVideosError = URLError(.timedOut)
        var ask = true
        for _ in 0..<2 {
            let clips = try await LiveCameraAPI.labeled([clip("a", at: 0)], day: Self.day, channel: 0, uid: nil, source: hub, needed: false, askDevice: &ask)
            #expect(clips.map(\.id) == ["a"])
        }
        #expect(hub.findCalls.count == 1)   // no timeout for every further day

        ask = true
        await #expect(throws: APIError.self) {
            _ = try await LiveCameraAPI.labeled([clip("a", at: 0)], day: Self.day, channel: 0, uid: nil, source: hub, needed: true, askDevice: &ask)
        }
    }

    @Test("A clip opens only for the camera whose search listed it")
    func listedRecordings() async {
        let listed = ListedRecordings()
        await listed.add(["clip"], camera: "HUB", channel: 1)
        await listed.add(["other"], camera: "HUB", channel: 1)
        #expect(await listed.contains("clip", camera: "HUB", channel: 1))
        #expect(await !listed.contains("clip", camera: "HUB", channel: 2))
        #expect(await !listed.contains("clip", camera: "HUB-2", channel: 1))
        #expect(await !listed.contains("../clip", camera: "HUB", channel: 1))
    }

    @Test("A clip no search has listed is refused before the camera is contacted")
    @MainActor
    func unlistedClip() async {
        let throwaway = ThrowawayDefaults("api")
        defer { withExtendedLifetime(throwaway) {} }
        let store = CameraStore(
            listPersistence: CameraListPersistence(backend: CameraListPersistenceTests.InMemoryBackend()),
            preferences: AppPreferences(defaults: throwaway.defaults))
        let entry = CameraEntry(displayName: "Hub", host: "192.0.2.50", port: 80, username: "u", useHTTPS: false)
        store.cameras = [entry]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: APIError.notFound("That clip isn't in this camera's search results. Search its recordings first.")) {
            try await LiveCameraAPI(store: store).recordingDownload(entry.id.uuidString, channel: 0, "clip.mp4", to: file)
        }
    }

    @Test("While the camera list can't be read, no answer says that there are no cameras")
    @MainActor
    func unreadableList() async {
        final class Unreadable: CameraListPersistence.Backend {
            func read() throws -> Data? { throw CocoaError(.fileReadNoPermission) }
            func write(_ data: Data) {}
            func conflict() -> CameraListPersistence.Conflict? { nil }
            func inOneStep(_ body: () throws -> Void) throws { try body() }
        }
        let throwaway = ThrowawayDefaults("api")
        defer { withExtendedLifetime(throwaway) {} }
        let api = LiveCameraAPI(store: CameraStore(
            listPersistence: CameraListPersistence(backend: Unreadable(), errors: AppErrorRecorder(storeURL: nil)),
            preferences: AppPreferences(defaults: throwaway.defaults)))
        let expected = APIError.server(UnreadableCameraListView.message)
        let id = UUID().uuidString
        await #expect(throws: expected) { try await api.cameras() }
        await #expect(throws: expected) { try await api.camera(id) }
        await #expect(throws: expected) { try await api.diagnostics(id) }
        await #expect(throws: expected) { try await api.health() }
    }

    @Test("An error page is not mistaken for a video")
    func mp4Check() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(!RecordingDownloader.isMP4(file))
        let starts = ["ftyp", "styp", "free", "skip", "wide", "moov", "mdat"].map { (Data([0, 0, 0, 32]) + Data($0.utf8), true) }
        for (bytes, expected) in starts + [(Data(#"[{"cmd":"Download","code":1}]"#.utf8), false), (Data(), false)] {
            try bytes.write(to: file)
            #expect(RecordingDownloader.isMP4(file) == expected)
        }
        // What a failed download throws, and what the API's caller reads.
        let error = URLError(.unknown, userInfo: [NSLocalizedDescriptionKey: RecordingDownloader.notAVideo])
        #expect(LiveCameraAPI.mapUpstream(error) == .upstreamUnreachable("The camera didn't return a video for that clip"))
    }

    @Test("Bus event maps to an EventResource with the right kind + detection")
    func eventMapping() {
        let cam = UUID()
        let t = Date(timeIntervalSince1970: 1_700_000_000)

        let ai = LiveCameraAPI.eventResource(
            .init(cameraID: cam, channel: 2, kind: .ai("people"), timestamp: t)
        )
        #expect(ai.cameraID == cam.uuidString)
        #expect(ai.channel == 2)
        #expect(ai.kind == .ai)
        #expect(ai.detection == .person)
        #expect(ai.timestamp == t)

        let motion = LiveCameraAPI.eventResource(
            .init(cameraID: cam, channel: 0, kind: .motionStart, timestamp: t)
        )
        #expect(motion.kind == .motionStart)
        #expect(motion.detection == nil)
    }
}

@Suite("Descriptions in the API")
struct DescribedRecordingsTests {
    let camera = UUID()
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func found(_ text: String?) -> [String] {
        let clips = [
            RecordingResource(id: "door", start: start, end: start.addingTimeInterval(30), triggers: [.person]),
            RecordingResource(id: "street", start: start.addingTimeInterval(60), end: start.addingTimeInterval(90), triggers: [.vehicle]),
        ]
        let saved = [EventDescription(cameraID: camera, channel: 0, cameraName: "Porch", detection: .person, time: start.addingTimeInterval(5), text: "Person standing by a door")]
        return LiveCameraAPI.described(
            clips, from: saved, cameraID: camera, channel: 0, query: RecordingQuery(from: start, to: start.addingTimeInterval(90), text: text)
        ).map { "\($0.id): \($0.description ?? "-")" }
    }

    @Test("a clip carries the description of the alert inside it, and text finds it or its trigger")
    func text() {
        #expect(found(nil) == ["door: Person standing by a door", "street: -"])
        #expect(found("standing door") == ["door: Person standing by a door"])
        #expect(found("Vehicle") == ["street: -"])
        #expect(found("standing vehicle") == [])
    }

    @Test("a clip has the first alert that matches, or the first of all, and none from another channel or from outside the clip")
    func severalAlerts() {
        let clip = RecordingResource(id: "clip", start: start, end: start.addingTimeInterval(30), triggers: [.person, .vehicle])
        func saved(_ text: String, at seconds: TimeInterval, channel: Int = 1) -> EventDescription {
            EventDescription(cameraID: camera, channel: channel, cameraName: "Porch", detection: .person, time: start.addingTimeInterval(seconds), text: text)
        }
        let alerts = [
            saved("Truck parked by a tree", at: 12), saved("Person standing by a door", at: 5), saved("Truck leaving", at: 29),
            saved("Dog before the clip", at: -1), saved("Dog after the clip", at: 30), saved("Dog on another channel", at: 5, channel: 0),
        ]
        func description(_ text: String?) -> String? {
            LiveCameraAPI.page(
                of: [clip], from: alerts, cameraID: camera, channel: 1, query: RecordingQuery(from: start, to: start.addingTimeInterval(30), text: text)
            ).items.first?.description
        }
        #expect(description(nil) == "Person standing by a door")
        #expect(description("person") == "Person standing by a door")
        #expect(description("vehicle") == "Person standing by a door")
        #expect(description("truck") == "Truck parked by a tree")
        #expect(description("leaving truck") == "Truck leaving")
        #expect(description("dog") == nil)
    }

    /// Clip 0 is the oldest. Even ones have a description, every third one shows a vehicle too.
    func pages(limit: Int, types: [DetectionKind]? = nil, text: String? = nil, from saved: [EventDescription]? = nil) -> [[String]] {
        let clips = (0..<9).map { index in
            RecordingResource(
                id: "\(index)", start: start.addingTimeInterval(Double(index) * 60), end: start.addingTimeInterval(Double(index) * 60 + 30),
                triggers: index % 3 == 0 ? [.person, .vehicle] : [.person]
            )
        }
        let described = clips.enumerated().filter { $0.offset % 2 == 0 }.map {
            EventDescription(cameraID: camera, channel: 0, cameraName: "Porch", detection: .person, time: $0.element.start, text: "Person standing by a door")
        }
        var query = RecordingQuery(from: start, to: start.addingTimeInterval(600), types: types, limit: limit, text: text)
        var pages: [[String]] = []
        repeat {
            let page = LiveCameraAPI.page(of: clips, from: saved ?? described, cameraID: camera, channel: 0, query: query)
            pages.append(page.items.map(\.id))
            query.cursor = page.nextCursor
        } while query.cursor != nil && pages.count < 10
        return pages
    }

    @Test("pages and cursors count only the clips that match, newest first")
    func paging() {
        #expect(pages(limit: 4) == [["8", "7", "6", "5"], ["4", "3", "2", "1"], ["0"]])
        #expect(pages(limit: 2, text: "door") == [["8", "6"], ["4", "2"], ["0"]])
        #expect(pages(limit: 5, text: "door") == [["8", "6", "4", "2", "0"]])
        #expect(pages(limit: 1, types: [.vehicle], text: "door") == [["6"], ["0"]])
        #expect(pages(limit: 2, text: "truck") == [[]])
    }

    @Test("a search by type or by the name of a trigger must know what triggered each clip", arguments: [
        (nil, nil, false), ([], "", false), ([.person], nil, true), (nil, "red truck", false), (nil, "red Vehicles", true), (nil, "🚚", false),
    ] as [([DetectionKind]?, String?, Bool)])
    func needsTriggers(types: [DetectionKind]?, text: String?, expected: Bool) {
        #expect(LiveCameraAPI.needsTriggers(RecordingQuery(from: start, to: start, types: types, text: text)) == expected)
    }

    @Test("a damaged file of descriptions costs the sentences, not the answer")
    func damagedFile() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "descriptions-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not JSON".utf8).write(to: file)
        let saved = await EventDescriptions(file: file, isOn: { true }).all()
        #expect(pages(limit: 9, from: saved) == [["8", "7", "6", "5", "4", "3", "2", "1", "0"]])
        #expect(pages(limit: 9, text: "vehicle", from: saved) == [["6", "3", "0"]])
    }

    @Test("a description follows its alert as an event of its own")
    func followUp() {
        let event = LiveCameraAPI.eventResource(.init(
            cameraID: camera, channel: 2, kind: .described(tag: "people", text: "Person standing by a door"), timestamp: start
        ))
        #expect(event.kind == .described)
        #expect(event.detection == .person)
        #expect(event.timestamp == start)
        #expect(event.description == "Person standing by a door")
    }
}

@Suite("MotionEventStream")
struct MotionEventStreamTests {

    @Test("Subscribe then publish delivers the event")
    func deliversEvents() async {
        let bus = MotionEventStream()   // fresh instance for isolation
        let stream = await bus.subscribe()
        var iterator = stream.makeAsyncIterator()

        let cam = UUID()
        await bus.publish(.init(cameraID: cam, channel: 3, kind: .ai("vehicle"), timestamp: Date(timeIntervalSince1970: 1)))

        let received = await iterator.next()
        #expect(received?.cameraID == cam)
        #expect(received?.channel == 3)
        #expect(received?.kind == .ai("vehicle"))
    }

    @Test("A finished subscription is unregistered")
    func unsubscribeOnTerminate() async {
        let bus = MotionEventStream()
        do {
            let stream = await bus.subscribe()
            #expect(await bus.subscriberCount == 1)
            _ = stream   // drop at end of scope → onTermination fires
        }
        // Allow the termination handler's unsubscribe task to run.
        await Task.yield()
        // Best-effort: the count returns to zero once the stream is released.
        var count = await bus.subscriberCount
        var spins = 0
        while count != 0 && spins < 100 {
            await Task.yield()
            count = await bus.subscriberCount
            spins += 1
        }
        #expect(count == 0)
    }
}
