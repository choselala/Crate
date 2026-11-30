import Foundation

/// What the user meant, in a structured form the archive APIs understand.
/// Shown as removable tokens under the search field, so a bad guess is one click to undo.
struct SearchPlan: Hashable, Sendable {
    var kinds: [MediaKind] = []
    var keywords: [String] = []
    var creators: [String] = []
    var yearFrom: Int? = nil
    var yearTo: Int? = nil
    var soundboardOnly = false
    var fullText = false
    var phrase: String = ""
    /// Typed in "quotes": must appear exactly, never rewritten by the model or dropped when widening.
    var phrases: [String] = []
    /// Typed with a leading minus (-trailer): results containing it are excluded.
    var excludes: [String] = []
    var source: String = "rules"   // "Apple Intelligence" or "rules"
    /// The request names a magazine, zine or issue: magazine runs should come first.
    var wantsPeriodical: Bool {
        phrase.lowercased().range(of: "\\b(magazines?|zines?|issues?|periodicals?|newsletters?|journals?|quarterly|monthly)\\b",
                                  options: .regularExpression) != nil
    }

    enum Token: Hashable, Identifiable {
        case kind(MediaKind), keyword(String), creator(String), years, soundboard, fullText, phrase(String), exclude(String)
        var id: String {
            switch self {
            case .kind(let k): "k:\(k.rawValue)"
            case .keyword(let w): "w:\(w)"
            case .creator(let c): "c:\(c)"
            case .years: "years"
            case .soundboard: "sbd"
            case .fullText: "fts"
            case .phrase(let p): "p:\(p)"
            case .exclude(let x): "x:\(x)"
            }
        }
    }

    var tokens: [(Token, String)] {
        var t: [(Token, String)] = kinds.map { (.kind($0), $0.title) }
        t += phrases.map { (.phrase($0), "“\($0)”") }
        t += creators.map { (.creator($0), $0) }
        t += keywords.map { (.keyword($0), $0) }
        if let a = yearFrom, let b = yearTo { t.append((.years, a == b ? "\(a)" : "\(a)–\(b)")) }
        else if let a = yearFrom { t.append((.years, "from \(a)")) }
        else if let b = yearTo { t.append((.years, "until \(b)")) }
        if soundboardOnly { t.append((.soundboard, "Soundboards")) }
        if fullText { t.append((.fullText, "Inside the text")) }
        t += excludes.map { (.exclude($0), "not \($0)") }
        return t
    }

    mutating func remove(_ token: Token) {
        switch token {
        case .kind(let k): kinds.removeAll { $0 == k }
        case .keyword(let w): keywords.removeAll { $0 == w }
        case .creator(let c): creators.removeAll { $0 == c }
        case .years: yearFrom = nil; yearTo = nil
        case .soundboard: soundboardOnly = false
        case .fullText: fullText = false
        case .phrase(let p): phrases.removeAll { $0 == p }
        case .exclude(let x): excludes.removeAll { $0 == x }
        }
    }

    /// Something left to search for (all tokens removed → nothing, rather than the whole archive).
    var isSearchable: Bool { !keywords.isEmpty || !creators.isEmpty || !phrases.isEmpty }

    var effectiveKinds: [MediaKind] { kinds.isEmpty ? MediaKind.allCases : kinds }

    /// Lucene query variants for one kind: strict (all words) first, then loose (any word).
    func luceneQueries(for kind: MediaKind, relaxed: Bool = false) -> [String] {
        var filters = [kind.luceneClause]
        if !creators.isEmpty {
            // A named person may be the creator or just mentioned (a radio host, a director in the notes).
            let names = creators.map { "\"\(Self.escape($0))\"" }.joined(separator: " OR ")
            filters.append("(creator:(\(names)) OR (\(names)))")
        }
        if !relaxed, yearFrom != nil || yearTo != nil {
            let a = yearFrom ?? 1800, b = yearTo ?? 2100
            filters.append(kind == .liveAudio ? "date:[\(a)-01-01 TO \(b)-12-31]"
                                              : "(year:[\(a) TO \(b)] OR date:[\(a)-01-01 TO \(b)-12-31])")
        }
        if soundboardOnly && kind == .liveAudio {
            filters.append("(source:(sbd OR soundboard) OR title:(sbd OR soundboard))")
        }
        // Exact phrases are required in every variant, including the widened one.
        for ph in phrases.map(Self.escape).filter({ !$0.isEmpty }) {
            let plain = ph.folding(options: .diacriticInsensitive, locale: nil)
            filters.append(plain == ph ? "\"\(ph)\"" : "(\"\(ph)\" OR \"\(plain)\")")
        }
        let notWords = excludes.map(Self.escape).filter { !$0.isEmpty }
        if !notWords.isEmpty {
            filters.append("NOT (" + notWords.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " OR ") + ")")
        }
        let base = filters.joined(separator: " AND ")
        let words = keywords.map(Self.escape).filter { !$0.isEmpty }
            .map { w -> String in
                let quoted = w.contains(" ") ? "\"\(w)\"" : w
                // Catalogue entries are inconsistent about accents: search both spellings.
                let plain = w.folding(options: .diacriticInsensitive, locale: nil)
                guard plain != w else { return quoted }
                return "(\(quoted) OR \(plain.contains(" ") ? "\"\(plain)\"" : plain))"
            }
        guard !words.isEmpty else { return [base] }
        let strict = "(" + words.joined(separator: " AND ") + ") AND " + base
        let loose = "(" + words.joined(separator: " OR ") + ") AND " + base
        // Relaxed: any word, no dates; the ranker still prefers the right years.
        if relaxed {
            if !phrases.isEmpty { return [base] }
            let all = words + (yearFrom.map { [String($0)] } ?? [])
            return ["(" + all.joined(separator: " OR ") + ") AND " + base]
        }
        return words.count > 1 ? [strict, loose] : [strict]
    }

    static func escape(_ s: String) -> String {
        let special = CharacterSet(charactersIn: "+-&|!(){}[]^\"~*?:\\/")
        return String(s.unicodeScalars.filter { !special.contains($0) })
            .trimmingCharacters(in: .whitespaces)
    }
}
