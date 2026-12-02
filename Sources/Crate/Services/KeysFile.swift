import Foundation

/// One key file for all of the owner's apps: iCloud Drive/Claude/keys.env (format: keys-format.md beside it).
/// Adapted from Retitle's KeysFile.swift; Crate's own store (`Keys`, keys.json) stays the source the app reads,
/// so Crate keeps working without the file.
///   • launch / Settings opens: fill keys Crate doesn't have yet (a key typed in Crate always wins)
///   • Settings → Import keys file: take every value from the file
///   • Settings → Save to keys file: write Crate's keys into the file (other lines and comments kept)
enum KeysFile {
    /// `CRATE_KEYS_FILE` (environment) points at another file, for testing on a scratch copy.
    nonisolated(unsafe) static var url = ProcessInfo.processInfo.environment["CRATE_KEYS_FILE"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Claude/keys.env")

    /// File name → Crate's key.
    static let names: [(file: String, key: Keys.Name)] = [
        ("TMDB_API_KEY", .tmdb), ("OMDB_API_KEY", .omdb), ("TAVILY_API_KEY", .tavily), ("SETLISTFM_API_KEY", .setlistfm),
    ]

    /// NAME → value for every non-empty line.
    static func read() -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            // iCloud placeholder (".keys.env.icloud"): ask for it now, it's there next time
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            return [:]
        }
        return parse(text)
    }

    static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let name = line[..<eq].trimmingCharacters(in: .whitespaces).uppercased()
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, let l = value.last, (f == "\"" && l == "\"") || (f == "'" && l == "'") {
                value = String(value.dropFirst().dropLast())
            }
            if !name.isEmpty, !value.isEmpty { out[name] = value }
        }
        return out
    }

    /// Fills keys Crate is missing (overwrite: false) or takes every value from the file (true). Returns the keys that changed.
    @MainActor @discardableResult
    static func importKeys(overwrite: Bool) -> [Keys.Name] {
        let file = read()
        var changed: [Keys.Name] = []
        for (name, key) in names {
            guard let v = file[name] else { continue }
            let current = Keys.shared.get(key)
            guard overwrite ? current != v : current == nil else { continue }
            Keys.shared.set(key, v)
            changed.append(key)
        }
        if !changed.isEmpty {
            UsageJournal.shared.log("keys_imported", ["count": "\(changed.count)", "overwrite": "\(overwrite)"])
        }
        return changed
    }

    /// Writes these values (NAME → value) into the file: updates existing lines, appends new ones, keeps everything else.
    static func write(_ values: [String: String]) throws {
        let values = values.filter { !$0.value.isEmpty }
        guard !values.isEmpty else { return }
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? "# Format: keys-format.md (same folder)\n"
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try merge(old, values).write(to: url, atomically: true, encoding: .utf8)
    }

    static func merge(_ text: String, _ values: [String: String]) -> String {
        var lines = text.components(separatedBy: "\n")
        var done = Set<String>()
        for i in lines.indices {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { continue }
            let name = t[..<eq].trimmingCharacters(in: .whitespaces).uppercased()
            if let v = values[name] { lines[i] = "\(name)=\(v)"; done.insert(name) }
        }
        if lines.last == "" { lines.removeLast() }
        for (name, v) in values.sorted(by: { $0.key < $1.key }) where !done.contains(name) { lines.append("\(name)=\(v)") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Settings → Save to keys file: Crate's keys. Returns how many were written.
    @MainActor
    static func saveAppKeys() throws -> Int {
        var v: [String: String] = [:]
        for (name, key) in names { if let k = Keys.shared.get(key) { v[name] = k } }
        try write(v)
        return v.count
    }
}
