import Foundation

/// Thin client for archive.org's public, key-free read APIs.
struct IAClient: Sendable {
    static let userAgent = "Crate/0.1 (personal macOS app)"

    enum IAError: LocalizedError {
        case http(Int, String)
        case api(String)
        var errorDescription: String? {
            switch self {
            case .http(let code, let url): "archive.org answered \(code) for \(url)"
            case .api(let msg): "archive.org: \(msg)"
            }
        }
    }

    let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.httpAdditionalHeaders = ["User-Agent": IAClient.userAgent]
        cfg.timeoutIntervalForRequest = 30
        cfg.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        cfg.requestCachePolicy = .useProtocolCachePolicy
        return URLSession(configuration: cfg)
    }()

    // MARK: Advanced Search — relevance-ranked, Lucene syntax, up to 10,000 results per query

    struct SearchPage: Sendable { var total: Int; var docs: [Doc] }

    func advancedSearch(_ q: String, rows: Int, sort: String? = nil) async throws -> SearchPage {
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        var items = [URLQueryItem(name: "q", value: q)]
        items += Doc.searchFields.map { URLQueryItem(name: "fl[]", value: $0) }
        if let sort { items.append(URLQueryItem(name: "sort[]", value: sort)) }
        items += [
            URLQueryItem(name: "rows", value: String(rows)),
            URLQueryItem(name: "page", value: "1"),
            URLQueryItem(name: "output", value: "json"),
        ]
        c.queryItems = items
        let json = try await getJSON(c.url!)
        if let err = json["error"]?.string { throw IAError.api(err) }
        let resp = json["response"]
        let docs = (resp?["docs"]?.array ?? []).compactMap { $0.object.flatMap(Doc.init) }
        return SearchPage(total: resp?["numFound"]?.int ?? docs.count, docs: docs)
    }

    /// Looks up many identifiers at once (used to put titles on full-text hits).
    func docs(for identifiers: [String]) async throws -> [Doc] {
        guard !identifiers.isEmpty else { return [] }
        let ids = identifiers.prefix(100).map { "\"\($0)\"" }.joined(separator: " OR ")
        return try await advancedSearch("identifier:(\(ids))", rows: identifiers.count).docs
    }

    // MARK: Full-text search — inside OCR'd books and magazines

    struct TextHit: Sendable { var identifier: String; var snippets: [String] }

    func fullText(_ phrase: String, size: Int = 60) async throws -> [TextHit] {
        var req = URLRequest(url: URL(string: "https://be-api.us.archive.org/ia-pub-fts-api")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["q": "!L \(phrase)", "size": String(size), "from": "0", "scroll": false]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let json = try await sendJSON(req)
        DebugLog.shared.record("fts", json)
        let hits = json["hits"]?["hits"]?.array ?? []
        return hits.compactMap { hit in
            // The hit shape isn't documented; look for the identifier wherever it lives.
            let id = hit["fields"]?["identifier"]?.string
                ?? hit["_source"]?["identifier"]?.string
                ?? hit["_id"]?.string.map { String($0.split(separator: "/").first ?? Substring($0)) }
            guard let id else { return nil }
            var snippets: [String] = []
            if let hl = hit["highlight"]?.object {
                snippets = hl.values.flatMap(\.strings)
            }
            snippets = snippets.map { Doc.plain($0) }.filter { !$0.isEmpty }
            return TextHit(identifier: id, snippets: Array(snippets.prefix(3)))
        }
    }

    // MARK: Metadata — an item's files and full metadata

    struct IAFile: Identifiable, Hashable, Sendable {
        var name: String
        var format: String
        var size: Int64
        var source: String      // "original" or "derivative"
        var length: String      // duration, when present
        var isPrivate: Bool     // stream-only / restricted
        var title: String = ""  // track title, for audio
        var track: String = ""  // track number, for audio
        var id: String { name }

        /// Duration in seconds from "5921.34" or "01:38:41".
        var seconds: Double? {
            if let d = Double(length) { return d }
            let parts = length.split(separator: ":").compactMap { Double($0) }
            guard !parts.isEmpty else { return nil }
            return parts.reduce(0) { $0 * 60 + $1 }
        }
    }

    struct ItemMetadata: Sendable {
        var identifier: String
        var files: [IAFile]
        var fields: [String: JSONValue]
        var isRestricted: Bool { files.contains(where: \.isPrivate) && !files.contains { !$0.isPrivate && IAClient.isMediaFormat($0.format) } }
    }

    func metadata(_ identifier: String) async throws -> ItemMetadata {
        let url = URL(string: "https://archive.org/metadata/\(identifier)")!
        let json = try await getJSON(url)
        let files: [IAFile] = (json["files"]?.array ?? []).compactMap { f in
            guard let name = f["name"]?.string else { return nil }
            return IAFile(
                name: name,
                format: f["format"]?.string ?? "",
                size: Int64(f["size"]?.int ?? 0),
                source: f["source"]?.string ?? "",
                length: f["length"]?.string ?? "",
                isPrivate: f["private"]?.string == "true",
                title: f["title"]?.string ?? "",
                track: f["track"]?.string ?? ""
            )
        }
        return ItemMetadata(identifier: identifier, files: files, fields: json["metadata"]?.object ?? [:])
    }

    static func downloadURL(_ identifier: String, _ file: String) -> URL {
        let path = file.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        return URL(string: "https://archive.org/download/\(identifier)/\(path)")!
    }

    static func isMediaFormat(_ f: String) -> Bool {
        let l = f.lowercased()
        return ["mp4", "mpeg", "h.264", "matroska", "ogg", "mp3", "flac", "wave", "pdf", "epub", "djvu", "zip", "iso", "cbz", "cbr"].contains { l.contains($0) }
    }

    // MARK: Plumbing — polite retries on 429 / 5xx

    private func getJSON(_ url: URL) async throws -> JSONValue {
        try await sendJSON(URLRequest(url: url))
    }

    private func sendJSON(_ request: URLRequest) async throws -> JSONValue {
        var delay: UInt64 = 800_000_000
        for attempt in 0..<3 {
            let (data, resp) = try await session.data(for: request)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                return try JSONDecoder().decode(JSONValue.self, from: data)
            }
            if (code == 429 || code >= 500) && attempt < 2 {
                try await Task.sleep(nanoseconds: delay)
                delay *= 2
                continue
            }
            throw IAError.http(code, request.url?.absoluteString ?? "")
        }
        throw IAError.http(0, request.url?.absoluteString ?? "")
    }
}

/// Keeps the last raw response per endpoint so undocumented shapes can be inspected (Debug menu).
final class DebugLog: @unchecked Sendable {
    static let shared = DebugLog()
    private let lock = NSLock()
    private var last: [String: JSONValue] = [:]
    func record(_ key: String, _ value: JSONValue) { lock.lock(); last[key] = value; lock.unlock() }
    func dump(_ key: String) -> String {
        lock.lock(); defer { lock.unlock() }
        guard let v = last[key] else { return "(nothing yet)" }
        return String(describing: v).prefix(20_000).description
    }
}
