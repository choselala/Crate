import AppKit
import Foundation
import SystemConfiguration

/// A small, local record of how Crate gets used, so the scheduled maintenance runs can make it better.
/// One JSON object per line in iCloud Drive/Claude/Apps/Crate/usage/usage-YYYY-MM-<Mac's name>.jsonl. Each Mac
/// writes only its own file, so iCloud never has two versions to merge. The app sends nothing anywhere else.
@MainActor
final class UsageJournal {
    static let shared = UsageJournal()

    private let folder = CrateFiles.shared.appendingPathComponent("usage", isDirectory: true)
    /// The name set in System Settings → Sharing. Unlike the network host name it needs no lookup.
    private let mac = SCDynamicStoreCopyLocalHostName(nil) as String? ?? "Mac"
    /// iCloud can be slow to open a file, so writing never happens on the main thread.
    private let queue = DispatchQueue(label: "crate.usage", qos: .utility)
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    private let iso = ISO8601DateFormatter()
    private let month: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    var enabled: Bool { UserDefaults.standard.object(forKey: "usageJournal") as? Bool ?? true }

    private init() {
        let old = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Crate/usage", isDirectory: true)
        queue.async { [folder, mac] in Self.moveOldFiles(from: old, to: folder, mac: mac) }
    }

    func log(_ event: String, _ fields: [String: Any] = [:]) {
        guard enabled else { return }
        var obj: [String: Any] = ["t": iso.string(from: Date()), "v": version, "e": event]
        for (k, v) in fields { obj[k] = v }
        guard JSONSerialization.isValidJSONObject(obj),
              var line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        let file = folder.appendingPathComponent("usage-\(month.string(from: Date()))-\(mac).jsonl")
        queue.async { [line] in Self.append(line, to: file) }
    }

    /// Best effort: never interrupt the person over the journal. Only ever adds to the end, so a file that
    /// can't be opened loses this one line and nothing else.
    nonisolated private static func append(_ line: Data, to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try? h.write(contentsOf: line)
    }

    /// Until 2026-12-23 the journal lived in ~/Downloads/Crate/usage. Moves what is left there, never replacing a file.
    nonisolated private static func moveOldFiles(from old: URL, to folder: URL, mac: String) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: old.path) else { return }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names where name.hasPrefix("usage-") && name.hasSuffix(".jsonl") {
            let base = "\(name.dropLast(".jsonl".count))-\(mac)"
            var target = folder.appendingPathComponent("\(base).jsonl")
            var n = 2
            while fm.fileExists(atPath: target.path) {
                target = folder.appendingPathComponent("\(base)-\(n).jsonl")
                n += 1
            }
            try? fm.moveItem(at: old.appendingPathComponent(name), to: target)
        }
        rmdir(old.path) // only succeeds when nothing is left inside
    }
}

/// Opening an item on archive.org is the app's main outcome, so it's logged with where it came from.
@MainActor
enum Archive {
    static func open(_ d: Doc, from place: String) {
        UsageJournal.shared.log("open_web", ["id": d.id, "kind": d.kind.rawValue, "from": place])
        NSWorkspace.shared.open(d.detailsURL)
    }
}
