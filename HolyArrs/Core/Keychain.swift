import Foundation
import Security

/// The saved sign-in: server address and credential, stored as one Keychain item.
struct SavedLogin: Codable, Equatable {
    var server: String
    var credential: Credential
    var name: String?
    /// The long-lived app sign-in, used when the session has ended. Missing in logins saved by older versions.
    var appToken: String?
    var appTokenID: Int?
}

enum Keychain {
    private static let service = (Bundle.main.bundleIdentifier ?? "holyarrs") + ".login"
    private static let account = "default"

    static func load() -> SavedLogin? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(SavedLogin.self, from: data)
    }

    @discardableResult
    static func save(_ login: SavedLogin) -> Bool {
        guard let data = try? JSONEncoder().encode(login) else { return false }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let values: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        // Update in place: the session is saved every hour, and the login must never be missing in between.
        let status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        return SecItemAdd(item.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    static func clear() {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
