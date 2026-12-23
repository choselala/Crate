import AdonisKit
import Foundation
import Observation
import AppKit

/// One-click updates from GitHub Releases, like Chrome or ChatGPT:
/// nothing in the toolbar until a newer release exists, then "Restart to Update" (download, verify, swap, ~1 s relaunch).
/// Checks GitHub every 5 minutes (with If-None-Match, so unchanged answers are free) and on the check-now signal.
@MainActor @Observable
final class Updater {
    static let repo = "choselala/crate"

    enum Phase: Equatable {
        case idle, checking, upToDate, available, downloading, installing
        case failed(String)
    }

    struct Release: Equatable {
        var version: String
        var build: Int
        var notes: String
        var zipURL: URL
        var size: Int64
    }

    private(set) var phase: Phase = .idle
    private(set) var latest: Release?
    private(set) var progress: Double = 0
    private(set) var lines: [String] = []
    private(set) var lastChecked: Date?
    var isFailed: Bool { if case .failed = phase { return true }; return false }

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    let currentBuild = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0

    @ObservationIgnored private var started = false
    /// ETag of the last releases/latest answer: a 304 doesn't count against GitHub's 60 requests/hour per IP
    /// (all three Macs share one IP, each checking every 5 minutes).
    @ObservationIgnored private var etag: String?
    /// Set by the main window: true when no search or download is running (for the check-now "install" signal).
    @ObservationIgnored var isIdle: () -> Bool = { true }
    /// Set by the main window: the search to re-run after relaunching.
    @ObservationIgnored var resumeQuery: () -> String = { "" }
    @ObservationIgnored private var autoInstall = false
    @ObservationIgnored private var triggerSeen = Date.distantPast

