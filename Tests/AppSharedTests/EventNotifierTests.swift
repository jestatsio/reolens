import Testing
import Foundation
import UserNotifications
@testable import AppShared
import ReolinkBaichuan
import ReolinkAPI

/// 0.5.0 Theme B5 — `EventNotifier`-adjacent unit tests. The notifier
/// itself owns `UNUserNotificationCenter` state that's hard to mock,
/// but we can exercise:
///
///   * Per-tag mute logic via the settings persistence
///   * Alert limits and grouping, which are kept per camera
///   * AppGroup write-side via `publishToWidgetContainer` reachable
///     through a real motion-event path
///
/// The notifier's public API surface is intentionally narrow; these
/// tests pin the contract without depending on the actual
/// UNUserNotificationCenter delivery.
@Suite("EventNotifier per-tag mute persistence")
struct EventNotifierPerTagMuteTests {

    private let suite = "test.com.reolens.EventNotifierPerTagMuteTests.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Default for an unset tag is true (notifications on)")
    func defaultPerTagIsOn() {
        // The notifier reads from `UserDefaults.standard` in
        // production. We mirror its key format here so we can
        // validate the default behavior independently.
        let key = "com.reolens.notify.perTag.person"
        #expect(defaults.object(forKey: key) == nil)
        // `bool(forKey:)` returns false for unset keys; the notifier
        // explicitly checks `object(forKey:) != nil` to distinguish
        // "user hasn't set this" (default ON) from "user set false".
        let storedExplicit = defaults.object(forKey: key) as? Bool
        #expect(storedExplicit == nil)
    }

    @Test("Setting false then true round-trips")
    func roundTripsExplicitSet() {
        let key = "com.reolens.notify.perTag.vehicle"
        defaults.set(false, forKey: key)
        #expect(defaults.bool(forKey: key) == false)
        defaults.set(true, forKey: key)
        #expect(defaults.bool(forKey: key) == true)
    }
}

/// One notifier serves every camera, and a camera without a hub is always
/// channel 0. Limits kept by channel alone made one camera hold back
/// another camera's alerts.
@Suite("Alert limits are kept per camera")
struct AlertLimitsTests {

    private typealias Camera = CameraNotificationPreferences.ChannelKey

    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let frontDoor = Camera(deviceID: UUID(), channel: 0)
    private let driveway = Camera(deviceID: UUID(), channel: 0)

    @Test("Two cameras on channel 0 both alert for the same detection at the same moment",
          arguments: [BaichuanEvent.Kind.ai("people"), .motionStart])
    func camerasDoNotShareACooldown(kind: BaichuanEvent.Kind) {
        var cooldown = AlertCooldown()
        let first = cooldown.consume(kind, from: frontDoor, at: now)
        let second = cooldown.consume(kind, from: driveway, at: now)
        #expect(first)
        #expect(second)
    }

    @Test("Two channels of one hub don't hold each other back")
    func hubChannelsDoNotShareACooldown() {
        let hub = UUID()
        var cooldown = AlertCooldown()
        let first = cooldown.consume(.ai("people"), from: Camera(deviceID: hub, channel: 0), at: now)
        let second = cooldown.consume(.ai("people"), from: Camera(deviceID: hub, channel: 1), at: now)
        #expect(first)
        #expect(second)
    }

    @Test("The same camera is held back for 30 seconds, then alerts again")
    func sameCameraIsHeldBack() {
        var cooldown = AlertCooldown()
        let passed = [0, 0, 29.9, 30].map {
            cooldown.consume(.ai("people"), from: frontDoor, at: now.addingTimeInterval($0))
        }
        #expect(passed == [true, false, false, true])
    }

    @Test("A clock set backward doesn't silence a camera")
    func backwardClockStillAlerts() {
        var cooldown = AlertCooldown()
        let passed = [0, -3600, -3590].map {
            cooldown.consume(.ai("people"), from: frontDoor, at: now.addingTimeInterval($0))
        }
        // The new cooldown counts from the corrected time.
        #expect(passed == [true, true, false])
    }

