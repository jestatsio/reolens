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

    /// Removes both copies, for when the camera itself is removed.
    package static func deletePassword(for id: UUID, items: any KeychainItems = SystemKeychainItems()) {
        items.delete(account: id.uuidString, synced: false)
        items.delete(account: id.uuidString, synced: true)
    }

    /// Re-save each known password with the new synchronization side.
    /// Used when the user toggles the iCloud Keychain Sync setting.
    /// Accounts with no password stored count as skipped; refused writes
    /// count as failed.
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
            if set(password: existing, for: id, synchronized: syncOn, items: items) {
                migrated += 1
            } else {
                failed += 1
            }
        }
        log.info("Keychain migration toSync=\(syncOn, privacy: .public) migrated=\(migrated, privacy: .public) skipped=\(skipped, privacy: .public) failed=\(failed, privacy: .public)")
        return MigrationResult(migrated: migrated, skipped: skipped, failed: failed)
    }

    package struct MigrationResult: Sendable, Equatable {
        package let migrated: Int
        package let skipped: Int
        package let failed: Int
    }

    private static let log = Logger(subsystem: "com.reolens.Reolens", category: "Keychain")
}
