import AdonisKit
import Foundation
import Security

/// Optional API keys (TMDB, Tavily). Kept in a private file in Application Support rather than Crate's own
/// keychain items, because every update re-signs the app and keychain items would then ask again each time.
/// On first need, Crate offers to import keys the owner already saved in his other apps (e.g. Retitle):
/// macOS shows its standard one-time "allow access" prompt for each.
@MainActor
final class Keys {
    enum Name: String, CaseIterable {
        case tmdb, tavily, omdb, setlistfm
        var title: String { ["tmdb": "TMDB", "tavily": "Tavily", "omdb": "OMDb", "setlistfm": "setlist.fm"][rawValue] ?? rawValue }
        /// Words that identify this key in another app's keychain item.
        var hints: [String] { self == .setlistfm ? ["setlist"] : [rawValue] }
    }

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

    // MARK: The shared keys file (iCloud Drive/Claude/keys.env)

    /// `CRATE_KEYS_FILE` (environment) points at another file, for testing on a scratch copy.
    nonisolated static let sharedFile = ProcessInfo.processInfo.environment["CRATE_KEYS_FILE"]
        .map { KeysFile(url: URL(fileURLWithPath: $0)) } ?? KeysFile()

    private static let sharedNames: [(file: String, key: Name)] = [
        ("TMDB_API_KEY", .tmdb), ("OMDB_API_KEY", .omdb), ("TAVILY_API_KEY", .tavily), ("SETLISTFM_API_KEY", .setlistfm),
    ]
    private var slots: [KeysFile.Slot] {
        Self.sharedNames.map { n in KeysFile.Slot(n.file, get: { self.get(n.key) ?? "" }, set: { self.set(n.key, $0) }) }
    }

    /// Fills keys Crate is missing (overwrite: false) or takes every value from the file (true). Returns the keys that changed.
    @discardableResult
    func importSharedFile(overwrite: Bool) -> [Name] {
        let changed = Self.sharedFile.importKeys(slots, overwrite: overwrite)
        if !changed.isEmpty {
            UsageJournal.shared.log("keys_imported", ["count": "\(changed.count)", "overwrite": "\(overwrite)"])
        }
        return Self.sharedNames.filter { changed.contains($0.file) }.map(\.key)
    }

    /// Writes Crate's keys into the file. Returns how many were written.
    func saveToSharedFile() throws -> Int { try Self.sharedFile.save(slots) }

    /// A hand-off file (~/Downloads/Crate/keys.local.json, never in the repo): fills missing keys, then is deleted.
    func importLocalFile() -> [Name] {
        let f = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Crate/keys.local.json")
        guard let d = try? Data(contentsOf: f), let dict = try? JSONDecoder().decode([String: String].self, from: d) else { return [] }
        var got: [Name] = []
        for (k, v) in dict {
            guard let n = Name(rawValue: k), get(n) == nil, !v.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            set(n, v); got.append(n)
        }
        try? FileManager.default.removeItem(at: f)
        return got
    }

    /// Looks for TMDB / Tavily keys in the login keychain (saved by the owner's other apps) and copies them in.
    /// Attribute listing needs no permission; reading a secret shows macOS's one-time prompt.
    func importFromKeychain() async -> [Name] {
        // Each key is looked for once (new kinds of key get their own first try).
        var tried = Set(UserDefaults.standard.stringArray(forKey: "keychainImportTriedNames") ?? [])
        if UserDefaults.standard.bool(forKey: "keychainImportTried") { tried.formUnion(["tmdb", "tavily"]) }
        let missing = Name.allCases.filter { get($0) == nil && !tried.contains($0.rawValue) }
        guard !missing.isEmpty else { return [] }
        tried.formUnion(missing.map(\.rawValue))
        UserDefaults.standard.set(Array(tried), forKey: "keychainImportTriedNames")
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
                let all = svc + " " + acct + " " + label
                return !svc.contains("crate") && name.hints.contains { all.contains($0) }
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
