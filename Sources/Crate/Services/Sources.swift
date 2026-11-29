import Foundation

/// TMDB: posters, backdrops and canonical film titles, to confirm and dress archive.org's film uploads.
struct TMDB: Sendable {
    let key: String

    struct Match: Sendable, Hashable {
        var id: Int
        var title: String
        var year: Int?
        var poster: URL?
        var backdrop: URL?
    }

    func match(title: String, year: Int?) async -> Match? {
        var c = URLComponents(string: "https://api.themoviedb.org/3/search/movie")!
        var items = [URLQueryItem(name: "query", value: title), URLQueryItem(name: "include_adult", value: "false")]
        if let year { items.append(URLQueryItem(name: "year", value: String(year))) }
        let bearer = key.hasPrefix("eyJ")      // v4 read token vs v3 api key
        if !bearer { items.append(URLQueryItem(name: "api_key", value: key)) }
        c.queryItems = items
        var req = URLRequest(url: c.url!)
        if bearer { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.timeoutInterval = 12
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let first = json["results"]?.array?.first else { return nil }
        let found = first["title"]?.string ?? title
        // Only accept a close title match, so a wrong film never dresses a card.
        guard Grouper.normalize(found) == Grouper.normalize(title)
                || Grouper.normalize(found).hasPrefix(Grouper.normalize(title))
                || Grouper.normalize(title).hasPrefix(Grouper.normalize(found)) else { return nil }
        let y = first["release_date"]?.string.flatMap { Int($0.prefix(4)) }
        if let year, let y, abs(year - y) > 1 { return nil }
        func img(_ path: String?, _ size: String) -> URL? {
            path.flatMap { URL(string: "https://image.tmdb.org/t/p/\(size)\($0)") }
        }
        return Match(id: first["id"]?.int ?? 0, title: found, year: y,
                     poster: img(first["poster_path"]?.string, "w500"),
                     backdrop: img(first["backdrop_path"]?.string, "w1280"))
    }
}

/// Tavily web search limited to archive.org: finds badly-catalogued items the way Google does.
struct Tavily: Sendable {
    let key: String

    func archiveIdentifiers(_ query: String) async -> [String] {
        var req = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15
        let body: [String: Any] = ["query": query, "max_results": 10, "include_domains": ["archive.org"], "api_key": key]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return [] }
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
