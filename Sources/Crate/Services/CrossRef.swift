import Foundation

/// A second source of truth for one item, shown in the detail panel.
struct CrossCheck: Identifiable, Hashable, Sendable {
    var id: String { source }
    let source: String
    let text: String
    let ok: Bool?           // true = agrees, false = disagrees, nil = just information
    var url: URL? = nil
}

/// Cross-references run only when a detail panel opens (one or two cached requests), never for whole result lists.
/// Plain code does the comparing — page counts, track counts, dates — so every verdict is explainable.
enum CrossRef {
    static func checks(group: WorkGroup, doc: Doc, meta: IAClient.ItemMetadata?) async -> [CrossCheck] {
        var out: [CrossCheck] = []
        switch group.kind {
        case .movies, .video:
            if let c = film(group) { out.append(c) }
        case .texts:
            if let meta, let c = await openLibrary(meta) { out.append(c) }
        case .audio:
            if let meta, !doc.collections.contains(where: { ["georgeblood", "78rpm"].contains($0.lowercased()) }),
               let c = await musicBrainz(doc, meta) { out.append(c) }
        case .liveAudio:
            if let key = await MainActor.run(body: { Keys.shared.get(.setlistfm) }), let meta,
               let c = await setlist(doc, meta, key: key) { out.append(c) }
        default: break
        }
        if out.isEmpty || group.kind == .software, let c = await wikidata(doc.id) { out.append(c) }
        return out
    }

    // MARK: Films (already fetched during the search)

    private static func film(_ g: WorkGroup) -> CrossCheck? {
        guard g.imdbID != nil || g.realRuntime != nil else { return nil }
        var parts: [String] = []
        if let r = g.imdbRating { parts.append("IMDb \(r)") }
        if let rt = g.realRuntime { parts.append("runs \(rt.runtimeLabel)") }
        var verdict: Bool? = nil
        if let a = g.uploadRuntime, let r = g.realRuntime {
            let role = FilmRole.judge(archive: a, real: r)
            verdict = role == .feature
            parts.append("this upload is \(a.runtimeLabel)" + (role == .feature ? " — the full film" : role.map { " — \($0.label.lowercased())" } ?? ""))
        }
        return CrossCheck(source: "TMDB / IMDb", text: parts.joined(separator: " · "), ok: verdict,
                          url: g.imdbID.flatMap { URL(string: "https://www.imdb.com/title/\($0)/") })
    }

    // MARK: Books — Open Library edition vs this scan

    private static func openLibrary(_ meta: IAClient.ItemMetadata) async -> CrossCheck? {
        let olid = meta.fields["openlibrary_edition"]?.string
        let isbn = meta.fields["isbn"]?.strings.first?.filter { $0.isNumber || $0 == "X" }
        let url: URL?
        if let olid, olid.hasPrefix("OL") { url = URL(string: "https://openlibrary.org/books/\(olid).json") }
        else if let isbn, isbn.count >= 10 { url = URL(string: "https://openlibrary.org/isbn/\(isbn).json") }
        else { return nil }
        guard let url, let json = try? await Net.shared.json(URLRequest(url: url), cacheFor: 30 * .day) else { return nil }
        let pages = json["number_of_pages"]?.int
        let publisher = json["publishers"]?.strings.first
        let date = json["publish_date"]?.string
        let key = json["key"]?.string
        var parts = [pages.map { "\($0) pages" }, publisher, date].compactMap { $0 }
        var ok: Bool? = nil
        if let pages, pages > 0, let images = meta.fields["imagecount"]?.int, images > 0 {
            // Scans add covers, endpapers and blanks; a shortfall means missing pages.
            if Double(images) < Double(pages) * 0.85 { ok = false; parts.append("this scan has only \(images) page images — may be incomplete") }
            else { ok = true; parts.append("this scan has \(images) page images — complete") }
        }
        guard !parts.isEmpty else { return nil }
        return CrossCheck(source: "Open Library", text: parts.joined(separator: " · "), ok: ok,
                          url: key.flatMap { URL(string: "https://openlibrary.org\($0)") })
    }

    // MARK: Albums — MusicBrainz release vs the tracks here

