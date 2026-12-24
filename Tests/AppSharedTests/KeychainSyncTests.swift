import Testing
import Foundation
@testable import AppShared

private final class FakeItems: KeychainItems {
    var local: [String: String] = [:]
    var synced: [String: String] = [:]
    var refuseWrites = false
    var refuseSyncedWrites = false
    func read(account: String, synced s: Bool) -> String? { s ? synced[account] : local[account] }
    func write(_ p: String, account: String, synced s: Bool) -> Bool {
        if refuseWrites || (s && refuseSyncedWrites) { return false }
        if s { synced[account] = p } else { local[account] = p }
        return true
    }
    func delete(account: String, synced s: Bool) { if s { synced[account] = nil } else { local[account] = nil } }
}

@Suite("Keychain sharing switch")
struct KeychainSyncTests {
    let id = UUID()
    private let items = FakeItems()
    var key: String { id.uuidString }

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
    @Test("Turning sharing on uses this device's password when both exist")
    func onPrefersThisDevice() {
        items.local[key] = "mine"; items.synced[key] = "theirs"
        _ = Keychain.migrate(accounts: [id], toSync: true, items: items)
        #expect(items.synced[key] == "mine")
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
        items.local[key] = "current"; items.synced[key] = "stale"; items.refuseSyncedWrites = true
        let r = Keychain.migrate(accounts: [id, UUID()], toSync: true, items: items)
        #expect(r == .init(migrated: 0, skipped: 1, failed: 1))
        #expect(items.local[key] == "current")
        #expect(items.synced[key] == "stale")
        #expect(Keychain.password(for: id, preferSynced: false, items: items) == "current")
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
