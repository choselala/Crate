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
        /// Only with `Behavior.reportsSignedOut`.
        case signedOut(String, app: String)
        /// Only with `Behavior.retries` off: the first "slow down" answer, with its Retry-After in seconds.
        case slowDown(String, retryAfter: TimeInterval?, app: String)
        public var errorDescription: String? {
            switch self {
            case .http(let code, let host): "\(host) answered \(code)"
            case .paused(let host, let secs, let app): "\(host) asked \(app) to slow down; paused for \(secs) s"
            case .botCheck(let host, let app): "\(host) showed a bot check; \(app) paused it for 30 min instead of retrying"
            case .signedOut(let host, let app): "\(host) signed \(app) out"
            case .slowDown(let host, _, let app): "\(host) asked \(app) to slow down"
            }
        }
    }

    /// How cautious the client is. `standard` suits open APIs; `signedIn` suits sites the user has an account on.
    public struct Behavior: Sendable {
        /// Requests per second for a site without its own rate.
        public var defaultRate: Double = 4
        /// Timeouts, 5xx and "slow down" are tried up to three times. Off: every request is sent once, and
        /// "slow down" pauses the site for its Retry-After (5 min without one, 1 h at most); plain 403s never pause it.
        public var retries = true
        /// Any HTML page where JSON was expected is a bot check, not only one with the usual words.
        public var anyHTMLIsBotCheck = false
        /// A 401, or landing on a sign-in page where JSON was expected, is `NetError.signedOut`; the site isn't paused.
        public var reportsSignedOut = false
        /// Off: cookies are neither kept nor sent, unless a request carries its own Cookie header.
        public var cookies = true

        public init() {}
        public static let standard = Behavior()
        public static let signedIn: Behavior = {
            var b = Behavior()
            b.defaultRate = 1
            b.retries = false
            b.anyHTMLIsBotCheck = true
            b.reportsSignedOut = true
            b.cookies = false
            return b
        }()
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
    private let cacheDir: URL?
    private let behavior: Behavior

    /// - appName: used in error messages.
    /// - rates: requests per second, per site; 4 for any other site.
    /// - cacheDir: where `cacheFor:` answers are kept; nil keeps none.
    /// - behavior: retries, bot checks, sign-outs and cookies.
    /// - siteKey: host → the name its rate, pauses and health are kept under, for a site with many hosts.
    /// - expectsJSON: requests whose answer should be JSON, so an HTML page may be a bot check.
    public init(appName: String, userAgent: String, rates: [String: Double], cacheDir: URL?,
                behavior: Behavior = .standard,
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
        self.behavior = behavior
        if let cacheDir { try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true) }
        if !behavior.cookies {
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
        }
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

    /// The answer with its status and headers, for conditional requests (a 304 is returned, not thrown). Never cached
    /// by `cacheFor:` or shared between callers, so a request's own headers always count.
    /// - expectJSON: overrides `expectsJSON` for this request.
    public func response(_ request: URLRequest, expectJSON: Bool? = nil) async throws -> (Data, HTTPURLResponse) {
        try await perform(request, expectJSON: expectJSON ?? expectsJSON(request), allowNotModified: true)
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
        try await perform(request, expectJSON: expectsJSON(request), allowNotModified: false).0
    }

    private func perform(_ request: URLRequest, expectJSON: Bool, allowNotModified: Bool) async throws -> (Data, HTTPURLResponse) {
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
                if behavior.retries, attempt < 2, (error as? URLError)?.code == .timedOut || (error as? URLError)?.code == .networkConnectionLost {
                    try await Task.sleep(for: .seconds(delay)); delay *= 2; continue
                }
                throw error
            }
            guard let http = resp as? HTTPURLResponse else {
                bump(host) { $0.failed += 1; $0.lastError = "HTTP 0" }
                throw NetError.http(0, host)
            }
            let code = http.statusCode
            if (200..<300).contains(code) || code == 304 && allowNotModified {
                if behavior.reportsSignedOut, expectJSON, Self.looksLikeHTML(data, http), Self.looksLikeSignIn(http.url) {
                    throw signedOut(host, code)
                }
                if isBotCheck(data, http, expectingJSON: expectJSON) { throw tripBotCheck(host) }
                strikes[host] = 0
                bump(host) { $0.ok += 1 }
                return (data, http)
            }
            if code == 401, behavior.reportsSignedOut { throw signedOut(host, code) }
            if code == 429 || code == 503 {
                bump(host) { $0.slowed += 1 }
                let asked = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                if !behavior.retries {
                    pausedUntil[host] = Date().addingTimeInterval(min(asked ?? 300, 3600))
                    journal(host, code)
                    throw NetError.slowDown(host, retryAfter: asked, app: appName)
                }
                let retryAfter = asked ?? delay * 2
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
                // Standard: a challenge page counts even where JSON wasn't expected; its words are specific enough.
                if isBotCheck(data, http, expectingJSON: behavior.anyHTMLIsBotCheck ? expectJSON : true) { throw tripBotCheck(host) }
                strikes[host, default: 0] += 1
                if behavior.retries, strikes[host, default: 0] >= 3 { pausedUntil[host] = Date().addingTimeInterval(600) }
                throw NetError.http(code, host)
            }
            if behavior.retries, code >= 500, attempt < 2 {
                bump(host) { $0.failed += 1; $0.lastError = "HTTP \(code)" }
                try await Task.sleep(for: .seconds(delay)); delay *= 2; continue
            }
            bump(host) { $0.failed += 1; $0.lastError = "HTTP \(code)" }
            if code == 401 || code == 432 || code == 402 { journal(host, code) }
            throw NetError.http(code, host)
        }
        throw NetError.http(0, host)
    }

    private func signedOut(_ host: String, _ code: Int) -> NetError {
        bump(host) { $0.failed += 1; $0.lastError = "signed out" }
        journal(host, code)
        return .signedOut(host, app: appName)
    }

    private func isBotCheck(_ data: Data, _ http: HTTPURLResponse, expectingJSON: Bool) -> Bool {
        behavior.anyHTMLIsBotCheck ? expectingJSON && Self.looksLikeHTML(data, http)
            : Self.looksLikeBotCheck(data, http, expectingJSON: expectingJSON)
    }

    private func tripBotCheck(_ host: String) -> NetError {
        bump(host) { $0.botChecks += 1 }
        pausedUntil[host] = Date().addingTimeInterval(1800)
        journal(host, -1)
        return .botCheck(host, app: appName)
    }

    /// Spaces requests to one site evenly at its allowed rate.
    private func waitForSlot(_ host: String) async throws {
        let rate = rates[host] ?? behavior.defaultRate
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

    /// By content type, or by the first bytes when a site mislabels its page.
    static func looksLikeHTML(_ data: Data, _ resp: HTTPURLResponse) -> Bool {
        if resp.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/html") == true { return true }
        let head = String(decoding: data.prefix(256), as: UTF8.self).lowercased()
        return head.contains("<!doctype html") || head.contains("<html")
    }

    /// The address a request ended up at after redirects.
    static func looksLikeSignIn(_ url: URL?) -> Bool {
        let u = url?.absoluteString.lowercased() ?? ""
        return u.contains("/login") || u.contains("signin") || u.contains("accounts.google.com")
    }

    private static func key(_ r: URLRequest) -> String {
        var s = (r.httpMethod ?? "GET") + " " + (r.url?.absoluteString ?? "")
        if let b = r.httpBody { s += " " + String(decoding: b, as: UTF8.self) }
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func readCache(_ key: String, ttl: TimeInterval) -> Data? {
        guard let f = cacheDir?.appendingPathComponent(key) else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
              let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < ttl else { return nil }
        return try? Data(contentsOf: f)
    }

    private func writeCache(_ key: String, _ data: Data) {
        if let cacheDir { try? data.write(to: cacheDir.appendingPathComponent(key), options: .atomic) }
    }
}
