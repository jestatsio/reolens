import Foundation
import os

/// Settings that are gone with the instance.
///
/// The typed calls (`bool(forKey:)` and so on) of `UserDefaults` don't all go
/// through `object(forKey:)`, so each one that the app uses is here.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let values = OSAllocatedUnfairLock(uncheckedState: [String: Any]())

    init() { super.init(suiteName: nil)! }

    override func object(forKey key: String) -> Any? { values.withLockUnchecked { $0[key] } }
    override func set(_ value: Any?, forKey key: String) {
        values.withLockUnchecked { $0[key] = value }
        // Without it, other views don't see what `@AppStorage` saved.
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }
    override func removeObject(forKey key: String) { set(nil as Any?, forKey: key) }

    override func set(_ value: Bool, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Int, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Double, forKey key: String) { set(value as Any?, forKey: key) }

    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? 0 }
    override func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? 0 }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
}

/// Passwords that never reach the Keychain.
final class MemoryKeychainItems: KeychainItems {
    private struct Key: Hashable {
        let account: String
        let synced: Bool
    }

    private var items: [Key: (password: String, saved: Date)] = [:]

    func read(account: String, synced: Bool) -> String? { items[Key(account: account, synced: synced)]?.password }
    func write(_ password: String, account: String, synced: Bool) -> Bool {
        items[Key(account: account, synced: synced)] = (password, Date())
        return true
    }
    func delete(account: String, synced: Bool) { items[Key(account: account, synced: synced)] = nil }
    func modified(account: String, synced: Bool) -> Date? { items[Key(account: account, synced: synced)]?.saved }
    func exists(account: String, synced: Bool) -> Bool? { items[Key(account: account, synced: synced)] != nil }
}

/// A camera list that never reaches iCloud or the disk.
@MainActor
final class MemoryCameraList: CameraListPersistence.Backend {
    private var list: Data?

    func read() -> Data? { list }
    func write(_ data: Data) { list = data }
    func conflict() -> CameraListPersistence.Conflict? { nil }
    func inOneStep(_ body: () throws -> Void) throws { try body() }
}