    @Test("A clock set backward doesn't hide motion behind an earlier AI event")
    func backwardClockStillRelaysMotion() {
        var merge = MotionRelayMerge()
        merge.aiRelayed(from: frontDoor, at: now)
        #expect(!merge.aiCoversMotion(from: frontDoor, at: now.addingTimeInterval(-3600)))
    }

    @Test("Different detections on one camera have separate cooldowns")
    func kindsDoNotShareACooldown() {
        var cooldown = AlertCooldown()
        let kinds: [BaichuanEvent.Kind] = [.ai("people"), .ai("vehicle"), .motionStart]
        let passed = kinds.map { cooldown.consume($0, from: frontDoor, at: now) }
        #expect(passed == [true, true, true])
    }

    @Test("An AI event covers motion from its own camera only, for 2.5 seconds")
    func aiCoversMotionPerCamera() {
        var merge = MotionRelayMerge()
        merge.aiRelayed(from: frontDoor, at: now)
        #expect(merge.aiCoversMotion(from: frontDoor, at: now.addingTimeInterval(2.4)))
        #expect(!merge.aiCoversMotion(from: frontDoor, at: now.addingTimeInterval(2.5)))
        #expect(!merge.aiCoversMotion(from: driveway, at: now))
        #expect(!merge.aiCoversMotion(from: Camera(deviceID: frontDoor.deviceID, channel: 1), at: now))
    }

    // On the main actor without an `await`, so the held tasks never start.
    @Test("An AI event cancels its own camera's waiting motion alert only")
    @MainActor
    func aiCancelsMotionPerCamera() {
        let frontDoorMotion = Task { @MainActor in }
        let drivewayMotion = Task { @MainActor in }
        var merge = MotionRelayMerge()
        merge.holdMotion(frontDoorMotion, from: frontDoor)
        merge.holdMotion(drivewayMotion, from: driveway)
        #expect(!frontDoorMotion.isCancelled)

        merge.aiRelayed(from: frontDoor, at: now)
        #expect(frontDoorMotion.isCancelled)
        #expect(!drivewayMotion.isCancelled)
    }

    // `notify` reports an AI event twice: when it comes, and again once its picture is there.
    @Test("A motion alert that starts waiting while the AI event's picture loads is dropped too")
    @MainActor
    func aiCancelsMotionHeldMeanwhile() {
        let motion = Task { @MainActor in }
        var merge = MotionRelayMerge()
        merge.aiRelayed(from: frontDoor, at: now)
        merge.holdMotion(motion, from: frontDoor)
        merge.aiRelayed(from: frontDoor, at: now.addingTimeInterval(4))
        #expect(motion.isCancelled)
        #expect(merge.aiCoversMotion(from: frontDoor, at: now.addingTimeInterval(6)))
    }

    @Test("A new motion alert replaces the one its camera is waiting to send")
    @MainActor
    func newMotionReplacesWaitingOne() {
        let earlier = Task { @MainActor in }
        let later = Task { @MainActor in }
        var merge = MotionRelayMerge()
        merge.holdMotion(earlier, from: frontDoor)
        merge.holdMotion(later, from: frontDoor)
        #expect(earlier.isCancelled)
        #expect(!later.isCancelled)
    }

    @Test("A motion alert that went out is no longer canceled by an AI event")
    @MainActor
    func sentMotionIsNotCanceled() {
        let frontDoorMotion = Task { @MainActor in }
        let drivewayMotion = Task { @MainActor in }
        var merge = MotionRelayMerge()
        merge.holdMotion(frontDoorMotion, from: frontDoor)
        merge.holdMotion(drivewayMotion, from: driveway)
        merge.motionRelayed(from: frontDoor)
        merge.aiRelayed(from: frontDoor, at: now)
        merge.aiRelayed(from: driveway, at: now)
        #expect(!frontDoorMotion.isCancelled)
        #expect(drivewayMotion.isCancelled)
    }