    /// "Check now" signal shared by all of Adam's apps: a script touches this file (over ssh);
    /// every app sees it within a second (file watch; 60 s fallback) and checks right away. Text containing "install" = install once idle.
    static let triggerFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AppUpdates/check-now")
    static func triggerDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: triggerFile.path))?[.modificationDate] as? Date
    }
    static func triggerWantsInstall() -> Bool {
        ((try? String(contentsOf: triggerFile, encoding: .utf8)) ?? "").lowercased().contains("install")
    }

    var isBusy: Bool { phase == .downloading || phase == .installing }

    /// Checks shortly after launch and then every 5 minutes; watches the check-now file in real time
    /// (plus a 60 s fallback, which also drives the idle auto-install).
    func start() {
        guard !started else { return }
        started = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            while true {
                await check()
                try? await Task.sleep(for: .seconds(5 * 60))
            }
        }
        triggerSeen = Self.triggerDate() ?? Date()
        watchTrigger()
        Task {
            while true {
                try? await Task.sleep(for: .seconds(60))
                await triggerChanged()
                if autoInstall, phase == .available, isIdle() {
                    autoInstall = false
                    await install(resumeQuery: resumeQuery())
                }
            }
        }
    }

    /// The signal file changed (or the minute timer asks): check GitHub now if it's newer than the last one seen.
    func triggerChanged() async {
        guard let d = Self.triggerDate(), d > triggerSeen else { return }
        triggerSeen = d
        autoInstall = Self.triggerWantsInstall()
        await check()
        if autoInstall, phase == .available, isIdle() {
            autoInstall = false
            await install(resumeQuery: resumeQuery())
        }
    }

    /// Real time: watch the check-now file itself (a folder watch misses `echo > file`), so a ping after a push
    /// (the shared git hook → ping-all-macs.sh) lights up Restart to Update within seconds.
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    private func watchTrigger() {
        watcher?.cancel(); watcher = nil
        let f = Self.triggerFile
        if !FileManager.default.fileExists(atPath: f.path) {
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("check\n".utf8).write(to: f)
            triggerSeen = Self.triggerDate() ?? Date()
        }
        let fd = open(f.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            let ev = src?.data ?? []
            let gone = ev.contains(.delete) || ev.contains(.rename)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                if gone { self?.watchTrigger() }   // replaced: watch the new file
                await self?.triggerChanged()
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    /// "Check for Updates…" and Check Now: always asks GitHub (still with the ETag).
    func check() async {
        guard !isBusy, phase != .checking else { return }
        // Keep "Restart to Update" on screen while re-checking; only quiet states show "Checking…".
        if phase != .available { phase = .checking }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!,
                             cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue(IAClient.userAgent, forHTTPHeaderField: "User-Agent")
        if let etag { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let http = resp as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            if code == 304 { settle(); lastChecked = Date(); return }   // nothing new: keep the last known result
            if code == 404 { phase = .upToDate; lastChecked = Date(); return }   // no releases yet
            guard code == 200 else { throw URLError(.badServerResponse) }
            let json = try JSONDecoder().decode(JSONValue.self, from: data)
            let tag = (json["tag_name"]?.text ?? "v0").trimmingCharacters(in: CharacterSet(charactersIn: "v"))
            let build = Int(tag.split(separator: ".").last ?? "0") ?? 0
            let asset = (json["assets"]?.array ?? []).first { $0["name"]?.text == "Crate.zip" }
            guard let urlString = asset?["browser_download_url"]?.text, let url = URL(string: urlString) else {
                phase = .upToDate; lastChecked = Date(); return
            }
            latest = Release(version: tag, build: build, notes: json["body"]?.text ?? "",
                             zipURL: url, size: Int64(asset?["size"]?.int ?? 0))
            etag = http?.value(forHTTPHeaderField: "ETag")
            lastChecked = Date()
            settle()
        } catch {
            // Offline or rate-limited: stay quiet, try again in 5 minutes.
            if latest == nil { phase = .idle } else { settle() }
        }
    }

    /// Phase from the last known release.
    private func settle() {
        let cur = currentBuild
        phase = latest.map { $0.build > cur ? Phase.available : Phase.upToDate } ?? .upToDate
    }

    /// Downloads, verifies and swaps in the new build, then relaunches into the same search.
    func install(resumeQuery: String) async {
        guard !isBusy else { return }
        // Always install the newest build, even if a newer one appeared since the last check.
        lines = ["Checking for the newest build…"]
        await check()
        guard let rel = latest, rel.build > currentBuild else { return }
        lines = []
        progress = 0
        phase = .downloading
        say("Downloading Crate \(rel.version) from GitHub…")
        do {
            var req = URLRequest(url: rel.zipURL)
            req.setValue(IAClient.userAgent, forHTTPHeaderField: "User-Agent")
            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
            let expected = max(resp.expectedContentLength, rel.size)
            var data = Data()
            data.reserveCapacity(Int(max(expected, 1)))
            var buffer = [UInt8]()
            buffer.reserveCapacity(65_536)
            for try await b in bytes {
                buffer.append(b)
                if buffer.count == 65_536 {
                    data.append(contentsOf: buffer); buffer.removeAll(keepingCapacity: true)
                    if expected > 0 { progress = min(Double(data.count) / Double(expected), 1) * 0.85 }
                }
            }
            data.append(contentsOf: buffer)
            say("Downloaded \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))")

            phase = .installing
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("crate-update-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = work.appendingPathComponent("Crate.zip")
            try data.write(to: zip)
            progress = 0.88

            say("Unpacking…")
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
            let newApp = work.appendingPathComponent("Crate.app")
            guard FileManager.default.fileExists(atPath: newApp.path) else { throw UpdateError("The download had no Crate.app inside") }
            progress = 0.93

            say("Checking the app's signature…")
            try run("/usr/bin/codesign", ["--verify", "--deep", newApp.path])
            progress = 0.96

            let target = installTarget()
            say("Installing to \(target.deletingLastPathComponent().path)…")
            UserDefaults.standard.set(resumeQuery, forKey: "resumeQuery")
            try relaunch(replacing: target, with: newApp)
            progress = 1
            say("Restarting into the new version…")
            try? await Task.sleep(for: .milliseconds(400))
            NSApp.terminate(nil)
        } catch {
            phase = .failed(error.localizedDescription)
            say("Update failed: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    /// Builds from the project folder move to /Applications on their first update; installed copies update in place.
    private func installTarget() -> URL {
        let here = Bundle.main.bundleURL
        if here.path.hasPrefix("/Applications/") { return here }
        return URL(fileURLWithPath: "/Applications/Crate.app")
    }

    /// A tiny detached script waits for this process to quit, swaps the bundle, and opens the new one.
    private func relaunch(replacing target: URL, with newApp: URL) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        #!/bin/bash
        while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done
        T="\(target.path)"; N="\(newApp.path)"
        rm -rf "$T.old"
        [ -d "$T" ] && mv "$T" "$T.old"
        if mv "$N" "$T"; then rm -rf "$T.old"; else mv "$T.old" "$T"; fi
        xattr -dr com.apple.quarantine "$T" 2>/dev/null
        open "$T"
        """
        let url = newApp.deletingLastPathComponent().appendingPathComponent("swap.sh")
        try script.write(to: url, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        p.arguments = ["/bin/bash", url.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw UpdateError("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(msg.prefix(200))")
        }
    }

    private func say(_ s: String) {
        lines.append(s)
    }

    struct UpdateError: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }
}
