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
        /// The drawn picture's name in the store below; nil while there is none.
        var poster: String?
    }

    var items: [Item] = []

    private static let posters = "holyarrs.topshelf.poster"

    private static func query(_ service: String = "holyarrs.topshelf", _ account: String? = "list") -> [String: Any]? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "HolyArrsSharedKeychain") as? String else { return nil }
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccessGroup as String: group]
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }

    static func load() -> TopShelfList? {
        read(query()).flatMap { try? JSONDecoder().decode(TopShelfList.self, from: $0) }
    }

    func save() -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        return Self.write(data, Self.query())
    }

    // Drawn pictures, about 300 KB each.

    static func poster(_ name: String) -> Data? { read(query(posters, name)) }

    static func savePoster(_ data: Data, _ name: String) -> Bool { write(data, query(posters, name)) }

    static func posterNames() -> Set<String> {
        guard let q = query(posters, nil) else { return [] }
        var out: AnyObject?
        let all: [String: Any] = [kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        guard SecItemCopyMatching(q.merging(all) { $1 } as CFDictionary, &out) == errSecSuccess else { return [] }
        return Set((out as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String })
    }

    static func removePosters(except keep: Set<String>) {
        for n in posterNames() where !keep.contains(n) { if let q = query(posters, n) { SecItemDelete(q as CFDictionary) } }
    }

    private static func read(_ query: [String: Any]?) -> Data? {
        guard let query else { return nil }
        var out: AnyObject?
        let one: [String: Any] = [kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        guard SecItemCopyMatching(query.merging(one) { $1 } as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    private static func write(_ data: Data, _ query: [String: Any]?) -> Bool {
        guard let query else { return false }
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        return SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    static func clear() {
        if let q = query() { SecItemDelete(q as CFDictionary) }
        removePosters(except: [])
    }
}
