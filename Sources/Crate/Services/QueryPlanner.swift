import Foundation
import FoundationModels

/// Turns a plain-language request into a SearchPlan.
/// Uses the on-device Apple Intelligence model when available, and a fast rule-based parser otherwise
/// (or when the model's answer is unusable). Both run locally; nothing leaves the Mac except the archive queries.
struct QueryPlanner {

    @Generable
    struct Draft {
        @Guide(description: "Which archive sections fit. Use only these words: movies (feature films), video (TV, home movies, clips, documentaries, news), liveAudio (concert recordings), audio (radio, 78s, music, podcasts), texts (books, magazines, zines, manuals), software (games, programs), images (photos, maps, posters, postcards). Empty if unclear.")
        var kinds: [String]
        @Guide(description: "Short search keywords or quoted phrases describing the subject or title, in the language the items are likely catalogued in. 1 to 5 entries. Do not include years, media words or band/author names.")
        var keywords: [String]
        @Guide(description: "Names of bands, directors, authors, publishers or developers mentioned. Full names, e.g. 'Grateful Dead' for 'the Dead'.")
        var creators: [String]
        @Guide(description: "Earliest year wanted, or 0 if none. Expand short years: '77 means 1977, 'the 70s' means 1970.")
        var yearFrom: Int
        @Guide(description: "Latest year wanted, or 0 if none. 'the 70s' means 1979. A single year means yearFrom and yearTo are equal.")
        var yearTo: Int
        @Guide(description: "True only if the user asks for soundboard / SBD recordings.")
        var soundboardOnly: Bool
        @Guide(description: "True if the user wants to find words or a passage inside books or magazines rather than by title.")
        var searchInsideText: Bool
    }

    var useModel: Bool

    static var modelAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    func plan(_ text: String) async -> SearchPlan {
        // Quotes and minus words are handled exactly, before any model sees the request.
        let exact = Self.extractExact(text)
        var rules = Self.rulePlan(text)
        guard useModel, Self.modelAvailable, exact.rest.split(separator: " ").count > 0 else { return rules }
        do {
            let session = LanguageModelSession(instructions: """
                You turn a person's request for things in the Internet Archive into search parameters. \
                Be literal and brief. Never invent titles.
                """)
            let draft = try await session.respond(to: exact.rest, generating: Draft.self).content
            var p = SearchPlan(source: "Apple Intelligence")
            p.kinds = draft.kinds.compactMap { MediaKind(rawValue: $0) }
            p.keywords = Self.clean(draft.keywords, years: [draft.yearFrom, draft.yearTo])
            // Keep only names the person actually hinted at (guards against "unknown" and invented names).
            let said = text.lowercased()
            let junk: Set<String> = ["unknown", "none", "n/a", "various", "anonymous", "null", "nobody"]
            p.creators = draft.creators.filter { c in
                let l = c.lowercased().trimmingCharacters(in: .whitespaces)
                guard !l.isEmpty, !junk.contains(l) else { return false }
                return l.split(separator: " ").contains { $0.count > 2 && said.contains($0) }
            }
            let kw = Set(p.keywords.map { $0.lowercased() })
            p.creators.removeAll { kw.contains($0.lowercased()) || Self.mediaWords.contains($0.lowercased()) }
            p.yearFrom = (1850...2100).contains(draft.yearFrom) ? draft.yearFrom : nil
            p.yearTo = (1850...2100).contains(draft.yearTo) ? draft.yearTo : nil
            p.soundboardOnly = draft.soundboardOnly
            p.phrase = text
            p.phrases = exact.phrases
            p.excludes = exact.excludes
            let exactKeys = Set(exact.phrases.map { $0.lowercased() })
            p.keywords.removeAll { k in exactKeys.contains(k.lowercased()) || exactKeys.contains { $0.contains(k.lowercased()) } }
            p.creators.removeAll { c in exactKeys.contains { $0.contains(c.lowercased()) } }
            // If the model returned nothing searchable, keep the rule-based reading.
            if p.keywords.isEmpty && p.creators.isEmpty && p.phrases.isEmpty { rules.source = "rules"; return rules }
            if p.kinds.isEmpty { p.kinds = rules.kinds }
            p.fullText = draft.searchInsideText && Self.wantsInsideText(text, kinds: p.kinds)
                && (!p.wantsPeriodical || text.contains("\""))
            return p
        } catch {
            return rules
        }
    }

    /// Searching inside books only when the request asks for it: books named as the kind, or words such as
    /// "mentions" or "passage". A quoted title alone is an exact title, not a passage;
    /// the usage journal showed "Inside the text" being removed by hand most times it appeared on its own.
    static func wantsInsideText(_ text: String, kinds: [MediaKind]) -> Bool {
        if kinds.contains(.texts) { return true }
        guard kinds.isEmpty else { return false }
        let cue = "\\b(inside|within|mentions?|mentioning|passages?|quotes?|quotation|containing|contains|sentence|full[- ]text|the words?)\\b"
        return text.lowercased().range(of: cue, options: .regularExpression) != nil
    }

    /// Words that say what kind of thing, not what it's about; the kind chips already cover them.
    static let mediaWords: Set<String> = [
        "footage", "film", "films", "movie", "movies", "video", "videos", "recording", "recordings", "clip", "clips",
        "audio", "book", "books", "magazine", "magazines", "software", "program", "programs", "game", "games",
        "show", "shows", "live", "concert", "concerts", "episode", "episodes", "issue", "issues",
        "soundboard", "soundboards", "sbd", "audience",
        "photo", "photos", "photograph", "photographs", "image", "images", "pictures",
    ]