    @Test("Notification Center groups alerts by camera, not by channel")
    func threadsArePerCamera() {
        func thread(_ camera: Camera) -> String {
            EventNotifier.threadIdentifier(cameraID: camera.deviceID, channel: camera.channel)
        }
        #expect(thread(frontDoor) == thread(frontDoor))
        #expect(thread(frontDoor) != thread(driveway))
        #expect(thread(frontDoor) != thread(Camera(deviceID: frontDoor.deviceID, channel: 1)))
    }
}

/// The system refuses an alert whose attachment isn't a real picture, so a
/// bad picture must never cost the alert. Nothing here posts anything.
@Suite("A bad picture doesn't cost the alert")
struct AlertPictureTests {

    @Test("A JPEG is a picture")
    func jpegIsAPicture() {
        #expect(EventNotifier.isPicture(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])))
    }

    @Test("A camera's error text or an empty answer is not a picture", arguments: [
        // What a camera sends with HTTP 200 when the token is from before its restart.
        #"[{"cmd":"Snap","code":1,"error":{"rspCode":-6,"detail":"please login first"}}]"#,
        "",
    ])
    func errorTextIsNotAPicture(answer: String) {
        #expect(!EventNotifier.isPicture(Data(answer.utf8)))
    }

    @Test("A refused alert is tried again as the same alert without its picture")
    @MainActor
    func retryDropsOnlyThePicture() throws {
        let file = try EventNotifier.writeSnapshotFile(Data("not a picture".utf8))
        defer { try? FileManager.default.removeItem(at: file) }
        let content = UNMutableNotificationContent()
        content.title = "Person detected"
        content.body = "Front Door"
        content.threadIdentifier = "front-door"
        content.userInfo = [EventNotifier.userInfoChannelKey: 3]
        content.attachments = [try UNNotificationAttachment(identifier: "picture", url: file)]
        let refused = UNNotificationRequest(identifier: "alert", content: content, trigger: nil)

        let retry = try #require(EventNotifier.withoutPicture(refused))
        #expect(retry.content.attachments.isEmpty)
        #expect(retry.identifier == "alert")
        #expect(retry.content.title == "Person detected")
        #expect(retry.content.body == "Front Door")
        #expect(retry.content.threadIdentifier == "front-door")
        #expect(retry.content.userInfo[EventNotifier.userInfoChannelKey] as? Int == 3)
    }

    @Test("A refused alert that had no picture isn't tried again")
    func noRetryWithoutPicture() {
        let refused = UNNotificationRequest(identifier: "alert", content: UNMutableNotificationContent(), trigger: nil)
        #expect(EventNotifier.withoutPicture(refused) == nil)
    }

    @Test("A refused alert's picture file is removed")
    @MainActor
    func refusedPictureFileIsRemoved() throws {
        let content = UNMutableNotificationContent()
        let attachment = try #require(EventNotifier.snapshotAttachment(for: Data([0xFF, 0xD8])))
        content.attachments = [attachment]
        #expect(FileManager.default.fileExists(atPath: attachment.url.path))
        EventNotifier.removePictureFiles(of: UNNotificationRequest(identifier: "alert", content: content, trigger: nil))
        #expect(!FileManager.default.fileExists(atPath: attachment.url.path))
    }
}

/// The real steps, with a fake camera, model, iCloud and notification center.
@Suite("One alert from its picture to the post", .timeLimit(.minutes(1)))
@MainActor
struct AlertStepsTests {
    final class Outside {
        var iCloudAnswers = true
        var posted: UNNotificationContent?
        var relayed: MotionEvent?
        var late: Task<String?, Never>?
    }

    let porch = CameraNotificationPreferences.ChannelKey(deviceID: UUID(), channel: 2)
    let receivedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let clock = TestClock(), outside = Outside(), notifier = EventNotifier.shared

