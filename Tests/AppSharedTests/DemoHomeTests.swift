import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

/// A folder with a file for every sample camera. Deleted with the instance.
final class SampleFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "demo-\(UUID().uuidString)")
    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for channel in SampleCamera.channels {
            try Data().write(to: url.appending(path: "demo-\(channel.slug).jpg"))
            try Data().write(to: url.appending(path: "demo-\(channel.slug).mp4"))
        }
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}
@MainActor
private final class ShownRows { var rows: [FollowRow] = [] }
@MainActor
@Suite("The demo home", .timeLimit(.minutes(1)))
struct DemoHomeTests {
    /// Noon, so "4 minutes ago" is today in every time zone.
    private static let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_750_000_000))!
    private func makeHome() async throws -> (store: CameraStore, session: CameraSession, sample: SampleCamera, folder: SampleFolder) {
        let folder = try SampleFolder()
        let sample = try #require(SampleCamera(footage: folder.url, started: Self.noon))
        let store = await DemoHome.makeStore(sample)
        let session = try #require(store.session(for: DemoHome.cameraID))
        await session.connect()
        return (store, session, sample, folder)
    }
    @Test("It is offered only when every file is there")
    func needsFootage() throws {
        #expect(SampleCamera(footage: nil) == nil)
        let folder = try SampleFolder()
        #expect(SampleCamera(footage: folder.url) != nil)
        try FileManager.default.removeItem(at: folder.url.appending(path: "demo-garage.jpg"))
        #expect(SampleCamera(footage: folder.url) == nil)
    }
    @Test("It is connected at once, with its cameras, and stays so after Reconnect")
    func connects() async throws {
        let (store, session, sample, _) = try await makeHome()
        #expect(session.status == .connected)
        #expect(store.selection == .device(DemoHome.cameraID))
        #expect(session.liveChannels.map(\.name) == ["Front Door", "Driveway", "Backyard", "Garage"])
        #expect(session.baichuanClient == nil)
        #expect(await session.snapshotURL(channel: 0) == nil)
        store.clearTLSFingerprint(for: DemoHome.cameraID)
        store.setPassword("anything", for: DemoHome.cameraID)
        let again = try #require(store.session(for: DemoHome.cameraID))
        #expect(again !== session)
        #expect(again.sample?.footage == sample.footage)
    }
    @Test("The recordings screens get its clips, and an alert opens its clip")
    func recordings() async throws {
        let (store, session, sample, folder) = try await makeHome()
        // Its last use would delete the files.
        defer { withExtendedLifetime(folder) {} }
        let loader = RecordingsLoader(
            source: session, channel: 0, channelUID: nil, initialDate: Self.noon,
            cameraID: DemoHome.cameraID, cameraName: "Demo Home", index: store.places.recordings)
        await loader.reload()
        #expect(loader.errorMessage == nil)
        #expect(loader.files.count == 2)
        #expect(loader.files.first.map { loader.effectiveDetections(for: $0) } == [.person])
        for alert in await store.places.alerts.snapshot() {
            let day = Calendar.current.dateInterval(of: .day, for: alert.timestamp)!
            guard case .success(let files, _, _) = await session.search(
                channel: alert.channel, streamType: "main", start: day.start, end: day.end, captureRaw: false)
            else { Issue.record("no list"); continue }
            #expect(files.contains { $0.startDate == alert.timestamp })
        }
        let clip = try #require(loader.files.first)
        #expect(try await session.recordingURL(of: clip) == sample.video(0))
        // The list can come from the demo before this one.
        let later = try #require(SampleCamera(footage: sample.footage, started: Self.noon + 600))
        #expect(SampleCamera.clips(before: Self.noon).allSatisfy { later.video(ofClip: $0.fileName) == later.video($0.channel.number) })
        #expect(later.video(ofClip: "Mp4Record/other.mp4") == nil)
        let key = CameraChannelKey(deviceID: DemoHome.cameraID, channel: 1, label: "Driveway")
        var all: [ScopedRecording] = []
        let sources = [AllRecordingsLoader.ChannelSource(source: session, camera: key, channelUID: nil)]
        for await answer in AllRecordingsLoader.clipsStream(from: sources, day: Self.noon) { all += answer.clips ?? [] }
        #expect(all.map(\.file.triggers) == [[.vehicle]])
        #expect(await session.lowClip(for: clip, channel: 0) == nil)
    }
    @Test("Follow the Action shows a walk past three cameras")
    func walk() async throws {
        let (_, session, _, _) = try await makeHome()
        let sources = session.liveChannels.map { channel in
            FollowDay.Source(
                camera: .init(deviceID: DemoHome.cameraID, channel: channel.channel, label: channel.name ?? ""), uid: nil, session: session)
        }
        let shown = ShownRows()
        let day = Calendar.current.dateInterval(of: .day, for: Self.noon)!
        await FollowDay.load(sources, day: day, until: Self.noon, quality: .low, alerts: [:]) { shown.rows.append($0) }
        let rows = shown.rows
        let spans = FollowOrder.sorted(rows.map(\.spans))
        #expect(spans.map(\.camera.label) == ["Front Door", "Driveway", "Front Door", "Backyard"])
        #expect(spans.map { Self.noon.timeIntervalSince($0.start) } == [18_600, 270, 240, 210])
        #expect(spans.map(\.detections) == [[.person], [.vehicle], [.person], [.pet]])
        // The garage saw nothing.
        #expect(rows.last?.files.isEmpty == true)
        #expect(rows.last?.state == .ready)
    }
    @Test("Anything else asked of its camera is answered inside the app")
    func refuses() async throws {
        let (_, session, _, _) = try await makeHome()
        await session.ptz(channel: 0, op: .left)
        await #expect(throws: ReolinkClientError.self) {
            try await session.client.sendIgnoringValue(Commands.getOsd(channel: 0))
        }
        for address in ["https://example.com/a", "http://192.168.1.2/cgi-bin/api.cgi", "http://demo-1:9000"] {
            #expect(DemoAnswers.canInit(with: URLRequest(url: URL(string: address)!)))
        }
    }
    @Test("Nothing it keeps is the user's")
    func separatePlaces() async throws {
        let (store, _, _, _) = try await makeHome()
        #expect(store.places.sample != nil)
        #expect(store.places.keychain !== HomePlaces.user.keychain)
        #expect(store.places.hubExpansion !== HubExpansionStore.shared)
        #expect(store.places.alerts !== NotificationHistory.shared)
        #expect(store.places.recordings !== RecordingIndex.shared)
        #expect(store.places.searches !== NLSearchHistory.shared)
        #expect(store.places.recordingLists !== RecordingsCache.shared)
        #expect(store.preferences.defaults is MemoryDefaults)
        #expect(HomePlaces.user.sample == nil)
    }
    @Test("Changes in it last only as long as it does")
    func changesStayInMemory() async throws {
        let (store, _, sample, _) = try await makeHome()
        let id = DemoHome.cameraID
        store.rename(id, to: "My House")
        store.setRotation(90, for: id, channel: 0, stream: .main)
        store.setPrimary(deviceID: id, channel: 2, allChannels: sample.channelStatuses)
        store.hubExpansion.setExpanded(false, for: id)
        store.showCameraNameOnFeed = true
        store.places.searches.record("dog")
        #expect(store.cameras.first?.displayName == "My House")
        #expect(store.primaryChannel(for: id) == 2)
        let fresh = await DemoHome.makeStore(sample)
        #expect(fresh.cameras.first?.displayName == "Demo Home")
        #expect(fresh.rotation(for: id, channel: 0, stream: .main) == 0)
        #expect(fresh.hubExpansion.isExpanded(deviceID: id))
        #expect(!fresh.showCameraNameOnFeed)
        #expect(fresh.places.searches.entries.isEmpty)
        fresh.remove(id)
        #expect(fresh.cameras.isEmpty)
    }
    @Test("Its settings answer every typed call, and stay in memory")
    func memoryDefaults() {
        let defaults = MemoryDefaults(), key = "com.reolens.test.memoryDefaults"
        defaults.set(true, forKey: key); #expect(defaults.bool(forKey: key))
        defaults.set(7, forKey: key); #expect(defaults.integer(forKey: key) == 7)
        defaults.set(1.5, forKey: key); #expect(defaults.double(forKey: key) == 1.5)
        defaults.set(["a"], forKey: key); #expect(defaults.stringArray(forKey: key) == ["a"])
        #expect(UserDefaults.standard.object(forKey: key) == nil)
        defaults.removeObject(forKey: key); #expect(defaults.object(forKey: key) == nil)
    }
}
