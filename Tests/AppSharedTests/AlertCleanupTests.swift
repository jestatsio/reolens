import CloudKit
import Foundation
import Synchronization
import Testing
@testable import AppShared

@Suite("Deleting old alerts from iCloud")
struct AlertCleanupTests {
    static let camera = UUID()
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let old = now.addingTimeInterval(-30 * 86_400 - 1)

    static func record(
        _ name: String, type: String = "MotionEvent", camera: UUID? = camera, time: Date? = old, created: Date? = old
    ) -> AlertCleanup.Candidate {
        AlertCleanup.Candidate(id: CKRecord.ID(recordName: name), type: type, cameraID: camera, time: time, created: created)
    }

    @Test("only this setup's alerts, and only after 30 days by both clocks", arguments: [
        (record("old"), true),
        (record("exactly 30 days", time: now.addingTimeInterval(-30 * 86_400), created: now.addingTimeInterval(-30 * 86_400)), false),
        (record("new", time: now, created: now), false),
        (record("old event that reached iCloud today", created: now), false),
        (record("new event with an old server date", time: now), false),
        (record("not saved by iCloud yet", created: nil), false),
        (record("no time", time: nil), false),
        (record("no camera", camera: nil), false),
        (record("a camera this Mac doesn't have", camera: UUID()), false),
        (record("a password", type: "CameraCredential"), false),
        (record("a hub's status", type: "HubStatus"), false),
        (record("another type", type: "Users"), false),
    ])
    func mayDelete(record: AlertCleanup.Candidate, expected: Bool) {
        #expect(AlertCleanup.mayDelete(record, cameras: [Self.camera], now: Self.now) == expected)
    }

    /// Runs against a fake iCloud that hands over everything it holds, whatever it is asked for.
    func run(
        _ pages: [[AlertCleanup.Candidate]], deviceTime: Date = now, cameras: Set<UUID> = [camera], fails: Bool = false
    ) async throws -> [[String]] {
        let deleted = Mutex<[[String]]>([])
        do {
            try await AlertCleanup.run(cameras: cameras, deviceTime: deviceTime, serverTime: Self.now) { before, page in
                #expect(before == min(deviceTime, Self.now).addingTimeInterval(-30 * 86_400))
                for held in pages { try await page(held) }
            } delete: { ids in
                deleted.withLock { $0.append(ids.map(\.recordName)) }
                if fails { throw CKError(.networkFailure) }
            }
        } catch is CKError where fails {}
        return deleted.withLock { $0 }
    }

    @Test("everything else that comes back is left alone")
    func leavesTheRest() async throws {
        let held = [Self.record("old"), Self.record("new", time: Self.now, created: Self.now), Self.record("password", type: "CameraCredential")]
        #expect(try await run([held, [Self.record("older")]]) == [["old"], ["older"]])
        #expect(try await run([held], cameras: []) == [])
    }

    @Test("a Mac whose clock is a year ahead deletes nothing early")
    func wrongClock() async throws {
        let recent = Self.now.addingTimeInterval(-86_400)
        #expect(try await run([[Self.record("yesterday", time: recent, created: recent)]], deviceTime: Self.now.addingTimeInterval(365 * 86_400)) == [])
    }

    @Test("a Mac whose clock is a year behind deletes nothing until it is set right")
    func clockBehind() async throws {
        #expect(try await run([[Self.record("old")]], deviceTime: Self.now.addingTimeInterval(-365 * 86_400)) == [])
    }

    @Test("many records go in batches, and an error stops the run")
    func batches() async throws {
        let held = (0..<450).map { Self.record("\($0)") }
        #expect(try await run([held]).map(\.count) == [200, 200, 50])
        #expect(try await run([held, held], fails: true).count == 1)
    }

    /// Like iCloud's own cursor, which counts from the top of a fresh search.
    @Test("nothing is skipped, although iCloud's next page moves when records are deleted")
    func readsBeforeDeleting() async throws {
        let names = (0..<10).map { "\($0)" }
        let held = Mutex(names)
        try await AlertCleanup.run(cameras: [Self.camera], deviceTime: Self.now, serverTime: Self.now) { _, page in
            var offset = 0
            while true {
                let next = held.withLock { Array($0.dropFirst(offset).prefix(3)) }
                if next.isEmpty { return }
                try await page(next.map { Self.record($0) })
                offset += 3
            }
        } delete: { ids in
            held.withLock { held in held.removeAll { name in ids.contains { $0.recordName == name } } }
        }
        #expect(held.withLock { $0 } == [])
    }