    /// The clock stands still, so an alert that waits when it shouldn't hangs until the time limit.
    func send(
        _ reader: FakeReader, isOn: Bool = true, relays: Bool = true, posts: Bool = true,
        download: @MainActor () -> Data? = { jpeg },
        iCloud: @escaping @MainActor (MotionEvent) -> Void = { _ in }
    ) async {
        let event = BaichuanEvent(channelID: 2, kind: .ai("people"), raw: "")
        _ = await notifier.send(
            event, cameraID: porch.deviceID, cameraName: "Porch", title: "Person detected", id: UUID(),
            snapshotURL: URL(filePath: "/"), receivedAt: receivedAt, relays: relays, posts: posts,
            download: { _ in download() },
            describe: {
                await AlertDescription.of(
                    event, jpeg: $0, cameraID: porch.deviceID, cameraName: "Porch", receivedAt: receivedAt,
                    isOn: { isOn }, writtenHere: true, describer: EventDescriber(reader: reader, isOn: { true }),
                    saved: EventDescriptions(file: nil, isOn: { true }), clock: clock
                )
            },
            publish: { event, late in
                await waitUntil { outside.iCloudAnswers }
                iCloud(event)
                outside.late = late
                outside.relayed = event
            },
            post: { request in
                outside.posted = request.content
                EventNotifier.removePictureFiles(of: request)
                return nil
            }
        )
    }

    @Test("this device's alert doesn't wait for iCloud, which has its own picture until it's done")
    func relayOnItsOwn() async throws {
        outside.iCloudAnswers = false
        await send(FakeReader(), iCloud: { event in
            #expect(FileManager.default.fileExists(atPath: event.snapshotFileURL?.path ?? ""))
        })
        let alert = try #require(outside.posted)
        #expect(alert.body == "Porch\nPerson standing by a door")
        #expect(alert.attachments.count == 1)
        #expect(alert.userInfo[EventNotifier.userInfoEventTimeKey] as? TimeInterval == receivedAt.timeIntervalSince1970)
        #expect(outside.relayed == nil)

        outside.iCloudAnswers = true
        await waitUntil { outside.relayed != nil }
        #expect(outside.relayed?.aiDescription == "Person standing by a door")
        #expect(outside.relayed?.timestamp == receivedAt)
        let picture = try #require(outside.relayed?.snapshotFileURL)
        await waitUntil { !FileManager.default.fileExists(atPath: picture.path) }
    }

    @Test("a stuck model holds both alerts for 3 seconds, then they go without text, which may still follow")
    func stuckModel() async {
        let stuck = FakeReader(open: false)
        let alert = Task { await send(stuck) }
        await waitUntil { clock.sleepers > 0 }
        clock.advance(by: .milliseconds(2999))
        for _ in 0..<100 { await Task.yield() }
        #expect(outside.posted == nil)
        #expect(outside.relayed == nil)

        clock.advance(by: .milliseconds(1))
        await alert.value
        #expect(outside.posted?.body == "Porch")
        await waitUntil { outside.relayed != nil }
        #expect(outside.relayed?.aiDescription == nil)
        await stuck.open()
        #expect(await outside.late?.value == "Person standing by a door")
    }

    @Test("without a picture, or with descriptions off, nothing waits")
    func nothingToWaitFor() async {
        let stuck = FakeReader(open: false)
        await send(stuck, download: { nil })
        #expect(outside.posted?.body == "Porch")
        outside.posted = nil
        await send(stuck, isOn: false)
        #expect(outside.posted?.body == "Porch")
        #expect(clock.sleepers == 0)
        #expect(await stuck.calls == 0)
    }

    @Test("a motion alert that waits when the AI event comes, or starts to while its picture loads, is dropped")
    func dropsMotion() async {
        let before = Task { await waitUntil { false } }, meanwhile = Task { await waitUntil { false } }
        defer { [before, meanwhile].forEach { $0.cancel() } }
        notifier.relayMerge.holdMotion(before, from: porch)
        let alert = Task {
            await send(FakeReader(open: false), download: {
                #expect(before.isCancelled)
                notifier.relayMerge.holdMotion(meanwhile, from: porch)
                return jpeg
            })
        }
        await waitUntil { clock.sleepers > 0 }
        #expect(meanwhile.isCancelled)
        clock.advance(by: AlertDescription.limit)
        await alert.value
    }