    private static func musicBrainz(_ d: Doc, _ meta: IAClient.ItemMetadata) async -> CrossCheck? {
        guard !d.creator.isEmpty else { return nil }
        let title = d.title.replacingOccurrences(of: "\\(.*?\\)|\\[.*?\\]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let artist = d.creator.components(separatedBy: ",").first ?? d.creator
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/release/")!
        c.queryItems = [URLQueryItem(name: "query", value: "release:\"\(SearchPlan.escape(title))\" AND artist:\"\(SearchPlan.escape(artist))\""),
                        URLQueryItem(name: "fmt", value: "json"), URLQueryItem(name: "limit", value: "5")]
        var req = URLRequest(url: c.url!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let json = try? await Net.shared.json(req, cacheFor: 30 * .day),
              let rel = json["releases"]?.array?.first(where: { ($0["score"]?.int ?? 0) >= 90 }) else { return nil }
        let tracks = rel["track-count"]?.int
        let year = rel["date"]?.string.map { String($0.prefix(4)) }
        let here = audioTracks(meta)
        var parts = [tracks.map { "\($0) tracks" }, year].compactMap { $0 }
        var ok: Bool? = nil
        if let tracks, here > 0 {
            ok = tracks == here
            parts.append(ok == true ? "matches the \(here) tracks here" : "\(here) tracks here")
        }
        return CrossCheck(source: "MusicBrainz", text: parts.joined(separator: " · "), ok: ok,
                          url: rel["id"]?.string.flatMap { URL(string: "https://musicbrainz.org/release/\($0)") })
    }

    // MARK: Live shows — setlist.fm for that date

    private static func setlist(_ d: Doc, _ meta: IAClient.ItemMetadata, key: String) async -> CrossCheck? {
        let parts = d.date.prefix(10).split(separator: "-")
        guard parts.count == 3, !d.creator.isEmpty else { return nil }
        var c = URLComponents(string: "https://api.setlist.fm/rest/1.0/search/setlists")!
        c.queryItems = [URLQueryItem(name: "artistName", value: d.creator.components(separatedBy: ",").first),
                        URLQueryItem(name: "date", value: "\(parts[2])-\(parts[1])-\(parts[0])")]
        var req = URLRequest(url: c.url!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        guard let json = try? await Net.shared.json(req, cacheFor: 30 * .day),
              let s = json["setlist"]?.array?.first else { return nil }
        let venue = [s["venue"]?["name"]?.string, s["venue"]?["city"]?["name"]?.string].compactMap { $0 }.joined(separator: ", ")
        let songs = (s["sets"]?["set"]?.array ?? []).flatMap { $0["song"]?.array ?? [] }.compactMap { $0["name"]?.string }
        let here = audioTracks(meta)
        var text = [venue.isEmpty ? nil : venue, songs.isEmpty ? nil : "\(songs.count) songs"].compactMap { $0 }
        var ok: Bool? = nil
        if !songs.isEmpty, here > 0 {
            ok = here >= songs.count - 1
            text.append(ok == true ? "\(here) tracks here — complete" : "only \(here) tracks here")
        }
        return CrossCheck(source: "setlist.fm", text: text.joined(separator: " · "), ok: ok,
                          url: s["url"]?.string.flatMap(URL.init(string:)))
    }

    // MARK: Anything — Wikidata items that cite this archive.org identifier (P724)

    private static func wikidata(_ id: String) async -> CrossCheck? {
        guard id.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { return nil }
        let sparql = """
            SELECT ?item ?itemLabel ?typeLabel ?platformLabel ?date WHERE { ?item wdt:P724 "\(id)" . \
            OPTIONAL { ?item wdt:P31 ?type } OPTIONAL { ?item wdt:P400 ?platform } OPTIONAL { ?item wdt:P577 ?date } \
            SERVICE wikibase:label { bd:serviceParam wikibase:language "en,fr,de" } } LIMIT 1
            """
        var c = URLComponents(string: "https://query.wikidata.org/sparql")!
        c.queryItems = [URLQueryItem(name: "query", value: sparql), URLQueryItem(name: "format", value: "json")]
        var req = URLRequest(url: c.url!)
        req.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
        guard let json = try? await Net.shared.json(req, cacheFor: 14 * .day),
              let b = json["results"]?["bindings"]?.array?.first else { return nil }
        let label = b["itemLabel"]?["value"]?.string
        let type = b["typeLabel"]?["value"]?.string
        let platform = b["platformLabel"]?["value"]?.string
        let year = b["date"]?["value"]?.string.map { String($0.prefix(4)) }
        let text = [label, type, platform, year].compactMap { $0 }.joined(separator: " · ")
        guard !text.isEmpty else { return nil }
        return CrossCheck(source: "Wikidata", text: text, ok: true, url: b["item"]?["value"]?.string.flatMap(URL.init(string:)))
    }

    /// Distinct audio tracks in an item (originals if present, else the MP3 set).
    private static func audioTracks(_ m: IAClient.ItemMetadata) -> Int {
        let audio = m.files.filter { f in ["flac", "mp3", "shorten", "wave", "ogg vorbis"].contains { f.format.lowercased().contains($0) } }
        let originals = audio.filter { $0.source == "original" }
        let set = originals.isEmpty ? audio.filter { $0.format.lowercased().contains("vbr mp3") } : originals
        let names = Set(set.map { ($0.name as NSString).deletingPathExtension.lowercased() })
        return names.count
    }
}
