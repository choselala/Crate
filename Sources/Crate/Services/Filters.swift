import Foundation

struct FilterPill: Identifiable, Hashable, Sendable {
    let value: String
    let label: String
    let count: Int
    var id: String { value }
}

struct FilterRowModel: Identifiable, Sendable {
    let id: String
    let label: String
    let pills: [FilterPill]
}

/// Which filter rows each kind shows (fixed here, in code) and which pill a result falls under (from FilterRules).
enum Filters {
    static func rows(for kind: MediaKind?) -> [(id: String, label: String)] {
        switch kind {
        case nil: [("category", "Category"), ("decade", "Decade"), ("language", "Language"), ("collection", "Collection")]
        case .movies: [("ftype", "Type"), ("genre", "Genre"), ("quality", "Quality"), ("vformat", "Format"), ("decade", "Decade"), ("language", "Language"), ("collection", "Collection")]
        case .video: [("vtype", "Type"), ("length", "Length"), ("quality", "Quality"), ("vformat", "Format"), ("decade", "Decade"), ("collection", "Collection")]
        case .liveAudio: [("source", "Source"), ("aformat", "Format"), ("band", "Band"), ("year", "Year")]
        case .audio: [("atype", "Type"), ("aformat", "Format"), ("decade", "Decade"), ("language", "Language"), ("collection", "Collection")]
        case .texts: [("ttype", "Type"), ("access", "Access"), ("tformat", "Format"), ("hastext", "Text"), ("language", "Language"), ("decade", "Decade"), ("collection", "Collection")]
        case .software: [("platform", "Platform"), ("plays", "Plays"), ("decade", "Decade"), ("collection", "Collection")]
        case .images: [("itype", "Type"), ("decade", "Decade"), ("collection", "Collection")]
        }
    }

    /// Rows whose pills keep a fixed order instead of most-common-first.
    static let ordered: Set<String> = ["decade", "year", "length", "access", "source", "quality"]

    /// The pill values this result belongs to in a row.
    static func values(_ row: String, _ g: WorkGroup) -> [String] {
        let d = g.best
        switch row {
        case "category": return [g.kind.rawValue]
        case "decade": return d.year.map { [String($0 / 10 * 10)] } ?? []
        case "year": return d.year.map { [String($0)] } ?? []
        case "band": return d.creator.isEmpty ? [] : [d.creator]
        case "language":
            return Array(Set(d.languages.compactMap { FilterRules.languageNames[$0.lowercased()] ?? ($0.count > 3 ? $0.capitalized : nil) }))
        case "collection":
            return Array(Set(g.members.flatMap(\.collections).filter { !FilterRules.isHidden($0) }))
        case "ftype":
            return [g.role?.label ?? "Film"]
        case "length":
            guard let m = g.uploadRuntime else { return [] }
            return [m < 5 ? "0" : m < 30 ? "5" : m < 90 ? "30" : "90"]
        case "source":
            let s = (d.source + " " + d.id + " " + d.title).lowercased()
            if d.isSoundboard { return ["SBD"] }
            if d.isMatrix { return ["Matrix"] }
            if s.range(of: "\\b(fm|pre-fm|prefm|broadcast|radio)\\b", options: .regularExpression) != nil { return ["FM"] }
            return ["AUD"]
        case "access":
            switch d.lending { case .free: return ["Free"]; case .borrowable: return ["Borrow"]; case .restricted: return ["Restricted"] }
        case "hastext":
            let f = d.formats.map { $0.lowercased() }
            return [f.contains { $0.contains("djvutxt") || $0.contains("full text") || $0.contains("text pdf") || $0.contains("abbyy") || $0.contains("hocr") } ? "Searchable" : "Scans only"]
        case "plays":
            return [d.runsInBrowser ? "Plays in Crate" : "Download"]
        case "ttype":
            if g.id.hasPrefix("run|") { return ["Magazine run"] }
            return [firstRule(row, d) ?? "Book"]
        case "vtype", "atype", "platform", "itype":
            return [firstRule(row, d) ?? (row == "atype" ? "Music" : "Other")]
        case "genre", "vformat", "aformat", "tformat":
            return allRules(row, g)
        case "quality":
            let hd = allRules(row, g)
            if !hd.isEmpty { return hd }
            return d.formats.contains { IAClient.isMediaFormat($0) } ? ["SD"] : []
        default: return []
        }
    }

    static func label(_ row: String, _ value: String) -> String {
        switch row {
        case "category": return MediaKind(rawValue: value)?.title ?? value
        case "decade": return value + "s"
        case "collection": return FilterRules.prettyCollection(value)
        case "length": return ["0": "Under 5 min", "5": "5–30 min", "30": "30–90 min", "90": "Feature length"][value] ?? value
        default: return value
        }
    }

    /// Extra Lucene for fetching more of a pill, when one is known.
    static func lucene(_ row: String, _ value: String) -> String? {
        switch row {
        case "decade": return Int(value).map { "year:[\($0) TO \($0 + 9)]" }
        case "year": return Int(value).map { "year:\($0)" }
        case "access": return value == "Borrow" ? "collection:inlibrary" : nil
        case "collection": return "collection:\"\(SearchPlan.escape(value))\""
        case "band": return "creator:\"\(SearchPlan.escape(value))\""
        default: return FilterRules.rules.first { $0.row == row && $0.pill == value }?.lucene
        }
    }

    // MARK: Rule matching (no regex: word sets and padded phrase search, fast enough to run on every redraw)

    private static func text(_ d: Doc) -> (words: Set<String>, padded: String) {
        let t = ([d.title] + d.subjects.prefix(12)).joined(separator: " ").lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
        let parts = t.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return (Set(parts), " " + parts.joined(separator: " ") + " ")
    }

    private static func matches(_ r: FilterRule, _ d: Doc, _ t: (words: Set<String>, padded: String)) -> Bool {
        if !r.collections.isEmpty, d.collections.contains(where: { c in
            let l = c.lowercased(); return r.collections.contains { l == $0 || l.hasPrefix($0) }
        }) { return true }
        if !r.formats.isEmpty, d.formats.contains(where: { f in
            let l = f.lowercased(); return r.formats.contains { l.contains($0) }
        }) { return true }
        for w in r.words {
            if w.contains(" ") || w.contains("-") {
                let p = w.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
                if t.padded.contains(" " + p + " ") { return true }
            } else if t.words.contains(w) { return true }
        }
        return false
    }

    private static func firstRule(_ row: String, _ d: Doc) -> String? {
        let t = text(d)
        return FilterRules.rules.first { $0.row == row && matches($0, d, t) }?.pill
    }

    private static func allRules(_ row: String, _ g: WorkGroup) -> [String] {
        let t = text(g.best)
        var out: [String] = []
        for r in FilterRules.rules where r.row == row && !out.contains(r.pill) {
            if g.members.prefix(3).contains(where: { matches(r, $0, t) }) { out.append(r.pill) }
        }
        return out
    }
}
