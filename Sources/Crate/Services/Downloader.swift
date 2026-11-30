import Foundation
import Observation
import AppKit

/// Downloads files from archive.org into ~/Downloads/Crate/<identifier>/ with live progress.
@MainActor @Observable
final class Downloader: NSObject {
    struct Job: Identifiable, Hashable {
        let id: Int                 // task identifier
        let identifier: String
        let title: String
        let file: String
        var received: Int64 = 0
        var expected: Int64
        var state: State = .running
        var destination: URL?
        enum State: Hashable { case running, done, failed(String), cancelled }
        var fraction: Double { expected > 0 ? Double(received) / Double(expected) : 0 }
    }

    private(set) var jobs: [Job] = []
    var activeCount: Int { jobs.filter { $0.state == .running }.count }

    private(set) var folder: URL = {
        if let p = UserDefaults.standard.string(forKey: "downloadFolder") { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Crate Downloads")
    }()

    func setFolder(_ url: URL) {
        folder = url
        UserDefaults.standard.set(url.path, forKey: "downloadFolder")
    }

    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private var tasks: [Int: URLSessionDownloadTask] = [:]

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.httpAdditionalHeaders = ["User-Agent": IAClient.userAgent]
        cfg.httpMaximumConnectionsPerHost = 3
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }

    func download(identifier: String, title: String, files: [IAClient.IAFile]) {
        for f in files where !jobs.contains(where: { $0.identifier == identifier && $0.file == f.name && $0.state == .running }) {
            let task = session.downloadTask(with: IAClient.downloadURL(identifier, f.name))
            jobs.insert(Job(id: task.taskIdentifier, identifier: identifier, title: title, file: f.name, expected: f.size), at: 0)
            tasks[task.taskIdentifier] = task
            task.resume()
        }
    }

    func cancel(_ job: Job) {
        tasks[job.id]?.cancel()
        update(job.id) { $0.state = .cancelled }
    }

    func reveal(_ job: Job) {
        if let d = job.destination { NSWorkspace.shared.activateFileViewerSelecting([d]) }
    }

    func clearFinished() { jobs.removeAll { $0.state != .running } }

    fileprivate func update(_ id: Int, _ change: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    fileprivate func finished(_ id: Int, at tmp: URL) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        let dir = folder.appendingPathComponent(job.identifier, isDirectory: true)
        let dest = dir.appendingPathComponent(job.file)
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.moveItem(at: tmp, to: dest)
            update(id) { $0.state = .done; $0.destination = dest; $0.received = max($0.received, $0.expected) }
            UsageJournal.shared.log("download", ["id": job.identifier, "file": job.file, "ok": true])
        } catch {
            update(id) { $0.state = .failed(error.localizedDescription) }
        }
        tasks[id] = nil
    }
}

extension Downloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        MainActor.assumeIsolated {
            update(id) {
                $0.received = totalBytesWritten
                if totalBytesExpectedToWrite > 0 { $0.expected = totalBytesExpectedToWrite }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        // The temp file vanishes when this method returns, so move it aside synchronously first.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.moveItem(at: location, to: keep)
        MainActor.assumeIsolated {
            if code == 200 { finished(id, at: keep) }
            else { update(id) { $0.state = .failed(code == 403 ? "Stream-only or restricted (403)" : "HTTP \(code)") } }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as NSError).code != NSURLErrorCancelled else { return }
        let id = task.taskIdentifier
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            update(id) { $0.state = .failed(message) }
        }
    }
}