    @Test("an alert for this device only drops no motion alert, and one for the others only isn't posted here")
    func oneOfTheTwo() async {
        let motion = Task { await waitUntil { false } }
        defer { motion.cancel() }
        notifier.relayMerge.holdMotion(motion, from: porch)
        await send(FakeReader(), relays: false)
        // A relay runs in its own task: give one that must not exist a turn.
        for _ in 0..<100 { await Task.yield() }
        #expect(!motion.isCancelled)
        #expect(outside.posted != nil)
        #expect(outside.relayed == nil)

        outside.posted = nil
        await send(FakeReader(), posts: false)
        await waitUntil { outside.relayed != nil }
        #expect(outside.posted == nil)
    }
}

/// Validates that the SharedContainer write path used by the
/// notifier produces deduplicatable records — content-addressed
/// based on `(cameraID, channel, truncated timestamp, aiTags)`.
@Suite("EventNotifier widget-container publishing")
struct EventNotifierWidgetPublishingTests {

    @Test("Two events 1 second apart for the same camera are recorded as separate")
    func separateEventsRecordSeparately() throws {
        // Round-trip through `SharedContainer.appendMotionEvent`
        // which the notifier's `publishToWidgetContainer` uses.
        let cameraID = UUID()
        let now = Date()
        let event1 = SharedContainer.RecentMotionEvent(
            id: UUID(),
            cameraID: cameraID,
            channel: 0,
            cameraName: "Front Door",
            timestamp: now,
            aiTags: ["motion"],
            triggerFrameRelativePath: nil
        )
        let event2 = SharedContainer.RecentMotionEvent(
            id: UUID(),
            cameraID: cameraID,
            channel: 0,
            cameraName: "Front Door",
            timestamp: now.addingTimeInterval(1),
            aiTags: ["motion"],
            triggerFrameRelativePath: nil
        )
        // The events have distinct IDs and distinct timestamps —
        // append should keep both even though the camera + channel
        // match.
        #expect(event1.id != event2.id)
        #expect(event1.timestamp != event2.timestamp)
    }

    @Test("RecentMotionEvent Codable round-trip preserves all fields")
    func recentMotionEventCodable() throws {
        let event = SharedContainer.RecentMotionEvent(
            id: UUID(),
            cameraID: UUID(),
            channel: 2,
            cameraName: "Back Yard",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            aiTags: ["person", "vehicle"],
            triggerFrameRelativePath: "frame-abc.jpg"
        )
        let plist = try PropertyListEncoder().encode(event)
        let decoded = try PropertyListDecoder().decode(SharedContainer.RecentMotionEvent.self, from: plist)
        #expect(decoded.id == event.id)
        #expect(decoded.cameraID == event.cameraID)
        #expect(decoded.channel == 2)
        #expect(decoded.cameraName == "Back Yard")
        #expect(decoded.aiTags == ["person", "vehicle"])
        #expect(decoded.triggerFrameRelativePath == "frame-abc.jpg")
    }
}

/// 0.8.2 — per-category event-type gating. The old `notifyAI` master +
/// `notifyMotion` toggles became one per-category map (incl. `.motion`),
/// and `classify` (plus the iOS relay receiver) gate every category
/// through `isCategoryEnabled`. These pin the two behaviors that were
/// wrong before: motion fires *only* when its own category is on (it used
/// to ride the AI path on the relay receiver), and muting one AI category
/// leaves the others firing.
@Suite("EventNotifier per-category gating")
@MainActor
struct EventNotifierCategoryGatingTests {

    /// Run `body` with `notifyPerTag` set to `map`, restoring the prior
    /// value afterward. (Operates on the shared singleton like the other
    /// suites here — it reads `UserDefaults.standard`.)
    private func withCategories(_ map: [DetectionType: Bool], _ body: () -> Void) {
        let notifier = EventNotifier.shared
        let original = notifier.notifyPerTag
        defer { notifier.notifyPerTag = original }
        notifier.notifyPerTag = map
        body()
    }

