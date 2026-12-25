import Foundation
import ReolinkAPI
import ReolinkBaichuan
import Testing
@testable import AppShared

@MainActor
@Suite("A day of all cameras", .timeLimit(.minutes(1)))
struct AllRecordingsModelTests {
    private typealias Scope = AllRecordingsModel.Scope
    private typealias Answer = AllRecordingsLoader.Answer

    private let door = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Front Door")
    private let yard = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Backyard")
    private let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_763_467_200))
    private var dayBefore: Date { Calendar.current.date(byAdding: .day, value: -1, to: day)! }

    private let cache = RecordingsCache()
    // Kept long enough for a fixed day.
    private let index = RecordingIndex(storeURL: nil, retentionDays: 36_500)
    private let hub = FakeRecordingsDataSource()

    private func model(waitForMore: @escaping @MainActor () async -> Void = {}) -> AllRecordingsModel {
        AllRecordingsModel(cache: cache, index: index, descriptions: { [] }, waitForMore: waitForMore, waitWhileBusy: {})
    }

    private func clip(_ name: String, _ camera: CameraChannelKey, hour: Int = 8, on day: Date? = nil) -> ScopedRecording {
        let start = (day ?? self.day).addingTimeInterval(TimeInterval(hour * 3600))
        return ScopedRecording(
            file: SearchFile(name: name, StartTime: ReolinkTime(date: start), EndTime: ReolinkTime(date: start.addingTimeInterval(60))),
            cameraKey: camera
        )
    }

    private func scope(
        _ cameras: [CameraChannelKey], clips: @escaping @MainActor (Date) -> AsyncStream<Answer>
    ) -> Scope {
        Scope(
            hubs: Set(cameras.map(\.deviceID)), cameras: cameras,
            sources: cameras.map { .init(source: hub, camera: $0, channelUID: nil) }, clips: clips
        )
    }

    private func said(_ camera: CameraChannelKey, _ clips: ScopedRecording...) -> Answer { Answer(camera: camera, clips: clips) }

    private func noAnswer(_ camera: CameraChannelKey) -> Answer { Answer(camera: camera, clips: nil) }

    private func answer(_ answers: Answer...) -> @MainActor (Date) -> AsyncStream<Answer> {
        { _ in
            AsyncStream { continuation in
                for answer in answers { continuation.yield(answer) }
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
        await model.reload(scope([door], clips: answer(said(door))), day: day)
        #expect(model.isLoading(with: [.connected, .connecting]))
        #expect(!model.isLoading(with: [.connected, .disconnected, .error("no answer")]))
    }

    @Test("when a camera connects, the clips stay while more cameras may follow")
    func laterCamera() async {
        var shownMeanwhile: [[String]] = []
        var running: AllRecordingsModel?
        let model = model { shownMeanwhile.append(running.map(names) ?? []) }
        running = model
        await model.reload(scope([door], clips: answer(said(door, clip("a", door)))), day: day)
        // The first load has nothing to wait for.
        #expect(shownMeanwhile.isEmpty)
        await model.reload(scope([door, yard], clips: answer(said(yard, clip("b", yard, hour: 9)), said(door, clip("a", door)))), day: day)
        #expect(shownMeanwhile == [["a"]])
        #expect(names(model) == ["b", "a"])
    }

    @Test("a camera's clips stay until it has answered again")
    func slowCamera() async throws {
        let model = model()
        await model.reload(
            scope([door, yard], clips: answer(said(door, clip("a", door)), said(yard, clip("b", yard, hour: 9)))), day: day
        )
        let (clips, slow) = AsyncStream.makeStream(of: Answer.self)
        let loading = Task { await model.reload(scope([door, yard]) { _ in clips }, day: day, force: true) }
        slow.yield(said(door, clip("a2", door)))
        while names(model) != ["b", "a2"] { try await Task.sleep(for: .milliseconds(1)) }
        // This time it had nothing.
        slow.yield(said(yard))
        slow.finish()
        await loading.value
        #expect(names(model) == ["a2"])
        #expect(model.unanswered.isEmpty)
    }

    // MARK: - No answer

    @Test("a camera that doesn't answer keeps its clips of that day, is known as missing, and its day isn't saved")
    func noAnswer() async throws {
        let model = model(), both = scope([door, yard], clips: answer(said(door, clip("a2", door)), noAnswer(yard)))
        await model.reload(both, day: day)
        #expect(names(model) == ["a2"])
        #expect(model.unanswered == [yard])
        #expect(model.isMissing(yard.deviceID))
        #expect(!model.hasAnswered(yard))
        #expect(!model.isMissing(door.deviceID))
        #expect(await cache.get(sessionIDs: both.hubs, cameras: both.identities, day: day) == nil)

        // It answers, and then no longer.
        await model.reload(
            scope([door, yard], clips: answer(said(door), said(yard, clip("b", yard)))), day: day, force: true
        )
        #expect(model.unanswered.isEmpty)
        await model.reload(both, day: day, force: true)
        #expect(Set(names(model)) == ["a2", "b"])
        #expect(model.unanswered == [yard])

        // Those of another day would be wrong.
        await model.reload(scope([door, yard], clips: answer(noAnswer(door), noAnswer(yard))), day: dayBefore)
        #expect(names(model).isEmpty)
        #expect(model.unanswered == [door, yard])
    }

    @Test("a camera that didn't answer is missing at once, while another one still takes its time")
    func missingMeanwhile() async throws {
        let (answers, more) = AsyncStream.makeStream(of: Answer.self)
        let model = model(), both = scope([door, yard]) { _ in answers }
        let load = Task { await model.reload(both, day: day) }
        more.yield(noAnswer(door))
        await waitUntil { model.isMissing(door.deviceID) }
        #expect(model.isLoading)
        #expect(model.unanswered == [door])
        more.yield(said(yard))
        more.finish()
        await load.value
        #expect(model.unanswered == [door])
    }

    @Test("a device that is gone keeps its clips of that day, and doesn't keep the others' from being saved")
    func silentDevice() async throws {
        let model = model()
        await model.reload(
            scope([door, yard], clips: answer(said(door, clip("a", door)), said(yard, clip("b", yard, hour: 9)))), day: day
        )
        let alone = Scope(
            hubs: [door.deviceID, yard.deviceID], cameras: [door], sources: [.init(source: hub, camera: door, channelUID: nil)],
            clips: answer(said(door, clip("a2", door)))
        )
        #expect(alone.silent == [yard.deviceID])
        await model.reload(alone, day: day)
        #expect(names(model) == ["b", "a2"])
        let saved = await cache.get(sessionIDs: alone.hubs, cameras: alone.identities, day: day)
        #expect(saved?.rows.map(\.file.name) == ["a2"])

        // Also when the day comes from there.
        await model.reload(alone, day: day)
        #expect(names(model) == ["b", "a2"])
    }

    @Test("the summary of today doesn't count clips while some are missing")
    func digest() async {
        let model = model(), today = Calendar.current.startOfDay(for: Date())
        let scope = scope([door, yard], clips: answer(said(door), said(yard)))
        await model.reload(scope, day: today)
        #expect(model.digest != nil)
        await model.reload(self.scope([door, yard], clips: answer(said(door), noAnswer(yard))), day: today, force: true)
        #expect(model.digest == nil)
    }

    @Test("says which cameras are missing, and only those that the filter lets through")
    func missing() {
        let garage = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Garage")
        func missing(
            _ unanswered: Set<CameraChannelKey>, garage status: ConnectionStatus = .connected, _ filter: RecordingFilter = .init()
        ) -> String? {
            MissingClips(
                devices: [
                    .init(name: "Front Door", id: door.deviceID, status: .connected, cameras: [door]),
                    .init(name: "Backyard", id: yard.deviceID, status: .error("no answer"), cameras: [yard]),
                    // It hasn't connected yet.
                    .init(name: "Garage", id: garage.deviceID, status: status, cameras: []),
                ],
                unanswered: unanswered, filter: filter
            ).text
        }
        #expect(missing([]) == nil)
        #expect(missing([door]) == "Couldn't load clips from Front Door.")
        #expect(missing([], garage: .error("signed out")) == "Couldn't load clips from Garage.")
        #expect(missing([], garage: .connecting) == nil)
        #expect(missing([door, yard], garage: .disconnected) == "Couldn't load clips from 3 cameras.")
        #expect(missing([door, yard], garage: .disconnected, .init(cameras: [yard])) == "Couldn't load clips from Backyard.")
        #expect(missing([yard], garage: .disconnected, .init(cameras: [door])) == nil)
        #expect(missing([yard], garage: .disconnected, .init(cameras: [garage])) == "Couldn't load clips from Garage.")
    }

    // MARK: - Refreshing

    @Test("says which cameras can't be searched, and why nothing shows when there are no others")
    func unsearchable() {
        let garage = CameraChannelKey(deviceID: UUID(), channel: 0, label: "Garage")
        func device(_ camera: CameraChannelKey, isKnown: Bool = true) -> MissingClips.Device {
            .init(name: camera.label, id: camera.deviceID, status: .connected, cameras: isKnown ? [camera] : [])
        }
        func cameras(
            _ devices: [MissingClips.Device], others: [MissingClips.Device] = [], _ filter: RecordingFilter = .init()
        ) -> UnsearchableCameras { UnsearchableCameras(devices: devices, others: others, filter: filter) }

        let one = "Reolens can't look up recordings on Front Door, because its web access is off or missing."
        #expect(cameras([device(door)]).reason == one)
        // It hasn't connected yet.
        #expect(cameras([device(door, isKnown: false)]).reason == one)
        #expect(cameras([device(door), device(yard)]).reason
            == "Reolens can't look up recordings on these cameras, because their web access is off or missing.")

        let mixed = cameras([device(door)], others: [device(garage)])
        #expect(mixed.reason == nil)
        #expect(mixed.note == "Front Door can't be searched.")
        #expect(cameras([device(door), device(yard)], others: [device(garage)]).note == "2 cameras can't be searched.")
        // The filter chose only that one, or only the other.
        #expect(cameras([device(door)], others: [device(garage)], .init(cameras: [door])).reason == one)
        let hidden = cameras([device(door)], others: [device(garage)], .init(cameras: [garage]))
        #expect(hidden.reason == nil)
        #expect(hidden.note == nil)
        #expect(cameras([], others: [device(garage)]).reason == nil)
        #expect(cameras([]).reason == nil)
    }

    @Test("a refresh doesn't load once the screen has gone, and does when it is back")
    func refreshAfterLeaving() async {
        var asked = 0
        let clips = answer(said(door))
        let scope = scope([door]) { day in
            asked += 1
            return clips(day)
        }
        let model = model(), day = day
        await model.refresh({ scope }, day: { day }, after: { model.disappeared() })
        #expect(asked == 0)
        model.appeared()
        await model.refresh({ scope }, day: { day }, after: {})
        #expect(asked == 1)
    }

    // MARK: - Cache

    @Test("a canceled load doesn't save a part of the clips")
    func canceled() async throws {
        let model = model(), (clips, slow) = AsyncStream.makeStream(of: Answer.self)
        let scope = scope([door, yard]) { _ in clips }
        let loading = Task { await model.reload(scope, day: day) }
        slow.yield(said(door, clip("a", door)))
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
        await model.reload(scope([door], clips: answer(said(door, clip("a", door)))), day: day)
        try await waitForDetails(model)
        #expect(model.details[door]?["a"]?.detections == [.person])
        #expect(await index.query(.init(tagFilter: [.person])).map(\.fileName) == ["a"])
    }

    @Test("what a camera has deleted can't be found anymore, and what one that didn't answer had still can")
    func outOfTheIndex() async {
        func found() async -> Set<String> { Set(await index.query(.init()).map(\.fileName)) }
        let model = model()
        await model.reload(scope([door, yard], clips: answer(said(door, clip("a", door)), said(yard, clip("b", yard)))), day: day)
        #expect(await found() == ["a", "b"])
        await model.reload(scope([door, yard], clips: answer(said(door), noAnswer(yard))), day: day, force: true)
        #expect(await found() == ["b"])
    }

    @Test("refreshing asks for everything again")
    func refresh() async throws {
        var asked = 0
        let clips = answer(said(door, clip("a", door)))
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
        await model.reload(scope([door], clips: answer(said(door, clip("old", door, on: dayBefore)))), day: dayBefore)
        while hub.subSearchesStarted == 0 { try await Task.sleep(for: .milliseconds(1)) }

        await model.reload(scope([yard], clips: answer(said(yard))), day: day)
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
        await model.reload(scope([door], clips: answer(said(door, clip("a", door)))), day: day)
        while hub.subSearchesStarted == 0 { try await Task.sleep(for: .milliseconds(1)) }
        model.disappeared()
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

    private func search(
        descriptions: @escaping @MainActor () async -> [EventDescription] = { [] },
        waitForTyping: @escaping @MainActor () async -> Void = {}
    ) -> RecordingSearch {
        RecordingSearch(index: index, history: history, descriptions: descriptions, waitForTyping: waitForTyping)
    }

    @Test("a search shows what it found, and an empty one nothing")
    func finds() async {
        _ = await ingest("a", .person)
        let search = search()
        #expect(search.isSearching("vehicles"))
        await search.run("vehicles", cameras: [])
        #expect(!search.isSearching(" vehicles "))
        #expect(search.hits.isEmpty)
        await search.run(" people ", cameras: [])
        #expect(search.hits.count == 1)
        await search.run("", cameras: [])
        #expect(search.hits.isEmpty)
    }

    @Test("while the person types, nothing is searched, and an emptied field doesn't wait")
    func typing() async {
        _ = await ingest("a", .person)
        let pause = AsyncSignal()
        var pauses = 0
        let search = search(waitForTyping: {
            pauses += 1
            // Only the first letters are followed by more.
            if pauses == 1 { await pause.wait() }
        })
        let first = Task { await search.run("peop", cameras: []) }
        await waitUntil { pauses == 1 }
        first.cancel()
        pause.release()
        await first.value
        #expect(search.isSearching("peop"))

        await search.run("people", cameras: [])
        #expect(search.hits.count == 1)
        await search.run("", cameras: [])
        #expect(pauses == 2)
        #expect(search.hits.isEmpty)
    }

    @Test("only a search that was submitted or chosen, and that found something, is remembered")
    func remembered() async {
        _ = await ingest("a", .person)
        let search = search()
        await search.run("people", cameras: [])
        #expect(history.entries.isEmpty)
        search.remember(" people ")
        #expect(history.entries == ["people"])

        // Before its answer is there.
        search.remember("people today")
        await search.run("vehicles", cameras: [])
        #expect(history.entries == ["people"])
        search.remember("person")
        #expect(history.entries == ["people"])
        await search.run("person", cameras: [])
        #expect(history.entries == ["person", "people"])

        search.remember("vehicles")
        await search.run("vehicles", cameras: [])
        #expect(history.entries == ["person", "people"])
    }

    @Test("a description shows alone when the search names no kind, and with the clips when it does")
    func described() async {
        _ = await ingest("a", .person)
        let couch = EventDescription(
            cameraID: door.deviceID, channel: 0, cameraName: "Front Door", detection: .pet, time: day, text: "Dog lying on a couch"
        )
        let search = search(descriptions: { [couch] })
        await search.run("couch", cameras: [])
        #expect(search.described == [couch])
        #expect(search.hits.isEmpty)
        search.remember("couch")
        #expect(history.entries == ["couch"])
        await search.run("people", cameras: [])
        #expect(search.described.isEmpty)
        #expect(search.hits.count == 1)
        await search.run("umbrella", cameras: [])
        #expect(search.hits.count == 1)

        // A kind or a camera's name asks for clips, too.
        _ = await ingest("b", .pet)
        await search.run("dog", cameras: [])
        #expect(search.described == [couch])
        #expect(search.hits.count == 1)
        await search.run("couch", cameras: [.init(cameraID: door.deviceID, name: "Couch")])
        #expect(search.described == [couch])
        #expect(search.hits.count == 1)

        var filter = RecordingFilter()
        #expect(filter.allows(couch))
        filter.kinds = [.pet]
        filter.cameras = [door]
        #expect(filter.allows(couch))
        filter.kinds = [.person]
        #expect(!filter.allows(couch))
        filter = RecordingFilter(bookmarksOnly: true)
        #expect(!filter.allows(couch))
    }

    @Test("a hit is a clip with its kinds and the camera's name of today")
    func items() async throws {
        let file = await ingest("a", .person)
        let search = search()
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
