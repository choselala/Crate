import Foundation
import Security

/// Generic passwords in the login Keychain. The service is passed in verbatim by each app: existing items are tied to
/// the exact string (and to the bundle id), so it is never derived or normalised here.
public struct Keychain: Sendable {
    public let service: String
    public init(service: String) { self.service = service }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Empty string when there is no item.
    public func read(_ account: String) -> String {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }

    /// An empty value removes the item. False when the Keychain refused.
    @discardableResult
    public func write(_ account: String, _ value: String) -> Bool {
        let deleted = SecItemDelete(base(account) as CFDictionary)
        guard !value.isEmpty else { return deleted == errSecSuccess || deleted == errSecItemNotFound }
        var add = base(account)
        add[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
