import Testing
import Foundation
@testable import AppShared

final class FakeItems: KeychainItems {
    var local: [String: String] = [:]
    var synced: [String: String] = [:]
    var localDates: [String: Date] = [:]
    var syncedDates: [String: Date] = [:]
    var refuseWrites = false
    var refuseSyncedWrites = false
    /// The one account whose iCloud writes are refused.
    var refusedSyncedAccount: String?
    /// Accounts the Keychain can't answer for right now.
    var locked: Set<String> = []
    private(set) var reads = 0
    func read(account: String, synced s: Bool) -> String? {
        reads += 1
        return s ? synced[account] : local[account]
    }
    func exists(account: String, synced s: Bool) -> Bool? {
        locked.contains(account) ? nil : (s ? synced : local)[account] != nil
    }
    func write(_ p: String, account: String, synced s: Bool) -> Bool {
        if refuseWrites || (s && (refuseSyncedWrites || account == refusedSyncedAccount)) { return false }
        if s { synced[account] = p } else { local[account] = p }
        return true
    }
    func delete(account: String, synced s: Bool) { if s { synced[account] = nil } else { local[account] = nil } }
    func modified(account: String, synced s: Bool) -> Date? { s ? syncedDates[account] : localDates[account] }
}

@Suite("Keychain sharing switch")
struct KeychainSyncTests {
    let id = UUID()
    private let items = FakeItems()
    var key: String { id.uuidString }
    static let earlier = Date(timeIntervalSince1970: 1_000)
    static let later = Date(timeIntervalSince1970: 2_000)

    /// Runs `body` with a throwaway place for the flag.
    private func withDefaults(_ body: (UserDefaults) -> Void) {
        body(MemoryDefaults())
    }

