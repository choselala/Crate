import CryptoKit
import Foundation

/// One polite, well-identified client for every web request an app makes:
/// - names itself honestly (Wikidata and MusicBrainz refuse anonymous clients),
/// - keeps each site under its own request rate,
/// - backs off when a site says "slow down" (429 / 503, honouring Retry-After),
/// - pauses a site entirely after repeated refusals or a bot-check page; a bot check is never retried,
/// - remembers answers that don't change on disk,
/// - shares one request when the same URL is asked for twice at once.
///
/// `HTTP` is the simpler client: pacing and backoff only.
public actor PoliteNet {
    /// A site slowed or refused a request; `code` is the HTTP status, -1 for a bot check. For the app's usage log.
    public struct Pushback: Sendable {
        public let host: String, code: Int, slowed: Int, refused: Int, botChecks: Int
    }

    public enum NetError: LocalizedError {
        case http(Int, String)
        case paused(String, Int, app: String)
        case botCheck(String, app: String)
        public var errorDescription: String? {
            switch self {
            case .http(let code, let host): "\(host) answered \(code)"
            case .paused(let host, let secs, let app): "\(host) asked \(app) to slow down; paused for \(secs) s"
            case .botCheck(let host, let app): "\(host) showed a bot check; \(app) paused it for 30 min instead of retrying"
            }
        }
    }

    private struct SiteHealth { var ok = 0, slowed = 0, refused = 0, failed = 0, botChecks = 0, lastError = "" }

    private var nextSlot: [String: Date] = [:]
    private var pausedUntil: [String: Date] = [:]
    private var strikes: [String: Int] = [:]
    private var health: [String: SiteHealth] = [:]
    private var inFlight: [String: Task<Data, Error>] = [:]

    private let appName: String
    private let rates: [String: Double]
    private let siteKey: @Sendable (String) -> String
    private let expectsJSON: @Sendable (URLRequest) -> Bool
    private let onPushback: @Sendable (Pushback) -> Void
    private let session: URLSession
    private let cacheDir: URL

    /// - appName: used in error messages.
    /// - rates: requests per second, per site; 4 for any other site.
    /// - cacheDir: where `cacheFor:` answers are kept.
    /// - siteKey: host → the name its rate, pauses and health are kept under, for a site with many hosts.
    /// - expectsJSON: requests whose answer should be JSON, so an HTML page may be a bot check.
    public init(appName: String, userAgent: String, rates: [String: Double], cacheDir: URL,
                configuration: URLSessionConfiguration = .default,
                siteKey: @escaping @Sendable (String) -> String = { $0 },
                expectsJSON: @escaping @Sendable (URLRequest) -> Bool = PoliteNet.usuallyJSON,
                onPushback: @escaping @Sendable (Pushback) -> Void = { _ in }) {
        self.appName = appName
        self.rates = rates
        self.siteKey = siteKey
        self.expectsJSON = expectsJSON
        self.onPushback = onPushback
        self.cacheDir = cacheDir
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept-Encoding": "gzip, deflate, br"]
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        configuration.requestCachePolicy = .useProtocolCachePolicy
        session = URLSession(configuration: configuration)
    }

    // MARK: Public

    /// Fetches data. `cacheFor` keeps successful answers on disk for that long (use for things that rarely change).
    public func data(_ request: URLRequest, cacheFor ttl: TimeInterval? = nil) async throws -> Data {
        let key = Self.key(request)
        if let ttl, let cached = readCache(key, ttl: ttl) { return cached }
        if let running = inFlight[key] { return try await running.value }
        let task = Task { try await self.send(request) }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let data = try await task.value
        if ttl != nil { writeCache(key, data) }
        return data
    }

    public func get(_ url: URL, headers: [String: String] = [:], cacheFor ttl: TimeInterval? = nil) async throws -> Data {
        var r = URLRequest(url: url)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return try await data(r, cacheFor: ttl)
    }

    public func json(_ request: URLRequest, cacheFor ttl: TimeInterval? = nil) async throws -> JSONValue {
        try JSONValue.parse(try await data(request, cacheFor: ttl))
    }

    /// One line per site for a Settings → Debug view.
    public func healthReport() -> String {
        health.sorted { $0.key < $1.key }.map { host, h in
            var line = "\(host): \(h.ok) ok"
            if h.slowed > 0 { line += " · \(h.slowed) slowed" }
            if h.refused > 0 { line += " · \(h.refused) refused" }
            if h.failed > 0 { line += " · \(h.failed) failed" }
            if !h.lastError.isEmpty { line += " (last: \(h.lastError))" }
            if h.botChecks > 0 { line += " · \(h.botChecks) bot checks" }
            if let p = pausedUntil[host], p > Date() { line += " · paused \(Int(p.timeIntervalSinceNow)) s" }
            return line
        }.joined(separator: "\n")
    }

    // MARK: Sending

    private func send(_ request: URLRequest) async throws -> Data {
        let host = siteKey(request.url?.host ?? "")
        var delay: Double = 1
        for attempt in 0..<3 {
            if let until = pausedUntil[host], until > Date() {
                throw NetError.paused(host, Int(until.timeIntervalSinceNow.rounded(.up)), app: appName)
            }
            try await waitForSlot(host)
            let (data, resp): (Data, URLResponse)
            do {
                (data, resp) = try await session.data(for: request)
            } catch {
                bump(host) { $0.failed += 1; $0.lastError = (error as? URLError).map { "network \($0.code.rawValue)" } ?? "network" }
                if attempt < 2, (error as? URLError)?.code == .timedOut || (error as? URLError)?.code == .networkConnectionLost {
                    try await Task.sleep(for: .seconds(delay)); delay *= 2; continue
                }
                throw error
            }
            let http = resp as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            if (200..<300).contains(code) {
                if Self.looksLikeBotCheck(data, http, expectingJSON: expectsJSON(request)) {
                    return try tripBotCheck(host)
                }
                strikes[host] = 0
                bump(host) { $0.ok += 1 }
                return data
            }
            if code == 429 || code == 503 {
                bump(host) { $0.slowed += 1 }
                let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? delay * 2
                let wait = min(max(retryAfter, 1), 120)
                strikes[host, default: 0] += 1
                journal(host, code)
                if strikes[host, default: 0] >= 4 {
                    pausedUntil[host] = Date().addingTimeInterval(300)
                    throw NetError.paused(host, 300, app: appName)
                }
                if attempt < 2 { try await Task.sleep(for: .seconds(wait)); delay *= 2; continue }
                pausedUntil[host] = Date().addingTimeInterval(wait)
                throw NetError.paused(host, Int(wait), app: appName)
            }
            if code == 403 {
                bump(host) { $0.refused += 1; $0.lastError = "HTTP 403" }
                journal(host, code)
                if Self.looksLikeBotCheck(data, http, expectingJSON: true) { return try tripBotCheck(host) }
                strikes[host, default: 0] += 1
                if strikes[host, default: 0] >= 3 { pausedUntil[host] = Date().addingTimeInterval(600) }
                throw NetError.http(code, host)
            }
            if code >= 500, attempt < 2 {
                bump(host) { $0.failed += 1; $0.lastError = "HTTP \(code)" }
                try await Task.sleep(for: .seconds(delay)); delay *= 2; continue
            }
            bump(host) { $0.failed += 1; $0.lastError = "HTTP \(code)" }
            if code == 401 || code == 432 || code == 402 { journal(host, code) }
            throw NetError.http(code, host)
        }
        throw NetError.http(0, host)
    }

    private func tripBotCheck(_ host: String) throws -> Data {
        bump(host) { $0.botChecks += 1 }
        pausedUntil[host] = Date().addingTimeInterval(1800)
        journal(host, -1)
        throw NetError.botCheck(host, app: appName)
    }

    /// Spaces requests to one site evenly at its allowed rate.
    private func waitForSlot(_ host: String) async throws {
        let rate = rates[host] ?? 4
        let now = Date()
        let slot = max(now, nextSlot[host] ?? now)
        nextSlot[host] = slot.addingTimeInterval(1 / rate)
        let wait = slot.timeIntervalSince(now)
        if wait > 0.001 { try await Task.sleep(for: .seconds(wait)) }
    }

    private func bump(_ host: String, _ f: (inout SiteHealth) -> Void) {
        var h = health[host] ?? SiteHealth()
        f(&h)
        health[host] = h
    }

    private func journal(_ host: String, _ code: Int) {
        let h = health[host] ?? SiteHealth()
        onPushback(Pushback(host: host, code: code, slowed: h.slowed, refused: h.refused, botChecks: h.botChecks))
    }

    // MARK: Helpers

    /// The common signs of a JSON API in a request.
    @Sendable public static func usuallyJSON(_ r: URLRequest) -> Bool {
        let u = r.url?.absoluteString ?? ""
        return u.contains("output=json") || u.contains("format=json") || u.contains("fmt=json") || u.contains("api.")
            || r.value(forHTTPHeaderField: "Accept")?.contains("json") == true
    }

    /// Cloudflare-style challenge pages: HTML where JSON was expected, with the usual tell-tale words.
    static func looksLikeBotCheck(_ data: Data, _ resp: HTTPURLResponse?, expectingJSON: Bool) -> Bool {
        let type = resp?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard expectingJSON, type.contains("text/html") else { return false }
        let head = String(decoding: data.prefix(4000), as: UTF8.self).lowercased()
        return ["captcha", "cf-challenge", "just a moment", "attention required", "are you a robot", "verify you are human"]
            .contains { head.contains($0) }
    }

    private static func key(_ r: URLRequest) -> String {
        var s = (r.httpMethod ?? "GET") + " " + (r.url?.absoluteString ?? "")
        if let b = r.httpBody { s += " " + String(decoding: b, as: UTF8.self) }
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func readCache(_ key: String, ttl: TimeInterval) -> Data? {
        let f = cacheDir.appendingPathComponent(key)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
              let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < ttl else { return nil }
        return try? Data(contentsOf: f)
    }

    private func writeCache(_ key: String, _ data: Data) {
        try? data.write(to: cacheDir.appendingPathComponent(key), options: .atomic)
    }
}
