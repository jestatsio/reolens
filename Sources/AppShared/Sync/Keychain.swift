import Foundation
import os

/// Per-camera password storage. Backed by the system Keychain.
///
/// By default (AGENTS.md §4 default), items are written with
/// `kSecAttrSynchronizable: false` — passwords stay device-local and never
/// reach iCloud Keychain. Starting in 0.4.0, the user can opt in via the
/// `iCloudKeychainSync` UserDefaults flag (Settings → "Sync passwords to
/// iCloud Keychain"). With sync on, new writes set the attribute to true
/// so the items replicate through iCloud Keychain to the user's other
/// devices.
///
/// Reads try the current sync side first, then the other, so a device
/// that has turned the toggle off can still see passwords synced
/// earlier. An iCloud copy is only removed with its camera: deleting it
/// would remove it from the user's other devices.
///
/// Logging notes (AGENTS.md §11): we never log the password, the account
/// UUID's full form, or the host. The category-only Logger here exists so
/// migration counts and OSStatus errors land in unified logging.
package enum Keychain {
    /// UserDefaults key for the user's iCloud Keychain opt-in. Default
    /// false — i.e. device-local — to preserve the AGENTS.md §4 default.
    package static let syncDefaultsKey = "com.reolens.iCloudKeychainSync"

    /// Whether writes should mark new items as synchronizable. Reads the
    /// `UserDefaults` flag; absence ⇒ false.
    package static var syncEnabled: Bool {
        UserDefaults.standard.bool(forKey: syncDefaultsKey)
    }

    @discardableResult
    package static func set(
        password: String,
        for id: UUID,
        preferSynced: Bool = syncEnabled,
        items: any KeychainItems = SystemKeychainItems()
    ) -> Bool {
        if set(password: password, for: id, synchronized: preferSynced, items: items) {
            return true
        }
        // Ad-hoc-signed `swift build` outputs lack the iCloud Keychain
        // entitlement, so a synced write fails there; save locally instead.
        // Not when an iCloud copy exists: reads prefer it, so the old
        // password would be used without anyone knowing.
        guard preferSynced, items.read(account: id.uuidString, synced: true) == nil else {
            return false
        }
        log.warning("Keychain set with synchronized=true failed; retrying synchronized=false (likely a dev / ad-hoc signing build missing the iCloud entitlement)")
        return set(password: password, for: id, synchronized: false, items: items)
    }

    /// Write one side. A successful synced write also removes the local
    /// copy; the synced copy is never removed here.
    @discardableResult
    package static func set(
        password: String,
        for id: UUID,
        synchronized: Bool,
        items: any KeychainItems = SystemKeychainItems()
    ) -> Bool {
        let account = id.uuidString
        guard items.write(password, account: account, synced: synchronized) else { return false }
        if synchronized {
            items.delete(account: account, synced: false)
        }
        return true
    }

    package static func password(
        for id: UUID,
        preferSynced: Bool = syncEnabled,
        items: any KeychainItems = SystemKeychainItems()
    ) -> String? {
        let account = id.uuidString
        return items.read(account: account, synced: preferSynced)
            ?? items.read(account: account, synced: !preferSynced)
    }

    /// Whether any of these cameras has a password, on this device or in iCloud
    /// Keychain. Reads none. nil when the Keychain can't tell: a locked one isn't
    /// an empty one.
    package static func hasAnyPassword(
        for ids: [UUID], items: any KeychainItems = SystemKeychainItems()
    ) -> Bool? {
        var canTell = true
        for id in ids {
            for synced in [false, true] {
                switch items.exists(account: id.uuidString, synced: synced) {
                case true?: return true
                case false?: break
                case nil: canTell = false
                }
            }
        }
        return canTell ? false : nil
    }

    /// Removes both copies, for when the camera itself is removed.
    package static func deletePassword(for id: UUID, items: any KeychainItems = SystemKeychainItems()) {
        items.delete(account: id.uuidString, synced: false)
        items.delete(account: id.uuidString, synced: true)
    }

    /// Turn sharing on or off: move the passwords, then set the flag.
    /// Sharing stays off if iCloud refused any password, because with it
    /// on, reads would prefer an old iCloud copy. Turning it off always
    /// works: reads fall back to the iCloud copy.
    @discardableResult
    package static func setSharing(
        _ on: Bool,
        accounts: [UUID],
        items: any KeychainItems = SystemKeychainItems(),
        defaults: UserDefaults = .standard
    ) -> MigrationResult {
        let result = migrate(accounts: accounts, toSync: on, items: items)
        defaults.set(on && result.failed == 0, forKey: syncDefaultsKey)
        return result
    }

    /// Move each known password to the new synchronization side, without
    /// setting the flag; `setSharing` does both. Turning sync on keeps the
    /// newer of two different copies, and removes the local copies only
    /// once iCloud has refused nothing. Turning it off saves the iCloud
    /// copy here. Accounts with no password stored count as skipped;
    /// refused writes count as failed.
    ///
    /// Returns counts for UI feedback. Never throws; OSStatus errors are
    /// logged but don't abort the loop.
    @discardableResult
    package static func migrate(
        accounts: [UUID],
        toSync syncOn: Bool,
        items: any KeychainItems = SystemKeychainItems()
    ) -> MigrationResult {
        var migrated = 0
        var skipped = 0
        var failed = 0
        for id in accounts {
            // Read the side being left first: it's the one in use here.
            guard let existing = password(for: id, preferSynced: !syncOn, items: items) else {
                skipped += 1
                continue
            }
            let account = id.uuidString
            if (syncOn && keepsICloudCopy(account: account, over: existing, items: items))
                || items.write(existing, account: account, synced: syncOn) {
                migrated += 1
            } else {
                failed += 1
            }
        }
        if syncOn && failed == 0 {
            for id in accounts where items.read(account: id.uuidString, synced: true) != nil {
                items.delete(account: id.uuidString, synced: false)
            }
        }
        log.info("Keychain migration toSync=\(syncOn, privacy: .public) migrated=\(migrated, privacy: .public) skipped=\(skipped, privacy: .public) failed=\(failed, privacy: .public)")
        return MigrationResult(migrated: migrated, skipped: skipped, failed: failed)
    }

    /// Whether iCloud already has the password to keep: the same one, or a
    /// different one saved later. An unchanged copy isn't rewritten, since
    /// a new date would make it look newer to the user's other devices.
    private static func keepsICloudCopy(
        account: String,
        over password: String,
        items: any KeychainItems
    ) -> Bool {
        guard let synced = items.read(account: account, synced: true) else { return false }
        if synced == password { return true }
        guard let syncedDate = items.modified(account: account, synced: true),
              let localDate = items.modified(account: account, synced: false) else { return false }
        return syncedDate > localDate
    }

    package struct MigrationResult: Sendable, Equatable {
        package let migrated: Int
        package let skipped: Int
        package let failed: Int
    }

    private static let log = Logger(subsystem: "com.reolens.Reolens", category: "Keychain")
}
