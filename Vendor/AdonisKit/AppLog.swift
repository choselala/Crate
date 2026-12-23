import Foundation

/// One log for every Adonis app, written where Claude can read it directly.
///
///     iCloud Drive/Claude/Logs/<App>/<yyyy-MM-dd>.jsonl
///
/// WHY HERE: Application Support is invisible to Claude, so every debugging round trip used to
/// mean a screenshot or pasted terminal output. iCloud syncs to every Mac and Claude can read
/// it, so a run on one Mac is readable from another without anyone copying anything.
///
/// Nothing happens until the app calls `start()`. VERBOSE BY DESIGN: by default `start()` also
/// redirects stdout and stderr into the same file, so every print, NSLog, Swift runtime warning
/// and crash message is captured without a logging call at each site (`captureOutput: false`
/// keeps them on the terminal). Set <APP>_LOG=0 in the environment (e.g. CRATE_LOG=0) to turn
/// the log off.
///
/// Separate from `Journal`, the private usage log.
public enum AppLog {

    public static let app: String =
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
        ?? ProcessInfo.processInfo.processName

    /// The folder holding every app's logs. Only tests change it.
    nonisolated(unsafe) public static var root: URL = AppPaths.iCloudClaude.appendingPathComponent("Logs", isDirectory: true)

    public static var dir: URL { root.appendingPathComponent(app, isDirectory: true) }

    public static var fileURL: URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return dir.appendingPathComponent("\(f.string(from: Date())).jsonl")
    }

    private static let queue = DispatchQueue(label: "adonis.applog")
    nonisolated(unsafe) private static var started = false

    private static var enabled: Bool {
        let key = app.uppercased().replacingOccurrences(of: " ", with: "_") + "_LOG"
        if let v = ProcessInfo.processInfo.environment[key] { return v != "0" }
        return true
    }

    /// Call once, as early as possible. Safe to call more than once.
    public static func start(captureOutput: Bool = true) {
        var first = false
        queue.sync {
            guard !started, enabled else { return }
            started = true
            first = true
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            if captureOutput {
                // Everything the process prints lands in the same file as the structured lines.
                let path = fileURL.path
                setvbuf(stdout, nil, _IOLBF, 0)
                setvbuf(stderr, nil, _IOLBF, 0)
                freopen(path, "a", stdout)
                freopen(path, "a", stderr)
            }

            NSSetUncaughtExceptionHandler { ex in
                // Synchronous: the process ends as soon as this returns.
                AppLog.write(["e": "crash", "name": ex.name.rawValue,
                              "reason": ex.reason ?? "",
                              "stack": ex.callStackSymbols.prefix(25).joined(separator: " | ")], wait: true)
            }
        }
        guard first else { return }
        let v = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let s = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        log("launch", ["version": "\(s) (\(v))",
                       "macos": ProcessInfo.processInfo.operatingSystemVersionString,
                       "host": hostName])
    }

    /// This Mac's own name, straight from the kernel. Not `ProcessInfo.hostName`: that asks the
    /// network, and on a slow lookup it held the main thread at launch for 30 seconds or more.
    private static var hostName: String {
        var b = [CChar](repeating: 0, count: 256)
        guard gethostname(&b, b.count - 1) == 0 else { return "" }
        return String(cString: b)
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

    /// Waits until everything logged so far is on disk.
    public static func flush() { queue.sync {} }

    private static func write(_ fields: [String: Any], wait: Bool = false) {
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
        let append = {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = fileURL
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            // The throwing calls: the old ones raise an exception Swift can't catch when iCloud
            // (or a full disk) refuses the write, and the app dies over a log line.
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data + Data("\n".utf8))
            try? h.close()
        }
        // A crash line is written right here, not through the queue: the crash may have come from
        // inside a queued write, and waiting on it would hang.
        if wait { append() } else { queue.async(execute: append) }
    }
}
