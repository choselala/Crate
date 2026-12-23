import Foundation
import Observation
import AppKit

/// Downloads files from archive.org into ~/Downloads/Crate Downloads/<identifier>/ with live progress.
@MainActor @Observable
final class Downloader: NSObject {
    struct Job: Identifiable, Hashable {
        let id: Int                 // stable job number (a retry gets a new URLSession task, same job)
        let identifier: String
        let title: String
        let file: String
        var received: Int64 = 0
        var expected: Int64
        var state: State = .queued
        var destination: URL?
        var attempt = 0             // tries started so far
        enum State: Hashable { case queued, running, retrying(String), done, failed(String), cancelled }
        var fraction: Double { expected > 0 ? Double(received) / Double(expected) : 0 }
        /// Still on its way (counts toward the sidebar badge).
        var isActive: Bool { switch state { case .queued, .running, .retrying: true; default: false } }
    }

    /// Files downloading at once; the rest wait their turn here instead of timing out in URLSession's queue.
    static let maxConcurrent = 3
    /// Automatic tries per file (first try included) and the wait before each retry.
    static let maxAttempts = 4
    static let retryDelays: [Double] = [5, 20, 60]

    private(set) var jobs: [Job] = []
    var activeCount: Int { jobs.filter(\.isActive).count }
    var failedCount: Int { jobs.filter { if case .failed = $0.state { true } else { false } }.count }

    private(set) var folder: URL = {
        if let p = UserDefaults.standard.string(forKey: "downloadFolder") { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Crate Downloads")
    }()

    func setFolder(_ url: URL) {
        folder = url
        UserDefaults.standard.set(url.path, forKey: "downloadFolder")
    }

    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private var tasks: [Int: URLSessionDownloadTask] = [:]   // job id → current task
    @ObservationIgnored private var jobForTask: [Int: Int] = [:]                 // task id → job id
    @ObservationIgnored private var resumeData: [Int: Data] = [:]                // job id → where to pick up
    @ObservationIgnored private var nextID = 1

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.httpAdditionalHeaders = ["User-Agent": IAClient.userAgent]
        cfg.httpMaximumConnectionsPerHost = Self.maxConcurrent
        // archive.org can sit quiet a while before the first byte. CRATE_DL_TIMEOUT (seconds, environment) forces
        // early timeouts, for testing the retry path.
        cfg.timeoutIntervalForRequest = ProcessInfo.processInfo.environment["CRATE_DL_TIMEOUT"].flatMap(Double.init) ?? 120
        cfg.timeoutIntervalForResource = 60 * 60 * 24
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }

    func download(identifier: String, title: String, files: [IAClient.IAFile]) {
        for f in files where !jobs.contains(where: { $0.identifier == identifier && $0.file == f.name && $0.isActive }) {
            jobs.insert(Job(id: nextID, identifier: identifier, title: title, file: f.name, expected: f.size), at: 0)
            nextID += 1
        }
        pump()
    }

    /// Starts queued jobs (oldest first) while there is a free slot.
    private func pump() {
        var running = jobs.filter { $0.state == .running }.count
        for job in jobs.reversed() where job.state == .queued {
            guard running < Self.maxConcurrent else { break }
            start(job.id)
            running += 1
        }
    }

