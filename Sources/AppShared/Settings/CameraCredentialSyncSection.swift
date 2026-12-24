import SwiftUI
import OSLog
import ReolinkAPI

/// 0.7.0 — coordinator for the "Stream on Apple TV" credential opt-in.
/// Distinct from the iCloud-Keychain-sync toggle (AGENTS.md §4): this one
/// publishes camera passwords, **encrypted**, to the user's private
/// CloudKit database so a tvOS device — which iCloud Keychain can't reach
/// — can stream. Off by default; explicit; revocable.
@MainActor
public enum TVCredentialSync {
    public static let enabledKey = "com.reolens.tvOSCredentialSync"

    public static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// Keep an upload from landing after the passwords are removed.
    private static var publishing: Task<Void, Never>?
    private static var removing = false

    /// Remove the passwords from iCloud, then turn the opt-in off. If they
    /// couldn't be removed it stays on, because the switch is only shown
    /// while it is on and would leave no way to try again.
    package static func turnOff(
        cameraIDs: [UUID],
        defaults: UserDefaults = .standard,
        remove: @MainActor ([UUID]) async -> Bool = {
            await CloudKitCameraCredentialPublisher().deleteAll(cameraIDs: $0)
        }
    ) async -> Bool {
        removing = true
        defer { removing = false }
        await publishing?.value
        guard await remove(cameraIDs) else { return false }
        defaults.removeObject(forKey: enabledKey)
        return true
    }

    /// Call on launch. Re-publishes all credentials if the opt-in is on, so
    /// the Apple TV stays current, and finishes an older version's turn-off.
    public static func syncAtLaunch(store: CameraStore) {
        let ids = store.cameras.map(\.id)
        if !isEnabled {
            Task { await removeLeftovers(cameraIDs: ids) }
        } else if !removing {
            republish(store: store)
        }
    }

    /// Before 0.10.4, turning the opt-in off saved `false` even when iCloud
    /// kept the passwords. A saved `false` means they still need removing.
    package static func removeLeftovers(
        cameraIDs: [UUID],
        defaults: UserDefaults = .standard,
        remove: @MainActor ([UUID]) async -> Bool = {
            await CloudKitCameraCredentialPublisher().deleteAll(cameraIDs: $0)
        }
    ) async {
        guard defaults.object(forKey: enabledKey) != nil, !defaults.bool(forKey: enabledKey) else { return }
        _ = await turnOff(cameraIDs: cameraIDs, defaults: defaults, remove: remove)
    }

    private static func republish(store: CameraStore) {
        // Gather (cameraID, password) for cameras whose password is on
        // THIS device. Reads happen on the main actor; the password
        // strings never touch a log or disk here.
        let credentials = store.cameras.compactMap { entry -> CameraCredential? in
            guard let password = store.keychainStore.password(for: entry.id) else { return nil }
            return CameraCredential(cameraID: entry.id, password: password)
        }
        let previous = publishing
        publishing = Task {
            await previous?.value
            await CloudKitCameraCredentialPublisher().publish(credentials)
        }
    }
}

/// Settings section for the Apple TV credential opt-in. Hidden until the
/// Apple TV app ships (0.11), so it can't be turned on. Anyone who turned
/// it on in an earlier version still sees it, to turn it off.
public struct CameraCredentialSyncSection: View {
    @AppStorage(TVCredentialSync.enabledKey) private var enabled: Bool = false
    @Environment(CameraStore.self) private var store
    @State private var removing = false
    @State private var removalFailed = false

    public init() {}

    public var body: some View {
        if enabled {
            section
        }
    }

    @ViewBuilder
    private var section: some View {
        let cloudKitAvailable = CloudKitAvailability.canUseCloudKit(
            containerID: "iCloud.com.reolens.Reolens"
        )
        Section("Apple TV") {
            Toggle("Stream on Apple TV", isOn: Binding(
                get: { enabled },
                set: { on in
                    guard !on, !removing else { return }
                    removing = true
                    let ids = store.cameras.map(\.id)
                    Task {
                        removalFailed = await !TVCredentialSync.turnOff(cameraIDs: ids)
                        removing = false
                    }
                }
            ))
            .disabled(!cloudKitAvailable || removing)
            if cloudKitAvailable {
                Text("The Apple TV app isn't out yet. Your camera passwords are stored encrypted in your private iCloud, ready for it. Turning this off removes them, and hides this switch until the app is released. If you turned it on on other devices, turn it off there too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if removalFailed {
                    Label("Couldn't remove your passwords from iCloud, so this is still on. Check your connection, and that you're signed in to the same iCloud account, then try again.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                Label("iCloud isn't available on this Reolens build.", systemImage: "icloud.slash")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }
        }
    }
}
