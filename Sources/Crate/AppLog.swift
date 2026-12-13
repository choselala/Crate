import Foundation

/// One log for every Adonis app, written where Claude can read it directly.
///
///     iCloud Drive/Claude/Logs/<App>/<yyyy-MM-dd>.jsonl
///
/// WHY HERE: Application Support is invisible to Claude, so every debugging round trip used to
/// mean Adam screenshotting the app or pasting terminal output. iCloud syncs to every Mac and
/// Claude can read it, so a run on the M4 is readable without anyone copying anything.
///
/// VERBOSE BY DESIGN. `start()` also redirects stdout and stderr into the same file, so every
/// print, NSLog, Swift runtime warning and crash message is captured without needing a logging
/// call added at each site. Set SORTER_LOG=0 (or <APP>_LOG=0) in the environment to disable.
public enum AppLog {

    public static let app: String =
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
        ?? ProcessInfo.processInfo.processName

    public static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Claude/Logs", isDirectory: true)
            .appendingPathComponent(app, isDirectory: true)
    }

    public static var fileURL: URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return dir.appendingPathComponent("\(f.string(from: Date())).jsonl")
    }

    private static let queue = DispatchQueue(label: "adonis.applog")
    private static var started = false

    private static var enabled: Bool {
        let key = app.uppercased().replacingOccurrences(of: " ", with: "_") + "_LOG"
        if let v = ProcessInfo.processInfo.environment[key] { return v != "0" }
        return true
    }

    /// Call once, as early as possible. Safe to call more than once.
    public static func start() {
        queue.sync {
            guard !started, enabled else { return }
            started = true
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            // Everything the process prints lands in the same file as the structured lines.
            let path = fileURL.path
            setvbuf(stdout, nil, _IOLBF, 0)
            setvbuf(stderr, nil, _IOLBF, 0)
            freopen(path, "a", stdout)
            freopen(path, "a", stderr)

            NSSetUncaughtExceptionHandler { ex in
                AppLog.write(["e": "crash", "name": ex.name.rawValue,
                              "reason": ex.reason ?? "",
                              "stack": ex.callStackSymbols.prefix(25).joined(separator: " | ")])
            }
        }
        let v = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let s = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        log("launch", ["version": "\(s) (\(v))",
                       "macos": ProcessInfo.processInfo.operatingSystemVersionString,
                       "host": ProcessInfo.processInfo.hostName])
    }

    public static func log(_ event: String, _ fields: [String: Any] = [:]) {
        var o = fields
        o["e"] = event
        write(o)
    }

    /// Use for anything that went wrong. These are what Claude reads first.
    public static func error(_ event: String, _ message: String, _ fields: [String: Any] = [:]) {
        var o = fields
        o["e"] = event
        o["level"] = "error"
        o["msg"] = message
        write(o)
    }

    private static func write(_ fields: [String: Any]) {
        guard enabled else { return }
        var o = fields
        o["t"] = ISO8601DateFormatter().string(from: Date())
        o["app"] = app
        // JSONSerialization throws on values it cannot encode, which would silently drop the
        // line — the one thing a log must never do. Anything odd is described instead.
        let safe = o.mapValues { v -> Any in
            JSONSerialization.isValidJSONObject([v]) ? v : String(describing: v)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: safe, options: [.sortedKeys])
        else { return }
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = fileURL
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            h.seekToEndOfFile()
            h.write(data + Data("\n".utf8))
            try? h.close()
        }
    }
}
