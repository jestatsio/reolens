import Foundation
import ReolinkAPI
import ReolinkBaichuan
import Testing
@testable import AppShared

@MainActor
@Suite("A day of all cameras", .timeLimit(.minutes(1)))
struct AllRecordingsModelTests {
    private typealias Scope = AllRecordingsModel.Scope

    private let door = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Front Door")
    private let yard = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Backyard")
    private let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_763_467_200))
    private var dayBefore: Date { Calendar.current.date(byAdding: .day, value: -1, to: day)! }

    private let cache = RecordingsCache()
    // Kept long enough for a fixed day.
    private let index = RecordingIndex(storeURL: nil, retentionDays: 36_500)
    private let hub = FakeRecordingsDataSource()

    private func model(waitForMore: @escaping @MainActor () async -> Void = {}) -> AllRecordingsModel {
        AllRecordingsModel(cache: cache, index: index, waitForMore: waitForMore, waitWhileBusy: {})
    }

    private func clip(_ name: String, _ camera: CameraChannelKey, hour: Int = 8, on day: Date? = nil) -> ScopedRecording {
        let start = (day ?? self.day).addingTimeInterval(TimeInterval(hour * 3600))
        return ScopedRecording(
            file: SearchFile(name: name, StartTime: ReolinkTime(date: start), EndTime: ReolinkTime(date: start.addingTimeInterval(60))),
            cameraKey: camera
        )
    }

    private func scope(
        _ cameras: [CameraChannelKey], clips: @escaping @MainActor (Date) -> AsyncStream<[ScopedRecording]>
    ) -> Scope {
        Scope(
            hubs: Set(cameras.map(\.deviceID)), cameras: cameras,
            sources: cameras.map { .init(source: hub, camera: $0, channelUID: nil) }, clips: clips
        )
    }

    private func answer(_ batches: [ScopedRecording]...) -> @MainActor (Date) -> AsyncStream<[ScopedRecording]> {
        { _ in
            AsyncStream { continuation in
                for batch in batches { continuation.yield(batch) }
                continuation.finish()
            }
        }
    }

    private func names(_ model: AllRecordingsModel) -> [String] { model.rows.map(\.file.name) }

    private func waitForDetails(_ model: AllRecordingsModel) async throws {
        while model.isLoadingDetails { try await Task.sleep(for: .milliseconds(1)) }
    }

    // MARK: - When to load

    @Test("a camera that connects later loads the day again, another name or hour doesn't")
    func reloadKey() {
        let renamed = CameraChannelKey(deviceID: door.deviceID, channel: 0, label: "Porch")
        let second = CameraChannelKey(deviceID: door.deviceID, channel: 1, label: "Driveway")
        let key = scope([door], clips: answer()).reloadKey(day: day)
        #expect(scope([renamed], clips: answer()).reloadKey(day: day.addingTimeInterval(3600)) == key)
        // On the same hub.
        #expect(scope([door, second], clips: answer()).reloadKey(day: day) != key)
        #expect(scope([door], clips: answer()).reloadKey(day: dayBefore) != key)
    }

    @Test("clips can still come while a camera is connecting")
    func connecting() async {
        let model = model()
        #expect(model.isLoading(with: [.connected]))
        await model.reload(scope([door], clips: answer([])), day: day)
        #expect(model.isLoading(with: [.connected, .connecting]))
        #expect(!model.isLoading(with: [.connected, .disconnected, .error("no answer")]))
    }

    @Test("when a camera connects, the clips stay while more cameras may follow")
    func laterCamera() async {
        var shownMeanwhile: [[String]] = []
        var running: AllRecordingsModel?
        let model = model { shownMeanwhile.append(running.map(names) ?? []) }
        running = model
        await model.reload(scope([door], clips: answer([clip("a", door)])), day: day)
        // The first load has nothing to wait for.
        #expect(shownMeanwhile.isEmpty)
        await model.reload(scope([door, yard], clips: answer([clip("b", yard, hour: 9)], [clip("a", door)])), day: day)
        #expect(shownMeanwhile == [["a"]])
        #expect(names(model) == ["b", "a"])
    }

    @Test("a camera's clips stay until it has answered again")
    func slowCamera() async throws {
        let model = model()
        await model.reload(scope([door, yard], clips: answer([clip("a", door), clip("b", yard, hour: 9)])), day: day)
        let (clips, slow) = AsyncStream.makeStream(of: [ScopedRecording].self)
        let loading = Task { await model.reload(scope([door, yard]) { _ in clips }, day: day, force: true) }
        slow.yield([clip("a2", door)])
        while names(model) != ["b", "a2"] { try await Task.sleep(for: .milliseconds(1)) }
        slow.finish()
        await loading.value
        // The other one had nothing this time.
        #expect(names(model) == ["a2"])
    }

    // MARK: - Cache

    @Test("a canceled load doesn't save a part of the clips")
    func canceled() async throws {
        let model = model(), (clips, slow) = AsyncStream.makeStream(of: [ScopedRecording].self)
        let scope = scope([door, yard]) { _ in clips }
        let loading = Task { await model.reload(scope, day: day) }
        slow.yield([clip("a", door)])
        while model.rows.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        loading.cancel()
        await loading.value
        #expect(await cache.get(sessionIDs: scope.hubs, cameras: scope.identities, day: day) == nil)
    }

    @Test("without a camera nothing is saved, because nobody was asked")
    func noCameras() async {
        let model = model()
        let scope = Scope(hubs: [door.deviceID], cameras: [], sources: [], clips: answer())
        await model.reload(scope, day: day)
        #expect(!model.isLoading)
        #expect(await cache.get(sessionIDs: scope.hubs, cameras: [], day: day) == nil)
    }

    @Test("clips from the cache get their details, too")
    func cachedClips() async throws {
        let scope = scope([door]) { _ in
            Issue.record("asked the camera")
            return AsyncStream { $0.finish() }
        }
        await cache.set(sessionIDs: scope.hubs, cameras: scope.identities, day: day, rows: [clip("a", door)])
        let model = model()
        await model.reload(scope, day: day)
        #expect(names(model) == ["a"])
        try await waitForDetails(model)
        #expect(model.details[door]?["a"] != nil)

        // They are there now.
        await model.reload(scope, day: day)
        #expect(!model.isLoadingDetails)
        #expect(hub.findCalls.count == 1)
    }

    // MARK: - Details

    @Test("what was found can be searched for")
    func intoTheIndex() async throws {
        let start = day.addingTimeInterval(8 * 3600)
        hub.alarmVideosForFindCall = [BaichuanAlarmVideoFile(
            fileName: "alarm", startTime: ReolinkTime(date: start), endTime: ReolinkTime(date: start.addingTimeInterval(60)),
            alarmType: "people"
        )]
        let model = model()
        await model.reload(scope([door], clips: answer([clip("a", door)])), day: day)
        try await waitForDetails(model)
        #expect(model.details[door]?["a"]?.detections == [.person])
        #expect(await index.query(.init(tagFilter: [.person])).map(\.fileName) == ["a"])
    }

    @Test("refreshing asks for everything again")
    func refresh() async throws {
        var asked = 0
        let clips = answer([clip("a", door)])
        let scope = scope([door]) { day in
            asked += 1
            return clips(day)
        }
        let model = model()
        for force in [false, true] {
            await model.reload(scope, day: day, force: force)
            try await waitForDetails(model)
        }
        #expect(asked == 2)
        #expect(hub.findCalls.count == 2)
    }

    @Test("what is found late for one day doesn't land in another")
    func otherDay() async throws {
        let gate = AsyncSignal()
        hub.subSearchGate = gate
        let model = model()
        await model.reload(scope([door], clips: answer([clip("old", door, on: dayBefore)])), day: dayBefore)
        while hub.subSearchesStarted == 0 { try await Task.sleep(for: .milliseconds(1)) }

        await model.reload(scope([yard], clips: answer([])), day: day)
        gate.release()
        await hub.waitForSubSearch()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.details.isEmpty)
        #expect(model.rows.isEmpty)
        #expect(model.shownDay == day)
    }

    @Test("leaving the screen stops the lookups")
    func leaving() async throws {
        let gate = AsyncSignal()
        hub.subSearchGate = gate
        let model = model()
        await model.reload(scope([door], clips: answer([clip("a", door)])), day: day)
        while hub.subSearchesStarted == 0 { try await Task.sleep(for: .milliseconds(1)) }
        model.stop()
        gate.release()
        await hub.waitForSubSearch()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.details.isEmpty)
    }

    // MARK: - Names

    @Test("with several devices a camera says where it is, with one name when both are the same")
    func labels() {
        let channels = [
            ChannelStatus(channel: 0, name: "Driveway", online: 1, typeInfo: nil),
            ChannelStatus(channel: 1, name: "Home", online: 1, typeInfo: nil),
        ]
        func labels(isOnlyDevice: Bool) -> [String] {
            CameraChannelKey.all(of: channels, on: UUID(), named: "Home", isOnlyDevice: isOnlyDevice).map(\.label)
        }
        #expect(labels(isOnlyDevice: true) == ["Driveway", "Home"])
        #expect(labels(isOnlyDevice: false) == ["Home · Driveway", "Home"])
    }
}

