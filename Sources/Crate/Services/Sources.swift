import Foundation

/// TMDB: posters, backdrops, canonical titles and running times, to confirm and dress archive.org's film uploads.
struct TMDB: Sendable {
    let key: String

    struct Match: Sendable, Hashable {
        var id: Int
        var title: String
        var year: Int?
        var poster: URL?
        var backdrop: URL?
    }

    private func request(_ path: String, _ query: [URLQueryItem] = []) -> URLRequest {
        var c = URLComponents(string: "https://api.themoviedb.org/3/\(path)")!
        var items = query
        let bearer = key.hasPrefix("eyJ")      // v4 read token vs v3 api key
        if !bearer { items.append(URLQueryItem(name: "api_key", value: key)) }
        c.queryItems = items.isEmpty ? nil : items
        var req = URLRequest(url: c.url!)
        if bearer { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 12
        return req
    }

    private func img(_ path: String?, _ size: String) -> URL? {
        path.flatMap { URL(string: "https://image.tmdb.org/t/p/\(size)\($0)") }
    }

    private func match(from first: JSONValue, fallbackTitle: String) -> Match {
        Match(id: first["id"]?.int ?? 0, title: first["title"]?.string ?? fallbackTitle,
              year: first["release_date"]?.string.flatMap { Int($0.prefix(4)) },
              poster: img(first["poster_path"]?.string, "w500"),
              backdrop: img(first["backdrop_path"]?.string, "w1280"))
    }

    func match(title: String, year: Int?) async -> Match? {
        var items = [URLQueryItem(name: "query", value: title), URLQueryItem(name: "include_adult", value: "false")]
        if let year { items.append(URLQueryItem(name: "year", value: String(year))) }
        guard let json = try? await Net.shared.json(request("search/movie", items), cacheFor: 30 * .day),
              let first = json["results"]?.array?.first else { return nil }
        let m = match(from: first, fallbackTitle: title)
        // Only accept a close title match, so a wrong film never dresses a card.
        guard Grouper.normalize(m.title) == Grouper.normalize(title)
                || Grouper.normalize(m.title).hasPrefix(Grouper.normalize(title))
                || Grouper.normalize(title).hasPrefix(Grouper.normalize(m.title)) else { return nil }
        if let year, let y = m.year, abs(year - y) > 1 { return nil }
        return m
    }

    /// Exact lookup from an IMDb id (from Wikidata), no title guessing.
    func find(imdb: String) async -> Match? {
        guard let json = try? await Net.shared.json(request("find/\(imdb)", [URLQueryItem(name: "external_source", value: "imdb_id")]), cacheFor: 30 * .day),
              let first = json["movie_results"]?.array?.first else { return nil }
        return match(from: first, fallbackTitle: "")
    }

    /// Running time (minutes) and IMDb id.
    func details(_ id: Int) async -> (runtime: Double?, imdb: String?) {
        guard let json = try? await Net.shared.json(request("movie/\(id)"), cacheFor: 30 * .day) else { return (nil, nil) }
        let rt = json["runtime"]?.int.flatMap { $0 > 0 ? Double($0) : nil }
        let imdb = json["imdb_id"]?.string.flatMap { $0.hasPrefix("tt") ? $0 : nil }
        return (rt, imdb)
    }
}

/// OMDb: the IMDb rating (and a second opinion on running time), looked up by exact IMDb id.
struct OMDb: Sendable {
    let key: String

    struct Info: Sendable { var rating: String?; var runtime: Double?; var title: String?; var year: Int? }

