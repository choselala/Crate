import Foundation

/// One archive.org item as returned by search.
struct Doc: Identifiable, Hashable, Sendable {
    let id: String              // archive.org identifier
    var title: String
    var creator: String
    var date: String            // as given, e.g. "1977-05-08" or "1968"
    var year: Int?
    var mediatype: String
    var collections: [String]
    var downloads: Int
    var subjects: [String]
    var description: String
    var languages: [String]
    var formats: [String]
    var itemSize: Int64
    var venue: String
    var coverage: String
    var source: String
    var runtime: String          // as catalogued: "1:59:07", "119 min", "00:03:47"…
    var kind: MediaKind
    /// Full-text matches, when the item came from full-text search.
    var snippets: [String] = []
    /// Also found by a web search of archive.org.
    var viaWeb = false

    static let searchFields = [
        "identifier", "title", "creator", "date", "year", "mediatype", "collection",
        "downloads", "subject", "description", "language", "format", "item_size",
        "venue", "coverage", "source", "runtime",
    ]

    init?(_ d: [String: JSONValue]) {
        guard let id = d["identifier"]?.string,
              let mt = d["mediatype"]?.string else { return nil }
        let collections = d["collection"]?.strings ?? []
        guard let kind = MediaKind.classify(mediatype: mt, collections: collections) else { return nil }
        self.id = id
        self.title = d["title"]?.string ?? id
        self.creator = (d["creator"]?.strings ?? []).joined(separator: ", ")
        self.date = d["date"]?.string ?? ""
        self.year = d["year"]?.int ?? Int(String((d["date"]?.string ?? "").prefix(4)))
        self.mediatype = mt
        self.collections = collections
        self.downloads = d["downloads"]?.int ?? 0
        self.subjects = d["subject"]?.strings.flatMap { $0.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) } } ?? []
        self.description = Doc.plain(d["description"]?.strings.joined(separator: " ") ?? "")
        self.languages = d["language"]?.strings ?? []
        self.formats = d["format"]?.strings ?? []
        self.itemSize = Int64(d["item_size"]?.int ?? 0)
        self.venue = d["venue"]?.string ?? ""
        self.coverage = d["coverage"]?.string ?? ""
        self.source = (d["source"]?.strings ?? []).joined(separator: " ")
        self.runtime = d["runtime"]?.string ?? ""
        self.kind = kind
    }

    var detailsURL: URL { URL(string: "https://archive.org/details/\(id)")! }
    var thumbnailURL: URL { URL(string: "https://archive.org/services/img/\(id)")! }

    var isSoundboard: Bool {
        let s = (source + " " + id + " " + title).lowercased()
        return s.contains("sbd") || s.contains("soundboard")
    }

    var isMatrix: Bool { (source + " " + id).lowercased().contains("matrix") || (source + " " + id).lowercased().contains("mtx") }

    /// Software archive.org can run in the browser (its emulated software libraries).
    var runsInBrowser: Bool {
        kind == .software && collections.contains { c in
            let l = c.lowercased()
            return l.hasPrefix("softwarelibrary") || l.contains("internetarcade") || l.contains("consolelivingroom")
                || l.hasPrefix("msdos_") || l.contains("_msdos") || l.contains("win3x") || l.contains("apple_ii")
        }
    }

    /// Running time in minutes, from the catalogue's free-form runtime field.
    var runtimeMinutes: Double? { Doc.minutes(runtime) }

    static func minutes(_ raw: String) -> Double? {
        let s = raw.lowercased().trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if s.contains(":") {
            let p = s.components(separatedBy: CharacterSet(charactersIn: "0123456789:").inverted).joined()
                .split(separator: ":").compactMap { Double($0) }
            if p.count == 3 { return p[0] * 60 + p[1] + p[2] / 60 }
            if p.count == 2 { return p[0] + p[1] / 60 }        // mm:ss (also "119:00")
            return nil
        }
        let nums = s.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted).compactMap { Double($0) }
        guard let first = nums.first else { return nil }
        if s.contains("h") && nums.count >= 2 { return first * 60 + nums[1] }
        if s.contains("h") { return first * 60 }
        if s.contains("sec") || s.hasSuffix("s") && !s.contains("min") { return first / 60 }
        return first                                            // "119 min", "119"
    }

    enum Lending: String { case free, borrowable, restricted }

    /// Lending-library books need an archive.org account (and a loan) to read.
    var lending: Lending {
        let c = Set(collections.map { $0.lowercased() })
        if !c.isDisjoint(with: ["inlibrary", "lendinglibrary", "browserlending"]) { return .borrowable }
        if c.contains("printdisabled") { return .restricted }
        return .free
    }

    var hasH264: Bool { formats.contains { $0.lowercased().contains("h.264") || $0 == "MPEG4" } }

    /// Strips the HTML some uploaders put in descriptions.
    static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (a, b) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

/// Several uploads of the same film / show / magazine run, presented as one card.
struct WorkGroup: Identifiable, Hashable, Sendable {
    let id: String              // grouping key
    let kind: MediaKind
    var title: String
    var subtitle: String
    var year: Int?
    var members: [Doc]          // best copy first
    var score: Double = 0
    var why: [String] = []      // short reasons it matched
    // From TMDB, when a film is confirmed there.
    var tmdbID: Int?
    var posterURL: URL?
    var backdropURL: URL?
    // Film cross-checks (Wikidata → TMDB → OMDb).
    var role: FilmRole?
    var imdbID: String?
    var imdbRating: String?
    var realRuntime: Double?        // the film's running time, minutes
    var uploadRuntime: Double?      // this upload's length, minutes

    var artURL: URL { posterURL ?? best.thumbnailURL }

    var best: Doc { members[0] }
    var copies: Int { members.count }
    var totalDownloads: Int { members.reduce(0) { $0 + $1.downloads } }
}

/// A refine chip. Clicking one narrows the current results instantly.
struct Facet: Hashable, Identifiable, Sendable {
    enum Field: String, Sendable { case collection, decade, language, format, source }
    let field: Field
    let value: String
    var label: String
    var count: Int = 0
    var id: String { "\(field.rawValue):\(value)" }

    // Identity is field + value; label and count change as results change.
    static func == (a: Facet, b: Facet) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    func matches(_ d: Doc) -> Bool {
        switch field {
        case .collection: return d.collections.contains(value)
        case .decade: return d.year.map { String($0 / 10 * 10) } == value
        case .language: return d.languages.contains(value)
        case .format: return d.formats.contains(value)
        case .source:
            switch value {
            case "sbd": return d.isSoundboard
            case "matrix": return d.isMatrix
            default: return !d.isSoundboard && !d.isMatrix
            }
        }
    }
}