@MainActor
@Suite("Searching all days", .timeLimit(.minutes(1)))
struct RecordingSearchTests {
    private let door = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Front Door")
    private let index = RecordingIndex(storeURL: nil, retentionDays: 36_500)
    private let history = NLSearchHistory(defaults: UserDefaults(suiteName: "RecordingSearchTests-\(UUID().uuidString)")!)
    private let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_763_467_200))

    private func ingest(_ name: String, _ kind: DetectionType) async -> SearchFile {
        let start = ReolinkTime(date: day.addingTimeInterval(3600)), end = ReolinkTime(date: day.addingTimeInterval(3660))
        let file = SearchFile(name: name, StartTime: start, EndTime: end, trigger: kind.bit)
        await index.ingest([file], cameraID: door.deviceID, cameraName: "Old Name", channel: 0, day: day)
        return file
    }

    @Test("only a search that found something is remembered")
    func remembered() async {
        _ = await ingest("a", .person)
        let search = RecordingSearch(index: index, history: history)
        #expect(search.isSearching("vehicles"))
        await search.run("vehicles", cameras: [])
        #expect(!search.isSearching(" vehicles "))
        #expect(search.hits.isEmpty)
        #expect(history.entries.isEmpty)
        await search.run(" people ", cameras: [])
        #expect(search.hits.count == 1)
        #expect(history.entries == ["people"])
        await search.run("", cameras: [])
        #expect(search.hits.isEmpty)
    }

    @Test("a hit is a clip with its kinds and the camera's name of today")
    func items() async throws {
        let file = await ingest("a", .person)
        let search = RecordingSearch(index: index, history: history)
        await search.run("people", cameras: [])
        let bookmark = try #require(RecordingBookmark(file: file, cameraID: door.deviceID, channel: 0, detections: []))

        let found = try #require(search.items(loaded: [], cameras: [door], bookmarks: [bookmark]).first)
        #expect(found.camera == door)
        #expect(found.title == "Person")
        #expect(found.isBookmarked)
        #expect(search.items(loaded: [], cameras: [], bookmarks: []).first?.camera.label == "Old Name")

        // The same clip, as the screen has it.
        let loaded = RecordingItem(ScopedRecording(file: file, cameraKey: door), details: ClipDetails(low: file))
        #expect(search.items(loaded: [loaded], cameras: [door], bookmarks: []) == [loaded])
    }
}

