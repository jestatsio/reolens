import Foundation
import Observation

/// The part of `NSUbiquitousKeyValueStore` the switch uses, so tests can fake it.
@MainActor
public protocol SyncedValues: AnyObject {
    func object(forKey: String) -> Any?
    func set(_ value: Any?, forKey: String)
}

extension NSUbiquitousKeyValueStore: @MainActor SyncedValues {}

/// The on/off switch for AI event descriptions: one yes or no, synced through
/// iCloud and copied to the App Group's `UserDefaults`, where the alert
/// extension reads it. Off until someone turns it on.
///
/// A missing iCloud value changes nothing. Unlike the mute list, reading it as
/// "off" would delete the saved text when someone signs out of iCloud.
@MainActor
@Observable
public final class DescriptionSwitch {
    public static let shared = DescriptionSwitch()

    public nonisolated static let key = "com.reolens.aiDescriptions.enabled"

    public nonisolated static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: SharedContainer.groupIdentifier) ?? .standard
    }

    /// The value on this device, readable from any thread.
    public nonisolated static var isOnNow: Bool { sharedDefaults.bool(forKey: key) }

    public private(set) var isOn: Bool

    private let synced: any SyncedValues
    private let local: UserDefaults
    private let deleteSaved: @Sendable () async -> Void
    private var externalObserver: (any NSObjectProtocol)?

    public init(
        synced: any SyncedValues = NSUbiquitousKeyValueStore.default,
        local: UserDefaults = DescriptionSwitch.sharedDefaults,
        deleteSaved: @escaping @Sendable () async -> Void = DescriptionSwitch.deleteSavedText
    ) {
        self.synced = synced
        self.local = local
        self.deleteSaved = deleteSaved
        self.isOn = local.bool(forKey: Self.key)
    }

    public nonisolated static func deleteSavedText() async {
        await EventDescriptions.shared.deleteAll()
        // Last, so that a fetch in between doesn't count as done.
        await LateDescriptions.shared.startOver()
    }

    /// Follow changes from other devices. Safe to call once per window.
    public func start() {
        guard externalObserver == nil else { return }
        externalObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: synced,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.readSynced() }
        }
        (synced as? NSUbiquitousKeyValueStore)?.synchronize()
        Task { await readSynced() }
    }

    public func set(_ value: Bool) async {
        synced.set(value, forKey: Self.key)
        await apply(value)
    }

    public func readSynced() async {
        guard let value = synced.object(forKey: Self.key) as? Bool else { return }
        await apply(value)
    }

    /// Off is stored before deleting, so a save that runs afterward sees it.
    private func apply(_ value: Bool) async {
        isOn = value
        local.set(value, forKey: Self.key)
        if !value { await deleteSaved() }
    }
}
