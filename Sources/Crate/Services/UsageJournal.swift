import AppKit
import Foundation

/// A small, local record of how Crate gets used, so the scheduled maintenance runs can make it better.
/// One JSON object per line in ~/Downloads/Crate/usage/usage-YYYY-MM.jsonl. Nothing is sent anywhere by the app.
@MainActor
final class UsageJournal {
    static let shared = UsageJournal()

    private let folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Crate/usage", isDirectory: true)
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    private let iso = ISO8601DateFormatter()
    private let month: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    var enabled: Bool { UserDefaults.standard.object(forKey: "usageJournal") as? Bool ?? true }

    func log(_ event: String, _ fields: [String: Any] = [:]) {
        guard enabled else { return }
        var obj: [String: Any] = ["t": iso.string(from: Date()), "v": version, "e": event]
        for (k, v) in fields { obj[k] = v }
        guard JSONSerialization.isValidJSONObject(obj),
              var line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        let file = folder.appendingPathComponent("usage-\(month.string(from: Date())).jsonl")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: file) {
                defer { try? h.close() }
                try h.seekToEnd()
                try h.write(contentsOf: line)
            } else {
                try line.write(to: file)
            }
        } catch {
            // Journal is best-effort; never interrupt the person over it.
        }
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
