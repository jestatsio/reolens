import Foundation

/// One switch over two ways to share camera passwords: iCloud Keychain for the user's
/// iPhone, iPad and Mac, and `TVCredentialSync` for Apple TV. Both keep the settings
/// that 0.10 saved, and change only when the user presses something (AGENTS.md §4).
@MainActor
enum PasswordSharing {
    enum Problem: Hashable {
        /// Nothing is shared.
        case keychainRefused(Int)
        case appleTVCopyNotSaved
        case notSavedHere(Int)
        case appleTVCopyNotRemoved

        var text: String {
            switch self {
            case .keychainRefused(let count):
                "iCloud Keychain didn't take \(Self.passwords(count)), so sharing is still off."
            case .appleTVCopyNotSaved:
                "Couldn't save the copy for Apple TV. Reolens tries again every hour."
            case .notSavedHere(let count):
                "Couldn't save \(Self.passwords(count)) on this device. iCloud Keychain still has them."
            case .appleTVCopyNotRemoved:
                "Couldn't remove the copy for Apple TV. Check your connection and iCloud account, then press Remove."
            }
        }

        private static func passwords(_ count: Int) -> String { count == 1 ? "1 password" : "\(count) passwords" }
    }

    static func setup(defaults: UserDefaults = .standard) -> SetupState {
        SetupState([defaults.bool(forKey: Keychain.syncDefaultsKey), TVCredentialSync.copy(defaults: defaults) == .on])
    }

    static func turnOn(store: CameraStore) async -> [Problem] {
        // Without the list no password can be moved.
        guard !store.camerasAreMissing else { return [] }
        return await turnOn(
            moveToKeychain: { store.migrateKeychainSync(toSync: true).failed },
            upload: { await TVCredentialSync.uploadNow(store: store) }
        )
    }

    static func turnOff(store: CameraStore) async -> [Problem] {
        guard !store.camerasAreMissing else { return [] }
        return await turnOff(
            cameraIDs: store.cameras.map(\.id),
            saveHere: { store.migrateKeychainSync(toSync: false).failed },
            remove: { await CloudKitCameraCredentialPublisher().deleteAll(cameraIDs: $0) }
        )
    }

    /// Turns on what is still off. If iCloud Keychain refuses even one password,
    /// nothing goes to Apple TV either.
    /// - Parameter moveToKeychain: Returns how many passwords were refused.
    static func turnOn(
        defaults: UserDefaults = .standard,
        moveToKeychain: @MainActor () -> Int,
        upload: @MainActor () async -> Bool
    ) async -> [Problem] {
        if !defaults.bool(forKey: Keychain.syncDefaultsKey) {
            let refused = moveToKeychain()
            if refused > 0 { return [.keychainRefused(refused)] }
        }
        defaults.set(true, forKey: TVCredentialSync.enabledKey)
        return await upload() ? [] : [.appleTVCopyNotSaved]
    }

    /// Saves the passwords on this device and removes the copy for Apple TV. iCloud
    /// Keychain keeps its passwords, because other devices use them.
    /// - Parameter saveHere: Returns how many passwords couldn't be saved.
    static func turnOff(
        cameraIDs: [UUID],
        defaults: UserDefaults = .standard,
        saveHere: @MainActor () -> Int,
        remove: @MainActor ([UUID]) async -> Bool
    ) async -> [Problem] {
        var problems: [Problem] = []
        if defaults.bool(forKey: Keychain.syncDefaultsKey) {
            let failed = saveHere()
            if failed > 0 { problems.append(.notSavedHere(failed)) }
        }
        if TVCredentialSync.copy(defaults: defaults) != .none,
           await !TVCredentialSync.turnOff(cameraIDs: cameraIDs, defaults: defaults, remove: remove) {
            problems.append(.appleTVCopyNotRemoved)
        }
        return problems
    }
}
