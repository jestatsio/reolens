import Testing
import Foundation
import ReolinkAPI
@testable import AppShared

@Suite("Activity list")
struct ActivityFeedTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    static let midnight = Date(timeIntervalSince1970: 1_699_920_000) // 2023-11-14 00:00 UTC
    let camera = CameraEntry(displayName: "Porch", host: "10.0.0.1", username: "admin")

    func record(
        at time: Date, source: NotificationRecord.Source = .local, channel: Int = 3, name: String = "Porch",
        tag: String? = "people", status: NotificationRecord.DeliveryStatus = .posted, tappedAt: Date? = nil
    ) -> NotificationRecord {
        NotificationRecord(
            timestamp: time, source: source, cameraID: camera.id, channel: channel, cameraName: name,
            detectionTag: tag, title: "Person detected", body: "Porch", deliveryStatus: status, tappedAt: tappedAt
        )
    }

    @Test("groups by day, newest day and newest alert first")
    func days() {
        let late = record(at: Self.midnight.addingTimeInterval(-1))
        let early = record(at: Self.midnight.addingTimeInterval(60))
        let noon = record(at: Self.midnight.addingTimeInterval(43_200))
        let days = ActivityFeed.days([early, late, noon], calendar: Self.calendar)
        #expect(days.map { $0.records.map(\.id) } == [[noon.id, early.id], [late.id]])

        // By the user's own midnight, not by UTC's.
        var losAngeles = Self.calendar
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let local = ActivityFeed.days([early, late, noon], calendar: losAngeles)
        #expect(local.map { $0.records.map(\.id) } == [[noon.id], [early.id, late.id]])
    }

    @Test("an alert opens its channel at the time it fired", arguments: [NotificationRecord.Source.local, .cloudKitSilentPush])
    func opensClip(source: NotificationRecord.Source) {
        let target = ActivityFeed.target(for: record(at: Self.midnight, source: source), cameras: [camera], now: Self.midnight.addingTimeInterval(60))
        #expect(target?.selection == .channel(deviceID: camera.id, channel: 3))
        #expect(target?.clipAt == Self.midnight)
    }

    @Test("an alert less than a minute old opens live video, like a notification tap")
    func opensLive() {
        let target = ActivityFeed.target(for: record(at: Self.midnight), cameras: [camera], now: Self.midnight.addingTimeInterval(59))
        #expect(target != nil)
        #expect(target?.clipAt == nil)
    }

    @Test("an alert from a removed camera opens nothing")
    func removedCamera() {
        let other = CameraEntry(displayName: "Garden", host: "10.0.0.2", username: "admin")
        #expect(ActivityFeed.target(for: record(at: Self.midnight), cameras: [other]) == nil)
    }

    @Test("a digest and a test alert open nothing, not even with a camera in the list", arguments: [NotificationRecord.Source.digest, .test])
    func notFromACamera(source: NotificationRecord.Source) {
        #expect(ActivityFeed.target(for: record(at: Self.midnight, source: source), cameras: [camera]) == nil)
    }

    @Test("the test event another device relays opens nothing")
    func relayedTest() {
        #expect(ActivityFeed.target(for: record(at: Self.midnight, source: .cloudKitSilentPush, tag: "test"), cameras: [camera]) == nil)
    }

    @Test("two cameras on one hub are filtered apart, under the name each has now")
    func hubCameras() {
        let porch = record(at: Self.midnight, channel: 0, name: "Porch")
        let garden = record(at: Self.midnight, channel: 1, name: "Garden")
        let renamed = record(at: Self.midnight.addingTimeInterval(60), channel: 0, name: "Front Door")
        let alerts = [renamed, garden, porch]

        let cameras = ActivityFeed.cameras(in: alerts)
        #expect(cameras.map(\.name) == ["Front Door", "Garden"])

        var filter = ActivityFeed.Filter()
        #expect(!filter.isOn)
        #expect(alerts.filter(filter.matches) == alerts)
        filter.camera = cameras.first?.id
        #expect(filter.isOn)
        #expect(alerts.filter(filter.matches) == [renamed, porch])
    }

    @Test("the status and source filters narrow each other")
    func statusAndSource() {
        let muted = record(at: Self.midnight, status: .perCameraMuted)
        let relayed = record(at: Self.midnight, source: .cloudKitSilentPush)
        let both = record(at: Self.midnight, source: .cloudKitSilentPush, status: .perCameraMuted)
        let alerts = [muted, relayed, both]
        #expect(alerts.filter(ActivityFeed.Filter(status: .perCameraMuted).matches) == [muted, both])
        #expect(alerts.filter(ActivityFeed.Filter(source: .cloudKitSilentPush).matches) == [relayed, both])
        #expect(alerts.filter(ActivityFeed.Filter(status: .perCameraMuted, source: .cloudKitSilentPush).matches) == [both])
    }

    @Test("what was seen is one filter, whichever device noted it")
    func kinds() {
        func seen(_ tag: String?, _ source: NotificationRecord.Source = .local) -> DetectionType? {
            record(at: Self.midnight, source: source, tag: tag).kind
        }
        #expect(seen("people") == .person)
        #expect(seen("dog_cat") == .pet)
        // An iPhone keeps the relayed name.
        #expect(seen("packageDelivery", .cloudKitSilentPush) == .packageDelivery)
        #expect(seen(nil) == .motion)
        #expect(seen("bicycle") == .other)
        #expect(seen("test", .cloudKitSilentPush) == nil)
        #expect(seen(nil, .digest) == nil)

        let person = record(at: Self.midnight), car = record(at: Self.midnight, tag: "vehicle")
        #expect([person, car].filter(ActivityFeed.Filter(kind: .vehicle).matches) == [car])
    }

    @Test("the menu bar lists each camera and kind once a minute, and no tests or summaries")
    func recent() {
        func at(_ seconds: TimeInterval, _ channel: Int = 3, _ tag: String? = "people", _ source: NotificationRecord.Source = .local) -> NotificationRecord {
            record(at: Self.midnight.addingTimeInterval(seconds), source: source, channel: channel, tag: tag)
        }
        let newest = at(300), otherCamera = at(299, 1), repeated = at(290), car = at(289, 3, "vehicle"), earlier = at(200)
        let all = [newest, otherCamera, repeated, car, at(280, 3, nil, .digest), at(270, 3, "test"), earlier]
        #expect(ActivityFeed.recent(all) == [newest, otherCamera, car, earlier])
        #expect(ActivityFeed.recent(all, limit: 2) == [newest, otherCamera])
    }

    @Test("the menu bar opens an alert as a tap on its notification does")
    func focus() {
        let alert = record(at: Self.midnight)
        #expect(ActivityFeed.target(for: alert, cameras: [camera], now: Self.midnight)?.focus
            == .liveChannel(deviceID: camera.id, channelID: 3))
        #expect(ActivityFeed.target(for: alert, cameras: [camera], now: Self.midnight.addingTimeInterval(90))?.focus
            == .recording(deviceID: camera.id, channelID: 3, at: Self.midnight))
    }

    @Test("VoiceOver hears title, camera, time, status and that the notification was opened")
    func spoken() {
        let plain = ActivityFeed.spoken(record(at: Self.midnight), time: "3:05 PM")
        #expect(plain == "Person detected, Porch, 3:05 PM, Delivered")
        let opened = ActivityFeed.spoken(
            record(at: Self.midnight, source: .cloudKitSilentPush, status: .tagMuted, tappedAt: Self.midnight), time: "3:05 PM")
        #expect(opened == "Person detected, Porch, 3:05 PM, Event type muted in Settings, Your Always-on Mac, Opened from notification")
        let described = ActivityFeed.spoken(record(at: Self.midnight), description: "Person walking on path", time: "3:05 PM")
        #expect(described == "Person detected, Porch, AI description, Person walking on path, 3:05 PM, Delivered")
    }

    @Test("a row says now until the clock moves on, then the time of day")
    func time() {
        let alert = record(at: Self.midnight.addingTimeInterval(50))
        #expect(ActivityFeed.time(of: alert, now: Self.midnight.addingTimeInterval(59)) == "now")
        #expect(ActivityFeed.time(of: alert, now: Self.midnight.addingTimeInterval(60))
            == alert.timestamp.formatted(date: .omitted, time: .shortened))
    }
}
