import Foundation
import Security

/// Passwords in the login keychain. `service` comes from `AppEdition`, so that the released app and
/// the development app never see each other's.
enum Keychain {
    private static func query(_ account: String, _ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func load(_ account: String, service: String) -> Data? {
        var item: CFTypeRef?
        var lookup = query(account, service)
        lookup[kSecReturnData as String] = true
        return SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
    }

    static func exists(_ account: String, service: String) -> Bool {
        SecItemCopyMatching(query(account, service) as CFDictionary, nil) == errSecSuccess
    }

    static func save(_ value: Data, for account: String, service: String) -> Bool {
        delete(account, service: service)
        var item = query(account, service)
        item[kSecValueData as String] = value
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String, service: String) {
        SecItemDelete(query(account, service) as CFDictionary)
    }
}
