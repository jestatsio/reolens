import Foundation
import Observation
import ReolinkAPI

/// The copy of the cameras for Apple TV: how to reach each one, and its password,
/// **encrypted** in the user's private CloudKit database. iCloud Drive and iCloud
/// Keychain don't reach a TV (AGENTS.md §4).
/// `PasswordSharing` turns it on and off. Off by default.
///
/// The saved setting has three values. A saved `false` means that a copy may still be
/// in iCloud. Version 0.10 deleted it at launch, also what other devices had shared
/// there. Now only the user does: with Remove, or by removing a camera.
@MainActor
public enum TVCredentialSync {
    nonisolated public static let enabledKey = "com.reolens.tvOSCredentialSync"
    /// The ids of removed cameras whose record may still be in iCloud. Device-local.
    nonisolated package static let removalsKey = "com.reolens.tvOSCredentialRemovals"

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

    /// The last upload or removal in the queue.
    private static var last: Task<Void, Never>?
    private static var hourly: Task<Void, Never>?
    private static var changed: Task<Void, Never>?

    /// Removes the passwords from iCloud, and forgets the setting only when iCloud confirms.
    package static func turnOff(
        cameraIDs: [UUID],
        defaults: UserDefaults = .standard,
        remove: @MainActor ([UUID]) async -> Bool = {
            await CloudKitCameraCredentialPublisher().deleteAll(cameraIDs: $0)
        }
    ) async -> Bool {
        // Uploads that still wait see this and do nothing.
        defaults.set(false, forKey: enabledKey)
        state.uploadFailed = false
        return await inOrder {
            guard await remove(cameraIDs) else { return false }
            defaults.removeObject(forKey: enabledKey)
            defaults.removeObject(forKey: removalsKey)
            return true
        }
    }

    /// Call on launch. Uploads the passwords now and every hour while sharing is on, so
    /// that Apple TV stays current, and has them back if version 0.10 on another
    /// device deleted them.
    public static func syncAtLaunch(store: CameraStore) {
        guard hourly == nil else { return }
        hourly = Task { [weak store] in
            while !Task.isCancelled, let current = store {
                // A camera that came back can be missing in a list that isn't complete.
                if current.listIsComplete { await remove([], from: current) }
                await uploadNow(store: current)
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    /// Removes the records of cameras that are no longer in this list.
    static func remove(_ ids: [UUID], from store: CameraStore) async {
        await remove(ids, inUse: { Set(store.cameras.map(\.id)) })
    }

    /// Call when the list or a password changed. Waits two seconds, so that a few
    /// changes in a row make one upload.
    static func camerasChanged(store: CameraStore) {
        guard isEnabled else { return }
        changed?.cancel()
        changed = Task { [weak store] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let store else { return }
            await uploadNow(store: store)
        }
    }

    /// Deletes the records of removed cameras, now or, when iCloud can't be reached,
    /// at a later launch or hour. Also while sharing is off here: another device may
    /// have shared the camera.
    /// - Parameter inUse: The cameras in the list. Asked right before the removal,
    ///   because a camera can come back while it waits.
    package static func remove(
        _ ids: [UUID],
        inUse: @MainActor () -> Set<UUID>,
        defaults: UserDefaults = .standard,
        delete: @MainActor ([UUID]) async -> Bool = { await CloudKitCameraCredentialPublisher().delete(cameraIDs: $0) }
    ) async {
        let waiting = removals(defaults)
        save(waiting + ids.filter { !waiting.contains($0) }, defaults)
        _ = await inOrder {
            let used = inUse()
            let removed = removals(defaults).filter { !used.contains($0) }
            save(removed, defaults)
            guard !removed.isEmpty else { return true }
            guard await delete(removed) else { return false }
            save(removals(defaults).filter { !removed.contains($0) }, defaults)
            return true
        }
    }

    private static func removals(_ defaults: UserDefaults) -> [UUID] {
        (defaults.stringArray(forKey: removalsKey) ?? []).compactMap(UUID.init(uuidString:))
    }

    private static func save(_ removals: [UUID], _ defaults: UserDefaults) {
        guard removals != self.removals(defaults) else { return }
        if removals.isEmpty {
            defaults.removeObject(forKey: removalsKey)
        } else {
            defaults.set(removals.map(\.uuidString), forKey: removalsKey)
        }
    }

    /// Returns whether iCloud has every password, also when there was nothing to do.
    @discardableResult
    package static func uploadNow(store: CameraStore) async -> Bool {
        // In its own task, so that a cancelled caller doesn't stop it halfway.
        let saved = await Task { await uploadIfOn { await publish(store: store) } }.value
        // Turned off meanwhile: there is no upload to report.
        state.uploadFailed = !saved && copy() == .on
        return saved
    }

    /// Never removes anything, whatever the setting says.
    package static func uploadIfOn(
        defaults: UserDefaults = .standard, upload: @MainActor () async -> Bool
    ) async -> Bool {
        guard copy(defaults: defaults) == .on else { return true }
        return await inOrder {
            // It can be turned off while this waits.
            guard copy(defaults: defaults) == .on else { return true }
            return await upload()
        }
    }

    /// Only cameras whose password is on this device. None of it touches a log or a file.
    package static func credentials(for cameras: [CameraEntry], password: (UUID) -> String?) -> [CameraCredential] {
        cameras.compactMap { entry in
            guard let password = password(entry.id) else { return nil }
            return CameraCredential(cameraID: entry.id, password: password, camera: .init(
                displayName: entry.displayName, host: entry.host, port: entry.port, username: entry.username,
                useHTTPS: entry.useHTTPS, tlsFingerprint: entry.tlsFingerprint, preferredCodec: entry.preferredCodec,
                channelOrder: entry.channelOrder))
        }
    }

    private static func publish(store: CameraStore) async -> Bool {
        await CloudKitCameraCredentialPublisher().publish(
            credentials(for: store.cameras) { store.keychainStore.password(for: $0) })
    }

    /// One upload or removal at a time, so that none undoes a newer one.
    private static func inOrder(_ work: @MainActor () async -> Bool) async -> Bool {
        let previous = last
        let (finished, finish) = AsyncStream<Void>.makeStream()
        last = Task { for await _ in finished {} }
        defer { finish.finish() }
        await previous?.value
        return await work()
    }
}
