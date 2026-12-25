import Foundation
import Observation

/// 0.6.0 Slice 15b — Keychain-side carve-out from the CameraStore god
/// object.
///
/// Owns:
/// - Per-camera password writes / reads / deletes (delegating to the
///   package-private `Keychain` enum).
/// - The "did the last write succeed?" observable signal that
///   surfaces to the UI as an alert when iCloud Keychain Sync is
///   misconfigured on an ad-hoc-signed build.
/// - The iCloud Keychain Sync flag (`iCloudSyncEnabled`, read-only)
///   backed by UserDefaults under the `Keychain.syncDefaultsKey`.
/// - Turning sync on or off (`migrate(accounts:toSync:)`), which moves
///   every known camera's password to the chosen side and sets the flag.
///
/// CameraStore embeds one of these and proxies its existing public
/// surface (`setPassword`, `passwordSaveError`, `iCloudSyncEnabled`,
/// `migrateKeychainSyncSide`) so the dozens of consumers across the
/// macOS + iOS apps don't change.
@MainActor
@Observable
public final class CameraKeychainStore {

    /// Latest password-save failure, exposed for the UI's alert
    /// presentation. Set by `set(password:for:)` when the Keychain
    /// refuses the write or the read-back fails (typically a missing
    /// iCloud-Keychain entitlement on a dev build).
    public var passwordSaveError: PasswordSaveError?

    private let items: any KeychainItems

    public init() { items = SystemKeychainItems() }

    package init(items: any KeychainItems) { self.items = items }

    // MARK: - Writes

    /// Write a password to the system Keychain. Returns false on
    /// failure (and populates `passwordSaveError` with a user-facing
    /// message); true on success.
    @discardableResult
    public func set(password: String, for id: UUID) -> Bool {
        let saved = Keychain.set(password: password, for: id, items: items)
        if !saved {
            let message: String
            #if os(macOS)
            message = """
                The system Keychain rejected the password write.

                If you're running a locally-built Reolens (./Scripts/build-app.sh) and you previously enabled iCloud Keychain Sync, that's the cause — ad-hoc-signed dev builds don't have the iCloud-Keychain entitlement. Turn off iCloud Keychain Sync in Settings → iCloud & Passwords, or use the Developer-ID-signed release DMG.

                Otherwise, run \u{0060}log show --predicate 'subsystem == "com.reolens.Reolens" AND category == "Keychain"' --info --last 5m\u{0060} in Terminal to see the exact OSStatus.
                """
            #else
            message = "The iOS Keychain rejected the password write. If you've enabled iCloud Keychain Sync, try turning it off in Settings → iCloud & Passwords and entering the password again."
            #endif
            passwordSaveError = PasswordSaveError(deviceID: id, message: message)
            return false
        }
        return true
    }

    // MARK: - Reads

    /// Read a password back from the Keychain. Returns nil when no
    /// item is present (e.g. a freshly-synced device that hasn't
    /// been given a password yet).
    public func password(for id: UUID) -> String? {
        Keychain.password(for: id, items: items)
    }

    // MARK: - Deletes

    /// Remove a camera's password. Called from `CameraListStore.remove`
    /// when the user deletes a camera. Removes the iCloud copy too.
    public func deletePassword(for id: UUID) {
        Keychain.deletePassword(for: id, items: items)
    }

    // MARK: - Sync toggle

    /// Whether new password writes are marked synchronizable. Stored
    /// in `UserDefaults` so the next launch picks up the same side
    /// without needing to query the Keychain. `migrate` sets it.
    public var iCloudSyncEnabled: Bool { Keychain.syncEnabled }

    /// Turn iCloud Keychain Sync on or off: move each known password to
    /// the requested side, then set the flag. Turning it on removes the
    /// local copies, unless iCloud refused one: then sync stays off and
    /// they all stay. Turning it off keeps the iCloud copies.
    @discardableResult
    public func migrate(accounts: [UUID], toSync syncOn: Bool) -> MigrationResult {
        let kcResult = Keychain.setSharing(syncOn, accounts: accounts, items: items)
        return MigrationResult(migrated: kcResult.migrated, skipped: kcResult.skipped, failed: kcResult.failed)
    }

    /// Public-API mirror of `Keychain.MigrationResult` so call sites
    /// don't need to import the package-private type.
    public struct MigrationResult: Sendable, Equatable {
        public let migrated: Int
        public let skipped: Int
        public let failed: Int

        public init(migrated: Int, skipped: Int, failed: Int = 0) {
            self.migrated = migrated
            self.skipped = skipped
            self.failed = failed
        }
    }
}
