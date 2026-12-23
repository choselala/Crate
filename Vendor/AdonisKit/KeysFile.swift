import Foundation

/// The one reader and writer of iCloud Drive/Claude/keys.env (format: keys-format.md beside it).
///
/// - launch / Settings opens: fill keys the app doesn't have yet (a key typed in the app wins)
/// - Settings → Import Keys File: take every value from the file
/// - Settings → Save to Keys File: write the app's keys (other lines and comments are kept)
///
/// Each app supplies its own `Slot`s, so storage (Keychain, a keys.json, a token file) stays the app's business.
public struct KeysFile: Sendable {
    public var url: URL

    public init(url: URL = AppPaths.iCloudClaude.appendingPathComponent("keys.env")) { self.url = url }

    /// One key the app uses: its name in keys.env and how the app stores it. An empty string means "not set".
    public struct Slot {
        public let name: String
        public let get: @MainActor () -> String
        public let set: @MainActor (String) -> Void
        public init(_ name: String, get: @escaping @MainActor () -> String, set: @escaping @MainActor (String) -> Void) {
            self.name = name
            self.get = get
            self.set = set
        }
        /// A key kept in the app's Keychain.
        public init(_ name: String, keychain: Keychain, account: String) {
            self.init(name, get: { keychain.read(account) }, set: { keychain.write(account, $0) })
        }
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// iCloud's old-style stub for a file that isn't downloaded: ".keys.env.icloud".
    private var placeholder: URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    /// NAME → value for every non-empty line.
    public func read() -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            // Ask for it now; it's there next time.
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            return [:]
        }
        return Self.parse(text)
    }

    public static func parse(_ text: String) -> [String: String] {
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

    /// Updates existing NAME= lines, appends new ones, keeps everything else.
    public static func merge(_ values: [String: String], into text: String?) -> String {
        var lines = (text ?? "# Format: keys-format.md (same folder)\n").components(separatedBy: "\n")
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

    /// Writes these values (NAME → value) into the file. Throws, and writes nothing, if the file is there but
    /// can't be read: rewriting it from a blank template would lose every other app's keys.
    public func write(_ values: [String: String]) throws {
        let values = values.filter { !$0.value.isEmpty }
        guard !values.isEmpty else { return }
        var old: String?
        if exists {
            old = try String(contentsOf: url, encoding: .utf8)
        } else if FileManager.default.fileExists(atPath: placeholder.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw AppError("keys.env is still downloading from iCloud. Try again in a moment.")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.merge(values, into: old).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Fills keys the app is missing (overwrite: false) or takes every value from the file (true).
    /// Returns the keys.env names that changed.
    @MainActor @discardableResult
    public func importKeys(_ slots: [Slot], overwrite: Bool) -> [String] {
        let file = read()
        var changed: [String] = []
        for slot in slots {
            guard let v = file[slot.name] else { continue }
            let current = slot.get()
            guard overwrite ? current != v : current.isEmpty else { continue }
            slot.set(v)
            changed.append(slot.name)
        }
        return changed
    }

    /// Settings → Save to Keys File. Returns how many keys were written.
    @MainActor
    public func save(_ slots: [Slot]) throws -> Int {
        var v: [String: String] = [:]
        for slot in slots { let k = slot.get(); if !k.isEmpty { v[slot.name] = k } }
        try write(v)
        return v.count
    }
}