    private func start(_ id: Int) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: id) { task = session.downloadTask(withResumeData: data) }
        else { task = session.downloadTask(with: IAClient.downloadURL(job.identifier, job.file)) }
        tasks[id] = task
        jobForTask[task.taskIdentifier] = id
        update(id) { $0.state = .running; $0.attempt += 1 }
        task.resume()
    }

    func cancel(_ job: Job) {
        tasks[job.id]?.cancel()
        tasks[job.id] = nil
        resumeData[job.id] = nil
        update(job.id) { $0.state = .cancelled }
        pump()
    }

    /// Manual retry (the row's Retry button): a fresh set of automatic tries.
    func retry(_ job: Job) {
        update(job.id) { $0.state = .queued; $0.attempt = 0 }
        pump()
    }

    func retryFailed() {
        for job in jobs { if case .failed = job.state { update(job.id) { $0.state = .queued; $0.attempt = 0 } } }
        pump()
    }

    func reveal(_ job: Job) {
        if let d = job.destination { NSWorkspace.shared.activateFileViewerSelecting([d]) }
    }

    func clearFinished() { jobs.removeAll { !$0.isActive } }

    fileprivate func update(_ id: Int, _ change: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    fileprivate func job(forTask taskID: Int) -> Int? { jobForTask[taskID] }

    fileprivate func finished(_ id: Int, at tmp: URL) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        let dir = folder.appendingPathComponent(job.identifier, isDirectory: true)
        let dest = dir.appendingPathComponent(job.file)
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.moveItem(at: tmp, to: dest)
            update(id) { $0.state = .done; $0.destination = dest; $0.received = max($0.received, $0.expected) }
            UsageJournal.shared.log("download", ["id": job.identifier, "file": job.file, "ok": true, "attempts": job.attempt])
        } catch {
            update(id) { $0.state = .failed(error.localizedDescription) }
        }
        tasks[id] = nil
        pump()
    }

    /// A try failed: wait and go again (keeping the bytes already fetched when the server allows it),
    /// unless the error is permanent or the tries are used up.
    fileprivate func failed(_ id: Int, message: String, transient: Bool, resume: Data?) {
        tasks[id] = nil
        guard let job = jobs.first(where: { $0.id == id }), job.state == .running else { pump(); return }
        if transient, job.attempt < Self.maxAttempts {
            if let resume { resumeData[id] = resume }
            let delay = Self.retryDelays[min(job.attempt - 1, Self.retryDelays.count - 1)]
            update(id) { $0.state = .retrying("\(message) — trying again (\(job.attempt + 1) of \(Self.maxAttempts))…") }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, let j = self.jobs.first(where: { $0.id == id }), case .retrying = j.state else { return }
                self.update(id) { $0.state = .queued }
                self.pump()
            }
        } else {
            resumeData[id] = resume
            update(id) { $0.state = .failed(job.attempt > 1 ? "\(message) (after \(job.attempt) tries)" : message) }
            UsageJournal.shared.log("download", ["id": job.identifier, "file": job.file, "ok": false, "attempts": job.attempt, "error": message])
        }
        pump()
    }
}

extension Downloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let tid = downloadTask.taskIdentifier
        MainActor.assumeIsolated {
            guard let id = job(forTask: tid) else { return }
            update(id) {
                $0.received = totalBytesWritten
                if totalBytesExpectedToWrite > 0 { $0.expected = totalBytesExpectedToWrite }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let tid = downloadTask.taskIdentifier
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        // The temp file vanishes when this method returns, so move it aside synchronously first.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.moveItem(at: location, to: keep)
        MainActor.assumeIsolated {
            guard let id = job(forTask: tid) else { return }
            if (200..<300).contains(code) { finished(id, at: keep); return }
            try? FileManager.default.removeItem(at: keep)
            // 403/404/410 won't change on a retry; server hiccups (408, 429, 5xx) usually do.
            let transient = code == 408 || code == 429 || code >= 500
            failed(id, message: code == 403 ? "Stream-only or restricted (403)" : "HTTP \(code)", transient: transient, resume: nil)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let ns = error as NSError
        guard ns.code != NSURLErrorCancelled else { return }   // the user's Cancel
        let tid = task.taskIdentifier
        let message = error.localizedDescription
        let resume = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        // Bad URL / file-system problems won't fix themselves; network trouble usually does.
        let permanent: Set<Int> = [NSURLErrorBadURL, NSURLErrorUnsupportedURL, NSURLErrorCannotCreateFile,
                                   NSURLErrorCannotWriteToFile, NSURLErrorNoPermissionsToReadFile, NSURLErrorFileDoesNotExist]
        MainActor.assumeIsolated {
            guard let id = job(forTask: tid) else { return }
            failed(id, message: message, transient: !permanent.contains(ns.code), resume: resume)
        }
    }
}