@MainActor
@Suite("Where a clip's picture comes from")
struct RecordingPictureSourceTests {
    private let door = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Front Door")

    private func file(_ name: String) -> SearchFile {
        let time = ReolinkTime(year: 2025, mon: 11, day: 18, hour: 8, min: 0, sec: 0)
        return SearchFile(name: name, StartTime: time, EndTime: time)
    }

    private func clip(low: Bool = true) -> RecordingItem {
        RecordingItem(
            ScopedRecording(file: file("high"), cameraKey: door), details: ClipDetails(low: low ? file("low") : nil),
            isBookmarked: true
        )
    }

    private var bookmark: RecordingBookmark {
        RecordingBookmark(cameraID: door.deviceID, channel: 0, startEpoch: 0, endEpoch: 30, sourceFileName: "high")
    }

    private func source(
        isListed: @escaping @MainActor () -> Bool = { true }, mayAsk: Bool = true, played: Set<String> = [],
        hasBookmarkCopy: Bool = false, asked: @escaping @MainActor (String) -> Void = { _ in }
    ) -> RecordingPictureSource {
        RecordingPictureSource(
            isListed: isListed, mayAsk: { mayAsk },
            playedCopy: { played.contains($0) ? URL(filePath: "/played/\($0)") : nil },
            bookmarkCopy: { _ in hasBookmarkCopy ? URL(filePath: "/bookmark") : nil },
            address: { file in
                asked(file.name)
                return URL(string: "http://127.0.0.1/\(file.name)")
            }
        )
    }

    @Test("a copy on this device comes first, and also does for a battery camera", arguments: [true, false])
    func localCopies(mayAsk: Bool) async {
        func path(played: Set<String>, hasBookmarkCopy: Bool) async -> String? {
            let source = source(mayAsk: mayAsk, played: played, hasBookmarkCopy: hasBookmarkCopy) { _ in Issue.record("asked") }
            return await source.url(of: clip(), bookmarks: [bookmark])?.path
        }
        #expect(await path(played: ["high", "low"], hasBookmarkCopy: true) == "/bookmark")
        #expect(await path(played: ["high", "low"], hasBookmarkCopy: false) == "/played/high")
        #expect(await path(played: ["low"], hasBookmarkCopy: false) == "/played/low")
    }

    @Test("from the camera only the Low clip is loaded")
    func lowClip() async {
        #expect(await source().url(of: clip(), bookmarks: [])?.lastPathComponent == "low")
        #expect(await source(asked: { _ in Issue.record("asked") }).url(of: clip(low: false), bookmarks: []) == nil)
    }

    @Test("a battery camera isn't asked")
    func battery() async {
        #expect(await source(mayAsk: false) { _ in Issue.record("asked") }.url(of: clip(), bookmarks: []) == nil)
    }

    @Test("a removed camera has no picture, not even a saved one")
    func removed() async {
        #expect(await source(isListed: { false }, played: ["high"]).url(of: clip(), bookmarks: []) == nil)
        // Removed while its address was looked up.
        var isListed = true
        let late = source(isListed: { isListed }) { _ in isListed = false }
        #expect(await late.url(of: clip(), bookmarks: []) == nil)
    }

    @Test("a bookmark without its clip doesn't ask the camera")
    func bookmarkOnly() async {
        let item = RecordingItem(bookmark, camera: door)
        #expect(await source(asked: { _ in Issue.record("asked") }).url(of: item, bookmarks: [bookmark]) == nil)
        #expect(await source(played: ["high"]).url(of: item, bookmarks: [bookmark])?.path == "/played/high")
    }
}