    @Test("Turning sharing off keeps the iCloud copy and saves one here")
    func offKeepsSynced() {
        items.synced[key] = "a"
        let r = Keychain.migrate(accounts: [id], toSync: false, items: items)
        #expect(items.synced[key] == "a")
        #expect(items.local[key] == "a")
        #expect(r == .init(migrated: 1, skipped: 0, failed: 0))
    }
    @Test("An edit after turning it off changes this device only")
    func editAfterOff() {
        items.synced[key] = "old"; items.local[key] = "old"
        #expect(Keychain.set(password: "new", for: id, synchronized: false, items: items))
        #expect(items.synced[key] == "old")
        #expect(Keychain.password(for: id, preferSynced: false, items: items) == "new")
    }
    @Test("Turning sharing on moves the password to iCloud")
    func onMoves() {
        items.local[key] = "a"
        _ = Keychain.migrate(accounts: [id], toSync: true, items: items)
        #expect(items.synced[key] == "a")
        #expect(items.local[key] == nil)
    }
    @Test("Turning sharing on keeps a newer iCloud password, without writing it", arguments: [false, true])
    func onKeepsNewerICloudCopy(refuseWrites: Bool) {
        items.local[key] = "mine"; items.localDates[key] = Self.earlier
        items.synced[key] = "theirs"; items.syncedDates[key] = Self.later
        items.refuseSyncedWrites = refuseWrites
        let r = Keychain.migrate(accounts: [id], toSync: true, items: items)
        #expect(items.synced[key] == "theirs")
        #expect(items.local[key] == nil)
        #expect(r == .init(migrated: 1, skipped: 0, failed: 0))
    }
    @Test("Turning sharing on keeps this device's password when it is newer")
    func onKeepsNewerLocalCopy() {
        items.local[key] = "mine"; items.localDates[key] = Self.later
        items.synced[key] = "theirs"; items.syncedDates[key] = Self.earlier
        let r = Keychain.migrate(accounts: [id], toSync: true, items: items)
        #expect(items.synced[key] == "mine")
        #expect(items.local[key] == nil)
        #expect(r == .init(migrated: 1, skipped: 0, failed: 0))
    }
    @Test("Turning sharing on keeps this device's password when the dates can't decide", arguments: [
        (earlier, earlier), (nil, later), (earlier, nil), (nil, nil)
    ] as [(Date?, Date?)])
    func onPrefersThisDeviceWithoutDates(localDate: Date?, syncedDate: Date?) {
        items.local[key] = "mine"; items.localDates[key] = localDate
        items.synced[key] = "theirs"; items.syncedDates[key] = syncedDate
        _ = Keychain.migrate(accounts: [id], toSync: true, items: items)
        #expect(items.synced[key] == "mine")
        #expect(items.local[key] == nil)
    }
    @Test("Turning sharing on doesn't rewrite an iCloud copy that already matches", arguments: ["a", nil])
    func onLeavesMatchingICloudCopy(local: String?) {
        // A rewrite would make an old password look new to other devices.
        items.local[key] = local; items.synced[key] = "a"; items.refuseSyncedWrites = true
        let r = Keychain.migrate(accounts: [id], toSync: true, items: items)
        #expect(items.synced[key] == "a")
        #expect(items.local[key] == nil)
        #expect(r == .init(migrated: 1, skipped: 0, failed: 0))
    }
    @Test("One refused camera keeps sharing off and every local password in place")
    func onIsAllOrNothing() {
        let refused = UUID()
        items.local[key] = "a"; items.local[refused.uuidString] = "b"
        items.refusedSyncedAccount = refused.uuidString
        withDefaults { defaults in
            let r = Keychain.setSharing(true, accounts: [id, refused], items: items, defaults: defaults)
            #expect(r == .init(migrated: 1, skipped: 0, failed: 1))
            #expect(items.local[key] == "a")
            #expect(items.local[refused.uuidString] == "b")
            #expect(!defaults.bool(forKey: Keychain.syncDefaultsKey))
        }
    }
    @Test("Sharing is on once iCloud accepted every password")
    func onSetsTheFlag() {
        items.local[key] = "a"
        withDefaults { defaults in
            Keychain.setSharing(true, accounts: [id], items: items, defaults: defaults)
            #expect(defaults.bool(forKey: Keychain.syncDefaultsKey))
            #expect(items.synced[key] == "a")
            #expect(items.local[key] == nil)
        }
    }
    @Test("Sharing always turns off and iCloud copies remain", arguments: [false, true])
    func offClearsTheFlag(refuseWrites: Bool) {
        items.synced[key] = "a"; items.refuseWrites = refuseWrites
        withDefaults { defaults in
            defaults.set(true, forKey: Keychain.syncDefaultsKey)
            let r = Keychain.setSharing(false, accounts: [id], items: items, defaults: defaults)
            #expect(r.failed == (refuseWrites ? 1 : 0))
            #expect(!defaults.bool(forKey: Keychain.syncDefaultsKey))
            #expect(items.synced[key] == "a")
            #expect(Keychain.password(for: id, preferSynced: false, items: items) == "a")
        }
    }
    @Test("A refused write loses nothing and is reported as failed")
    func refusedWrite() {
        items.local[key] = "a"; items.refuseWrites = true
        let r = Keychain.migrate(accounts: [id], toSync: true, items: items)
        #expect(items.local[key] == "a")
        #expect(r == .init(migrated: 0, skipped: 0, failed: 1))
    }
    @Test("A refused switch-on leaves both copies, and this device keeps its own")
    func refusedSwitchOnKeepsCurrent() {
        items.local[key] = "current"; items.localDates[key] = Self.later
        items.synced[key] = "stale"; items.syncedDates[key] = Self.earlier
        items.refuseSyncedWrites = true
        withDefaults { defaults in
            let r = Keychain.setSharing(true, accounts: [id, UUID()], items: items, defaults: defaults)
            #expect(r == .init(migrated: 0, skipped: 1, failed: 1))
            #expect(items.local[key] == "current")
            #expect(items.synced[key] == "stale")
            let sharing = defaults.bool(forKey: Keychain.syncDefaultsKey)
            #expect(Keychain.password(for: id, preferSynced: sharing, items: items) == "current")
        }
    }
    @Test("A read falls back to the other side", arguments: [true, false])
    func readFallsBack(preferSynced: Bool) {
        if preferSynced { items.local[key] = "a" } else { items.synced[key] = "a" }
        #expect(Keychain.password(for: id, preferSynced: preferSynced, items: items) == "a")
    }
    @Test("Removing a camera removes both copies")
    func removeDeletesBoth() {
        items.local[key] = "a"; items.synced[key] = "a"
        Keychain.deletePassword(for: id, items: items)
        #expect(items.local[key] == nil && items.synced[key] == nil)
    }
    @Test("A refused iCloud save falls back to this device when iCloud has no copy")
    func refusedSyncedSaveFallsBack() {
        items.refuseSyncedWrites = true
        #expect(Keychain.set(password: "new", for: id, preferSynced: true, items: items))
        #expect(items.local[key] == "new")
        #expect(items.synced[key] == nil)
    }
    @Test("A refused iCloud save fails when iCloud already has a copy")
    func refusedSyncedSaveWithCopyFails() {
        // A local save would be ignored: reads prefer the iCloud copy.
        items.local[key] = "local"; items.synced[key] = "old"; items.refuseSyncedWrites = true
        #expect(!Keychain.set(password: "new", for: id, preferSynced: true, items: items))
        #expect(items.local[key] == "local")
        #expect(items.synced[key] == "old")
    }
}
