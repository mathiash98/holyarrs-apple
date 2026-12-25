import Foundation
import Security

/// What the app leaves for the Apple TV home screen: the Featured titles. The app writes it, the Top Shelf extension
/// only reads it, so the extension needs no sign-in. It travels in a Keychain group of its own, which needs no app
/// group on the developer account. The saved login is in another group, which the extension cannot read.
nonisolated struct TopShelfList: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        var id: String
        var title: String
        /// The line over the title: why it is there ("Keep watching", "Popular").
        var context: String?
        var summary: String?
        /// Year, length, stars and genres; for something you are watching the episode and what is left.
        var facts: String?
        var logo: String?
        /// Loaded by the system, without any sign-in.
        var picture: String
        /// Links back into the app (see AppLink).
        var open: String
        var play: String?
    }

    var items: [Item] = []

    private static var query: [String: Any]? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "HolyArrsSharedKeychain") as? String else { return nil }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "holyarrs.topshelf",
                kSecAttrAccount as String: "list", kSecAttrAccessGroup as String: group]
    }

    static func load() -> TopShelfList? {
        guard let query else { return nil }
        var out: AnyObject?
        let read: [String: Any] = [kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        guard SecItemCopyMatching(query.merging(read) { $1 } as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(TopShelfList.self, from: data)
    }

    func save() -> Bool {
        guard let query = Self.query, let data = try? JSONEncoder().encode(self) else { return false }
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        return SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    static func clear() {
        if let query { SecItemDelete(query as CFDictionary) }
    }
}