    @Test("if reading breaks off, nothing is deleted")
    func readingFails() async {
        let deletions = Mutex(0)
        await #expect(throws: CKError.self) {
            try await AlertCleanup.run(cameras: [Self.camera], deviceTime: Self.now, serverTime: Self.now) { _, page in
                try await page([Self.record("old")])
                throw CKError(.networkFailure)
            } delete: { _ in
                deletions.withLock { $0 += 1 }
            }
        }
        #expect(deletions.withLock { $0 } == 0)
    }

    @Test("an alert's own camera and time are read, and without iCloud's date it stays")
    func readsRecord() {
        let event = MotionEvent(cameraID: Self.camera, channel: 0, detection: "people", timestamp: Self.old)
        for record in [
            CloudKitMotionEventPublisher.makeDedupedRecord(for: event),
            CloudKitMotionEventPublisher.makeBurstRecord(for: event, suppressed: 3),
        ] {
            let candidate = AlertCleanup.Candidate(record)
            #expect(candidate == AlertCleanup.Candidate(
                id: record.recordID, type: "MotionEvent", cameraID: Self.camera, time: Self.old, created: nil
            ))
            #expect(!AlertCleanup.mayDelete(candidate, cameras: [Self.camera], now: Self.now))
        }
    }
}

@MainActor
@Suite("When old alerts are deleted")
final class AlertCleanupScheduleTests {
    let now = AlertCleanupTests.now
    let cameras: Set<UUID> = [UUID()]
    // A path as the suite name keeps the settings file out of ~/Library/Preferences.
    let suite = FileManager.default.temporaryDirectory.appending(path: "cleanup-\(UUID().uuidString)").path
    let defaults: UserDefaults

    /// The always-on Mac, sending alerts, still signed in to the iCloud account it started with.
    init() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "com.reolens.runAsHub")
        defaults.set(true, forKey: "com.reolens.cloudKitRelay.publisherEnabled")
        CloudKitAccountIdentityGuard.enroll(hash: "account", defaults: defaults)
    }

    deinit {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(atPath: suite + ".plist")
    }

    /// Whether a heartbeat iCloud saved this long after `now` starts a cleanup.
    func starts(
        after: TimeInterval = 0, cameras: Set<UUID>? = nil, account: String? = "account",
        clockAhead: TimeInterval = 0, fails: Bool = false
    ) async -> Bool {
        let cameras = cameras ?? self.cameras
        let serverTime = now.addingTimeInterval(after)
        let deviceTime = serverTime.addingTimeInterval(clockAhead)
        var started = false
        await AlertCleanup.runIfDue(
            cameras: cameras, serverTime: serverTime, deviceTime: deviceTime, defaults: defaults, account: account
        ) {
            #expect($0 == cameras)
            #expect($1 == deviceTime)
            #expect($2 == serverTime)
            // Before it starts, so a crash halfway doesn't repeat it all day.
            #expect(defaults.object(forKey: "com.reolens.alertCleanup.lastRun") != nil)
            started = true
            if fails { throw CKError(.networkFailure) }
        }
        return started
    }

    @Test("once a day, also after an error, and whatever this Mac's clock says")
    func onceADay() async {
        #expect(await starts(clockAhead: 365 * 86_400, fails: true))
        #expect(await starts(after: 300) == false)
        #expect(await starts(after: 86_399) == false)
        #expect(await starts(after: 86_400))
        #expect(await starts(after: 86_700) == false)
    }

    @Test("not while the camera list is empty, which doesn't use up the day")
    func noCameras() async {
        #expect(await starts(cameras: []) == false)
        #expect(await starts())
    }

    @Test("only on the always-on Mac, and only while it sends alerts", arguments: [
        "com.reolens.runAsHub", "com.reolens.cloudKitRelay.publisherEnabled",
    ])
    func turnedOff(key: String) async {
        defaults.set(false, forKey: key)
        #expect(await starts() == false)
        defaults.set(true, forKey: key)
        #expect(await starts())
    }

    @Test("only in the iCloud account this Mac has been sending alerts to")
    func otherAccount() async {
        #expect(await starts(account: "another account") == false)
        #expect(await starts(account: nil) == false)
        CloudKitAccountIdentityGuard.reset(defaults: defaults)
        #expect(await starts() == false)
        CloudKitAccountIdentityGuard.enroll(hash: "account", defaults: defaults)
        #expect(await starts())
    }
}
