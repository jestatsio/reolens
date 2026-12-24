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
        (record("old event that reached iCloud 29 days ago", created: now.addingTimeInterval(-29 * 86_400)), false),
        (record("event of 29 days ago with an old server date", time: now.addingTimeInterval(-29 * 86_400)), false),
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
        _ pages: [[AlertCleanup.Candidate]], cameras: Set<UUID> = [camera], fails: Bool = false
    ) async throws -> [[String]] {
        let deleted = Mutex<[[String]]>([])
        do {
            try await AlertCleanup.run(cameras: cameras, now: Self.now, isAllowed: { true }) { before, page in
                #expect(before == Self.now.addingTimeInterval(-30 * 86_400))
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
        try await AlertCleanup.run(cameras: [Self.camera], now: Self.now, isAllowed: { true }) { _, page in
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

    @Test("if reading breaks off, what was read still goes, and the error stops the run")
    func readingFails() async {
        let deleted = Mutex<[String]>([])
        await #expect(throws: CKError(.networkFailure)) {
            try await AlertCleanup.run(cameras: [Self.camera], now: Self.now, isAllowed: { true }) { _, page in
                try await page([Self.record("old"), Self.record("new", time: Self.now, created: Self.now)])
                throw CKError(.networkFailure)
            } delete: { ids in
                deleted.withLock { $0 += ids.map(\.recordName) }
            }
        }
        #expect(deleted.withLock { $0 } == ["old"])
    }

    @Test("one refused record doesn't stop the run, but a batch refused as a whole does")
    func refusals() throws {
        func check(_ codes: [CKError.Code?]) throws {
            let results = codes.enumerated().map { index, code in
                (CKRecord.ID(recordName: "\(index)"), code.map { Result<Void, any Error>.failure(CKError($0)) } ?? .success(()))
            }
            try AlertCleanup.check(Dictionary(uniqueKeysWithValues: results))
        }
        try check([nil, .requestRateLimited])
        #expect(throws: CKError(.requestRateLimited)) { try check([.requestRateLimited, .requestRateLimited]) }
        // Already gone, for example because another Mac deleted it.
        try check([.unknownItem, .unknownItem])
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

    var account: String? = "account"

    /// The "now" that a heartbeat iCloud saved this long after `now` starts a cleanup with, or nil if it starts none.
    func start(
        after: TimeInterval = 0, cameras: Set<UUID>? = nil, clockAhead: TimeInterval = 0, fails: Bool = false
    ) async -> Date? {
        let cameras = cameras ?? self.cameras
        let serverTime = now.addingTimeInterval(after)
        var started: Date?
        await AlertCleanup.runIfDue(
            cameras: cameras, serverTime: serverTime, deviceTime: serverTime.addingTimeInterval(clockAhead),
            defaults: defaults, account: { self.account }
        ) { handedOver, now, _ in
            #expect(handedOver == cameras)
            // Before it starts, so a crash halfway doesn't repeat it all day.
            #expect(defaults.object(forKey: "com.reolens.alertCleanup.lastRun") != nil)
            started = now
            if fails { throw CKError(.networkFailure) }
        }
        return started
    }

    /// Turns off one of the things a cleanup needs, by its settings key or "account".
    func change(_ what: String) {
        if what == "account" { account = "another account" } else { defaults.set(false, forKey: what) }
    }

    @Test("a Mac whose clock is a year ahead or behind deletes nothing early: the earlier clock counts")
    func wrongClock() async {
        #expect(await start(clockAhead: 365 * 86_400) == now)
        #expect(await start(after: 86_400, clockAhead: -365 * 86_400) == now.addingTimeInterval(-364 * 86_400))
    }

    @Test("once a day, also after an error, and whatever this Mac's clock says")
    func onceADay() async {
        #expect(await start(clockAhead: 365 * 86_400, fails: true) != nil)
        #expect(await start(after: 300) == nil)
        #expect(await start(after: 86_399) == nil)
        #expect(await start(after: 86_400) != nil)
        #expect(await start(after: 86_700) == nil)
    }

    @Test("not while the camera list is empty, which doesn't use up the day")
    func noCameras() async {
        #expect(await start(cameras: []) == nil)
        #expect(await start() != nil)
    }

    @Test("only on the always-on Mac, and only while it sends alerts", arguments: [
        "com.reolens.runAsHub", "com.reolens.cloudKitRelay.publisherEnabled",
    ])
    func turnedOff(key: String) async {
        change(key)
        #expect(await start() == nil)
        defaults.set(true, forKey: key)
        #expect(await start() != nil)
    }

    @Test("only in the iCloud account this Mac sends alerts to")
    func otherAccount() async {
        for other in ["another account", nil] {
            account = other
            #expect(await start() == nil)
        }
        account = "account"
        CloudKitAccountIdentityGuard.reset(defaults: defaults)
        #expect(await start() == nil)
        CloudKitAccountIdentityGuard.enroll(hash: "account", defaults: defaults)
        #expect(await start() != nil)
    }

    @Test("it asks again before every batch, so what is left stays when something changes halfway", arguments: [
        "com.reolens.runAsHub", "com.reolens.cloudKitRelay.publisherEnabled", "account",
    ])
    func changesHalfway(what: String) async {
        let batches = Mutex(0), camera = cameras.first!
        await AlertCleanup.runIfDue(
            cameras: cameras, serverTime: now, deviceTime: now, defaults: defaults, account: { self.account }
        ) { cameras, now, isAllowed in
            try await AlertCleanup.run(cameras: cameras, now: now, isAllowed: isAllowed) { _, page in
                try await page((0..<450).map { AlertCleanupTests.record("\($0)", camera: camera) })
            } delete: { _ in
                batches.withLock { $0 += 1 }
                await self.change(what)
            }
        }
        #expect(batches.withLock { $0 } == 1)
    }

    @Test("after a heartbeat, with iCloud's date of it, and not at all if iCloud didn't save it")
    func afterHeartbeat() async {
        var calls: [Date] = [], written = false
        for saved in [now, nil] {
            await HubHeartbeatWriter.beat {
                written = true
                return saved
            } cameras: {
                // The list as it is once iCloud has answered.
                #expect(written)
                return self.cameras
            } clean: {
                #expect($0 == self.cameras)
                calls.append($1)
            }
        }
        #expect(calls == [now])
    }
}
