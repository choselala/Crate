import Foundation
import Security

/// Optional API keys (TMDB, Tavily). Kept in a private file in Application Support rather than Crate's own
/// keychain items, because every update re-signs the app and keychain items would then ask again each time.
/// On first need, Crate offers to import keys the owner already saved in his other apps (e.g. Retitle):
/// macOS shows its standard one-time "allow access" prompt for each.
@MainActor
final class Keys {
    enum Name: String, CaseIterable { case tmdb, tavily }

    static let shared = Keys()

    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Crate", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("keys.json")
    }()
    private var values: [String: String] = [:]

    init() {
        if let data = try? Data(contentsOf: file),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) { values = dict }
    }

    func get(_ k: Name) -> String? {
        let v = values[k.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (v?.isEmpty ?? true) ? nil : v
    }

    func set(_ k: Name, _ v: String?) {
        values[k.rawValue] = v?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = try? JSONEncoder().encode(values) {
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    /// Looks for TMDB / Tavily keys in the login keychain (saved by the owner's other apps) and copies them in.
    /// Attribute listing needs no permission; reading a secret shows macOS's one-time prompt.
    func importFromKeychain() async -> [Name] {
        let missing = Name.allCases.filter { get($0) == nil }
        guard !missing.isEmpty, !UserDefaults.standard.bool(forKey: "keychainImportTried") else { return [] }
        UserDefaults.standard.set(true, forKey: "keychainImportTried")
        let found: [(Name, String)] = await Task.detached(priority: .utility) {
            Self.searchKeychain(for: missing)
        }.value
        for (k, v) in found { set(k, v) }
        return found.map(\.0)
    }

    nonisolated private static func searchKeychain(for names: [Name]) -> [(Name, String)] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        var out: [(Name, String)] = []
        for name in names {
            let hit = items.first { item in
                let svc = (item[kSecAttrService as String] as? String ?? "").lowercased()
                let acct = (item[kSecAttrAccount as String] as? String ?? "").lowercased()
                let label = (item[kSecAttrLabel as String] as? String ?? "").lowercased()
                return !svc.contains("crate") && (svc + " " + acct + " " + label).contains(name.rawValue)
            }
            guard let hit else { continue }
            var q: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            if let s = hit[kSecAttrService as String] { q[kSecAttrService as String] = s }
            if let a = hit[kSecAttrAccount as String] { q[kSecAttrAccount as String] = a }
            var data: AnyObject?
            if SecItemCopyMatching(q as CFDictionary, &data) == errSecSuccess,
               let d = data as? Data, let v = String(data: d, encoding: .utf8), !v.isEmpty {
                out.append((name, v.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        return out
    }
}