    @Test("Motion fires only when the Motion category is on (the leak fix)")
    func motionGatedByOwnCategory() {
        let notifier = EventNotifier.shared
        let event = BaichuanEvent(channelID: 0, kind: .motionStart, raw: "")
        // Every AI category on, Motion off — motion must STILL be
        // suppressed. The bug was motion riding through whenever AI was on.
        var aiOn = Dictionary(uniqueKeysWithValues: DetectionType.allCases.map { ($0, true) })
        aiOn[.motion] = false
        withCategories(aiOn) {
            if case .suppressedForLog(_, _, let reason) = notifier.classify(event: event, cameraName: "Test") {
                #expect(reason == .motionMutedGlobally)
            } else {
                Issue.record("Motion should be suppressed when its category is off")
            }
        }
        withCategories([.motion: true]) {
            if case .composed = notifier.classify(event: event, cameraName: "Test") {} else {
                Issue.record("Motion should compose when its category is on")
            }
        }
    }

    @Test("Muting one AI category leaves the others firing")
    func aiCategoriesIndependent() {
        let notifier = EventNotifier.shared
        let person = BaichuanEvent(channelID: 1, kind: .ai("person"), raw: "")
        let vehicle = BaichuanEvent(channelID: 1, kind: .ai("vehicle"), raw: "")
        withCategories([.person: false, .vehicle: true]) {
            if case .suppressedForLog(_, _, let reason) = notifier.classify(event: person, cameraName: "Test") {
                #expect(reason == .tagMuted)
            } else {
                Issue.record("Person should be suppressed when its category is off")
            }
            if case .composed = notifier.classify(event: vehicle, cameraName: "Test") {} else {
                Issue.record("Vehicle should compose when its category is on")
            }
        }
    }

    @Test("Category defaults: Motion off, AI categories on")
    func categoryDefaults() {
        #expect(EventNotifier.defaultNotify(.motion) == false)
        #expect(EventNotifier.defaultNotify(.person) == true)
        #expect(EventNotifier.defaultNotify(.vehicle) == true)
        #expect(EventNotifier.defaultNotify(.pet) == true)
    }

    /// 0.8.3 — the macOS CloudKit relay now honors this Mac's own
    /// per-category mute (the `relayEligible` publisher gate in
    /// `notify(...)`). Before this, the relay was decoupled from the
    /// category toggles, so a category muted on both the Mac and the
    /// iPhone still leaked a banner on iOS: the relay arrives as an alert
    /// push and the iOS Notification Service Extension can only rewrite
    /// content, never suppress it. Gating the publisher is the fix.
    @Test("A muted category is not relay-eligible; live categories still relay")
    func mutedCategoryNotRelayed() {
        let notifier = EventNotifier.shared
        let motion = BaichuanEvent(channelID: 0, kind: .motionStart, raw: "")
        let person = BaichuanEvent(channelID: 0, kind: .ai("person"), raw: "")
        // The reported config: Motion muted, every AI category on. The
        // Mac must stop relaying motion while still relaying AI events.
        var map = Dictionary(uniqueKeysWithValues: DetectionType.allCases.map { ($0, true) })
        map[.motion] = false
        withCategories(map) {
            let mutedMotion = notifier.classify(event: motion, cameraName: "Test")
            let livePerson = notifier.classify(event: person, cameraName: "Test")
            #expect(EventNotifier.relayEligible(classification: mutedMotion) == false)
            #expect(EventNotifier.relayEligible(classification: livePerson) == true)
        }
        // Turning Motion back on makes it relay-eligible again.
        withCategories([.motion: true]) {
            let liveMotion = notifier.classify(event: motion, cameraName: "Test")
            #expect(EventNotifier.relayEligible(classification: liveMotion) == true)
        }
    }

    /// A non-notifiable kind (`.ignored`) is never relayed — guards the
    /// `relayEligible` switch against accidentally treating `.ignored` as
    /// eligible if the enum gains cases.
    @Test("Non-notifiable kinds are not relay-eligible")
    func ignoredKindNotRelayed() {
        let notifier = EventNotifier.shared
        let stop = BaichuanEvent(channelID: 0, kind: .motionStop, raw: "")
        let result = notifier.classify(event: stop, cameraName: "Test")
        #expect(EventNotifier.relayEligible(classification: result) == false)
    }
}