    func info(imdb: String) async -> Info? {
        var c = URLComponents(string: "https://www.omdbapi.com/")!
        c.queryItems = [URLQueryItem(name: "i", value: imdb), URLQueryItem(name: "apikey", value: key)]
        var req = URLRequest(url: c.url!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // Ratings drift slowly; a week keeps the daily quota untouched in normal use.
        guard let json = try? await Net.shared.json(req, cacheFor: 7 * .day), json["Response"]?.string != "False" else { return nil }
        func clean(_ v: JSONValue?) -> String? { v?.string.flatMap { $0 == "N/A" ? nil : $0 } }
        return Info(rating: clean(json["imdbRating"]),
                    runtime: clean(json["Runtime"]).flatMap(Doc.minutes),
                    title: clean(json["Title"]),
                    year: clean(json["Year"]).flatMap { Int($0.prefix(4)) })
    }
}

/// Wikidata: many archive.org films are linked by their identifier (property P724), with their IMDb id (P345).
/// One batched query answers for a whole page of results.
enum Wikidata {
    static func imdbIDs(forArchive ids: [String]) async -> [String: String] {
        let clean = ids.filter { $0.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil }.prefix(120)
        guard !clean.isEmpty else { return [:] }
        let values = clean.map { "\"\($0)\"" }.joined(separator: " ")
        let sparql = "SELECT ?ia ?imdb WHERE { VALUES ?ia { \(values) } ?item wdt:P724 ?ia . ?item wdt:P345 ?imdb . }"
        // POST: a page of identifiers makes the query too long for a URL.
        var req = URLRequest(url: URL(string: "https://query.wikidata.org/sparql")!)
        req.httpMethod = "POST"
        var body = URLComponents()
        body.queryItems = [URLQueryItem(name: "query", value: sparql), URLQueryItem(name: "format", value: "json")]
        req.httpBody = body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 25
        guard let json = try? await Net.shared.json(req, cacheFor: 14 * .day) else { return [:] }
        var out: [String: String] = [:]
        for b in json["results"]?["bindings"]?.array ?? [] {
            if let ia = b["ia"]?["value"]?.string, let tt = b["imdb"]?["value"]?.string, tt.hasPrefix("tt") { out[ia] = tt }
        }
        return out
    }
}

/// Tavily web search limited to archive.org: finds badly-catalogued items the way Google does.
struct Tavily: Sendable {
    let key: String

    func archiveIdentifiers(_ query: String) async -> [String] {
        var req = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15
        let body: [String: Any] = ["query": query, "max_results": 10, "include_domains": ["archive.org"], "api_key": key]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        // A day's cache: the same search twice shouldn't spend two credits.
        guard let json = try? await Net.shared.json(req, cacheFor: .day) else { return [] }
        let urls = (json["results"]?.array ?? []).compactMap { $0["url"]?.string }
        var ids: [String] = []
        for u in urls {
            guard let r = u.range(of: "archive.org/details/") else { continue }
            let rest = u[r.upperBound...]
            let id = String(rest.split(whereSeparator: { "/?#".contains($0) }).first ?? "")
            if !id.isEmpty, !ids.contains(id) { ids.append(id) }
        }
        return ids
    }
}

/// Is this upload the film itself, or a trailer, newsreel or clip? Words first, then running time.
enum FilmRole: String, Sendable, Hashable {
    case feature, trailer, newsreel, clip, excerpt

    var label: String {
        switch self {
        case .feature: "Full film"
        case .trailer: "Trailer"
        case .newsreel: "Newsreel"
        case .clip: "Clip"
        case .excerpt: "Partial"
        }
    }
    var isExtra: Bool { self != .feature }

    static func fromTitle(_ title: String) -> FilmRole? {
        let t = title.lowercased()
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if has("\\b(trailers?|teasers?|previews?|coming attractions)\\b") { return .trailer }
        if has("\\b(newsreels?|news ?reel|movietone|pathé news|pathe news|universal news|hearst metrotone|telenews)\\b") { return .newsreel }
        if has("\\b(clips?|excerpts?|scenes? from|reel \\d|outtakes?|bloopers?|behind the scenes|making of)\\b") { return .clip }
        return nil
    }

    /// Compares the upload's length with the film's real running time.
    static func judge(archive a: Double, real r: Double) -> FilmRole? {
        guard a > 0, r > 0 else { return nil }
        if abs(a - r) <= max(8, 0.12 * r) { return .feature }
        if a < min(15, 0.4 * r) { return .clip }
        if a < 0.8 * r { return .excerpt }
        return nil       // longer than the film: often with intros or extras; leave it alone
    }
}

extension Double {
    /// 119 → "1h59", 3.8 → "3m48s"... kept short for badges.
    var runtimeLabel: String {
        if self >= 60 { return "\(Int(self) / 60)h\(String(format: "%02d", Int(self) % 60))" }
        if self >= 10 { return "\(Int(self.rounded())) min" }
        let s = Int((self * 60).rounded())
        return "\(s / 60)m\(String(format: "%02d", s % 60))s"
    }
}
