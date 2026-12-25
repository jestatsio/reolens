import Foundation
import os

/// `UserDefaults` that never leaves the test. The real one goes through a system
/// service, and on a busy Mac a value could be read back as it was before the last change.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let values = OSAllocatedUnfairLock(uncheckedState: [String: Any]())
    private let saves = OSAllocatedUnfairLock(initialState: 0)

    /// How many times something was saved or removed.
    var saveCount: Int { saves.withLock { $0 } }

    init() { super.init(suiteName: nil)! }

    override func object(forKey key: String) -> Any? { values.withLockUnchecked { $0[key] } }
    override func set(_ value: Any?, forKey key: String) {
        values.withLockUnchecked { $0[key] = value }
        saves.withLock { $0 += 1 }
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
