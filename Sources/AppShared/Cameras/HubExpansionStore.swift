import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// 0.5.1 — owns the "is this hub group expanded in the sidebar"
/// preference. Stored inverted (collapsed set) so the default of
/// "everything expanded" needs zero entries on a fresh install — which
/// matches the user's stated preference that hubs auto-expand by
/// default and only stay collapsed if explicitly closed.
///
/// Synced via `NSUbiquitousKeyValueStore` so collapsing a hub on the
/// Mac persists to the iPad and iPhone within ~30 s. A local
/// `UserDefaults` mirror keeps it functional when iCloud is signed
/// out or unreachable (no crashes, just no cross-device sync).
///
/// Threading: MainActor-isolated to keep SwiftUI bindings simple.
/// A change is saved at once, because the app can end right after it.
@MainActor
@Observable
public final class HubExpansionStore {
    public static let shared = HubExpansionStore()

    private(set) public var collapsedHubs: Set<UUID> = []

    private static let storeKey = "com.reolens.collapsedHubs"

    /// Nil: other devices aren't told, and don't tell this one.
    private let kv: NSUbiquitousKeyValueStore?
    private let defaults: UserDefaults
    private var externalObserver: (any NSObjectProtocol)?

    public init(kv: NSUbiquitousKeyValueStore? = .default, defaults: UserDefaults = .standard) {
        self.kv = kv
        self.defaults = defaults
        self.collapsedHubs = Self.hubs(
            cloud: kv?.array(forKey: Self.storeKey) as? [String],
            local: defaults.stringArray(forKey: Self.storeKey)
        )

        guard let kv else { return }
        externalObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: kv,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadFromCloud() }
        }
        // Ask the system to refresh the local KV mirror so a first
        // launch on a new device picks up an already-synced set.
        kv.synchronize()
    }

    // No `deinit` — `HubExpansionStore` is a process-lifetime singleton
    // and Swift 6 strict-concurrency forbids touching MainActor-isolated
    // state from a nonisolated `deinit`. The notification observer will
    // be reclaimed by the system when the app exits.

    public func isExpanded(deviceID: UUID) -> Bool {
        !collapsedHubs.contains(deviceID)
    }

    public func setExpanded(_ expanded: Bool, for deviceID: UUID) {
        if expanded {
            guard collapsedHubs.contains(deviceID) else { return }
            collapsedHubs.remove(deviceID)
        } else {
            let (inserted, _) = collapsedHubs.insert(deviceID)
            guard inserted else { return }
        }
        save()
    }

    /// Forget collapse state for a removed device so the index stays
    /// pruned. Callers are CameraStore.remove(...) and similar.
    public func forget(deviceID: UUID) {
        guard collapsedHubs.contains(deviceID) else { return }
        collapsedHubs.remove(deviceID)
        save()
    }

    /// iCloud has no list before its first sync, without an account and after a change of
    /// account. That says nothing about the hubs, so this device keeps its own.
    static func hubs(cloud: [String]?, local: [String]?) -> Set<UUID> {
        Set((cloud ?? local ?? []).compactMap(UUID.init(uuidString:)))
    }

    private func reloadFromCloud() {
        let cloud = kv?.array(forKey: Self.storeKey) as? [String]
        let updated = Self.hubs(cloud: cloud, local: collapsedHubs.map(\.uuidString))
        guard updated != collapsedHubs else { return }
        collapsedHubs = updated
        saveOnThisDevice()
    }

    private func saveOnThisDevice() {
        defaults.set(collapsedHubs.map(\.uuidString).sorted(), forKey: Self.storeKey)
    }

    private func save() {
        saveOnThisDevice()
        kv?.set(collapsedHubs.map(\.uuidString).sorted(), forKey: Self.storeKey)
        kv?.synchronize()
    }
}
