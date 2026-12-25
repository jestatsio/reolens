import Foundation
import Security
import os

/// One camera password on one side: this device only, or iCloud Keychain.
package protocol KeychainItems {
    func read(account: String, synced: Bool) -> String?
    /// Updates the item if it exists, otherwise adds it. Never deletes first.
    func write(_ password: String, account: String, synced: Bool) -> Bool
    func delete(account: String, synced: Bool)
    /// When the item was last saved. nil when there is no item or no date.
    func modified(account: String, synced: Bool) -> Date?
    /// Whether there is an item, without reading it. nil when the Keychain can't
    /// tell, for example while it is locked.
    func exists(account: String, synced: Bool) -> Bool?
}

/// The system Keychain. Every `SecItem` call for camera passwords lives here.
package struct SystemKeychainItems: KeychainItems {
    package init() {}

    package func read(account: String, synced: Bool) -> String? {
        copy(account: account, synced: synced).value
    }

    private func copy(account: String, synced: Bool) -> (status: OSStatus, value: String?) {
        var query = query(account: account, synced: synced)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, (result as? Data).flatMap { String(data: $0, encoding: .utf8) })
    }

    package func write(_ password: String, account: String, synced: Bool) -> Bool {
        let item = query(account: account, synced: synced)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]
        var status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let addQuery = item.merging(attributes) { _, new in new }
            status = SecItemAdd(addQuery as CFDictionary, nil)
            if status == errSecDuplicateItem {
                // An iCloud copy arrived between the update and the add.
                status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
            }
        }
        guard status == errSecSuccess else {
            Self.log.error("Keychain write failed status=\(status, privacy: .public) sync=\(synced, privacy: .public)")
            return false
        }
        // Some failures (an access-group mismatch under a new signing
        // identity) report success and store nothing retrievable.
        let readBack = copy(account: account, synced: synced)
        guard readBack.value == password else {
            Self.log.error("Keychain write reported success but read-back failed status=\(readBack.status, privacy: .public) sync=\(synced, privacy: .public)")
            return false
        }
        return true
    }

    package func delete(account: String, synced: Bool) {
        SecItemDelete(query(account: account, synced: synced) as CFDictionary)
    }

    package func modified(account: String, synced: Bool) -> Date? {
        var query = query(account: account, synced: synced)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        return (result as? [String: Any])?[kSecAttrModificationDate as String] as? Date
    }

    package func exists(account: String, synced: Bool) -> Bool? {
        Self.exists(SecItemCopyMatching(query(account: account, synced: synced) as CFDictionary, nil))
    }

    /// What the system's answer says.
    static func exists(_ status: OSStatus) -> Bool? {
        switch status {
        case errSecSuccess: true
        // The second: a build signed on this Mac has no iCloud Keychain.
        case errSecItemNotFound, errSecMissingEntitlement: false
        default: nil
        }
    }

    private func query(account: String, synced: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.reolens.cameraPassword",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: synced
        ]
    }

    private static let log = Logger(subsystem: "com.reolens.Reolens", category: "Keychain")
}
