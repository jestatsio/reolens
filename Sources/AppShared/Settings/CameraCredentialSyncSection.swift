import Foundation
import Observation
import ReolinkAPI

/// The copy of the camera passwords for Apple TV, **encrypted** in the user's private
/// CloudKit database, because iCloud Keychain doesn't reach a TV (AGENTS.md §4).
/// `PasswordSharing` turns it on and off. Off by default.
///
/// The saved setting has three values. A saved `false` means that a copy may still be
/// in iCloud. Version 0.10 deleted it at launch, also what other devices had shared
/// there. Now only the user's press on Remove does.
@MainActor
public enum TVCredentialSync {
    nonisolated public static let enabledKey = "com.reolens.tvOSCredentialSync"

    /// What this device has in iCloud for Apple TV, as far as it knows.
    package enum Copy: Sendable {
        case none, on, leftBehind
    }

    /// What Settings shows about the last upload.
    @MainActor
    @Observable
    package final class State {
        package fileprivate(set) var uploadFailed = false
        /// Sharing is being turned on or off. Here and not in the page, because the page
        /// can be closed, or open in two windows.
        package var isChanging = false
    }

    package static let state = State()

    public static var isEnabled: Bool { copy() == .on }

    package static func copy(defaults: UserDefaults = .standard) -> Copy {
        guard defaults.object(forKey: enabledKey) != nil else { return .none }
        return defaults.bool(forKey: enabledKey) ? .on : .leftBehind
    }

    /// Keep an upload from landing after the passwords are removed.
    private static var publishing: Task<Bool, Never>?
    private static var removing = false
    private static var hourly: Task<Void, Never>?

    /// Removes the passwords from iCloud, and forgets the setting only when iCloud confirms.
    package static func turnOff(
        cameraIDs: [UUID],
        defaults: UserDefaults = .standard,
        remove: @MainActor ([UUID]) async -> Bool = {
            await CloudKitCameraCredentialPublisher().deleteAll(cameraIDs: $0)
        }
    ) async -> Bool {
        removing = true
        defer { removing = false }
        defaults.set(false, forKey: enabledKey)
        state.uploadFailed = false
        _ = await publishing?.value    // A running upload must not land after the removal.
        guard await remove(cameraIDs) else { return false }
        defaults.removeObject(forKey: enabledKey)
        return true
    }

    /// Call on launch. Uploads the passwords now and every hour while sharing is on, so
    /// that Apple TV stays current, and has them back if version 0.10 on another
    /// device deleted them.
    public static func syncAtLaunch(store: CameraStore) {
        guard hourly == nil else { return }
        hourly = Task { [weak store] in
            while !Task.isCancelled, let current = store {
                await uploadNow(store: current)
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    /// Returns whether iCloud has every password, also when there was nothing to do.
    @discardableResult
    package static func uploadNow(store: CameraStore) async -> Bool {
        let saved = await uploadIfOn { await publish(store: store) }
        // Turned off meanwhile: there is no upload to report.
        state.uploadFailed = !saved && copy() == .on
        return saved
    }

    /// Never removes anything, whatever the setting says.
    package static func uploadIfOn(
        defaults: UserDefaults = .standard, upload: @MainActor () async -> Bool
    ) async -> Bool {
        guard copy(defaults: defaults) == .on, !removing else { return true }
        return await upload()
    }

    private static func publish(store: CameraStore) async -> Bool {
        // Only cameras whose password is on THIS device. The passwords never
        // touch a log or a file here.
        let credentials = store.cameras.compactMap { entry -> CameraCredential? in
            guard let password = store.keychainStore.password(for: entry.id) else { return nil }
            return CameraCredential(cameraID: entry.id, password: password)
        }
        let previous = publishing
        let upload = Task {
            _ = await previous?.value
            return await CloudKitCameraCredentialPublisher().publish(credentials)
        }
        publishing = upload
        return await upload.value
    }
}