    /// Trims, drops duplicates (any case), bare numbers and the years already captured.
    static func clean(_ words: [String], years: [Int]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        // The model sometimes packs several keywords into one string ("maps, Montréal, old").
        let split = words.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ",;|/")) }
        for w in split {
            let t = w.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = t.lowercased()
            guard !t.isEmpty, !seen.contains(key) else { continue }
            if let n = Int(t), years.contains(n) { continue }
            if mediaWords.contains(key) { continue }
            // The model sometimes echoes section names ("texts", "liveAudio") as keywords.
            if MediaKind.allCases.contains(where: { $0.rawValue.lowercased() == key || $0.title.lowercased() == key }) || key == "text" { continue }
            seen.insert(key)
            out.append(t)
        }
        return Array(out.prefix(5))
    }

    /// Pulls out "exact phrases" and -excluded words, Google style. Returns the rest of the request.
    static func extractExact(_ text: String) -> (rest: String, phrases: [String], excludes: [String]) {
        var phrases: [String] = []
        var excludes: [String] = []
        // Straight and curly quotes both count.
        let normalized = text.replacingOccurrences(of: "[“”„«»]", with: "\"", options: .regularExpression)
        var rest = normalized
        if let rx = try? NSRegularExpression(pattern: "\"([^\"]+)\"") {
            let ns = normalized as NSString
            for m in rx.matches(in: normalized, range: NSRange(location: 0, length: ns.length)).reversed() {
                let inner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty { phrases.insert(inner, at: 0) }
                rest = (rest as NSString).replacingCharacters(in: m.range, with: " ")
            }
        }
        if let rx = try? NSRegularExpression(pattern: "(^|\\s)-([\\p{L}\\p{N}][\\p{L}\\p{N}'.]*)") {
            let ns = rest as NSString
            for m in rx.matches(in: rest, range: NSRange(location: 0, length: ns.length)).reversed() {
                excludes.insert(ns.substring(with: m.range(at: 2)), at: 0)
                rest = (rest as NSString).replacingCharacters(in: m.range, with: " ")
            }
        }
        rest = rest.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return (rest, phrases, excludes)
    }

    // MARK: Rule-based fallback

    private static let kindWords: [(MediaKind, [String])] = [
        (.movies, ["film", "films", "movie", "movies", "feature", "noir", "western", "cinema"]),
        (.video, ["footage", "tv", "television", "episode", "commercial", "commercials", "documentary", "newsreel", "home movie", "clip"]),
        (.liveAudio, ["live", "concert", "concerts", "shows", "soundboard", "soundboards", "sbd", "gig", "bootleg"]),
        (.audio, ["radio", "78", "78rpm", "podcast", "audiobook", "album", "record", "vinyl"]),
        (.texts, ["book", "books", "magazine", "magazines", "zine", "zines", "manual", "comic", "comics", "issue", "pdf", "catalog", "catalogue"]),
        (.images, ["photo", "photos", "photograph", "photographs", "map", "maps", "poster", "posters", "image", "images", "pictures", "postcard", "postcards"]),
        (.software, ["game", "games", "software", "dos", "ms-dos", "amiga", "c64", "commodore", "apple ii", "program", "programs", "shareware"]),
    ]

    private static let stop: Set<String> = [
        "a", "an", "the", "of", "and", "or", "for", "with", "from", "in", "on", "to", "some", "any", "find", "me",
        "show", "looking", "want", "i", "old", "only", "about", "by", "le", "la", "les", "des", "du", "de",
    ]

    static func rulePlan(_ text: String) -> SearchPlan {
        var p = SearchPlan(source: "rules")
        p.phrase = text

        // Quoted phrases are required exactly and imply full text for books; -words are excluded.
        let exact = extractExact(text)
        let quoted = exact.phrases
        p.phrases = exact.phrases
        p.excludes = exact.excludes
        let lower = exact.rest.lowercased()

        // Years: 1977, '77, 70s / 1970s
        var years: [Int] = []
        if let rx = try? NSRegularExpression(pattern: "\\b(1[89]\\d\\d|20[0-2]\\d)s?\\b|'(\\d\\d)s?\\b|\\b(\\d0)s\\b") {
            for m in rx.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
                let whole = Range(m.range, in: lower).map { String(lower[$0]) } ?? ""
                func g(_ i: Int) -> String? { Range(m.range(at: i), in: lower).map { String(lower[$0]) } }
                if let y = g(1).flatMap(Int.init) {
                    if whole.hasSuffix("s") { years += [y, y + 9] } else { years.append(y) }
                } else if let yy = (g(2) ?? g(3)).flatMap(Int.init) {
                    let y = yy > 30 ? 1900 + yy : 2000 + yy
                    if whole.hasSuffix("s") { years += [y, y + 9] } else { years.append(y) }
                }
            }
        }
        if let a = years.min(), let b = years.max() { p.yearFrom = a; p.yearTo = b }

        for (kind, words) in kindWords where words.contains(where: { lower.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }) {
            p.kinds.append(kind)
        }
        p.soundboardOnly = lower.contains("soundboard") || lower.range(of: "\\bsbd\\b", options: .regularExpression) != nil
        p.fullText = !quoted.isEmpty && wantsInsideText(text, kinds: p.kinds)

        let allKindWords = Set(kindWords.flatMap { $0.1 })
        let cleaned = lower
        let words = cleaned
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'-")).inverted)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'-")) }
            .filter { w in
                !w.isEmpty && !stop.contains(w) && !allKindWords.contains(w)
                    && w.range(of: "^\\d+s?$", options: .regularExpression) == nil
            }
        p.keywords = clean(Array(words.prefix(6)), years: years)
        return p
    }
}
