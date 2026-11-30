import Foundation
import NaturalLanguage

/// Collapses duplicate uploads into one card and orders the copies best-first.
enum Grouper {

    static func group(_ docs: [Doc]) -> [WorkGroup] {
        var buckets: [String: [Doc]] = [:]
        var order: [String] = []
        for d in docs {
            let k = key(for: d)
            if buckets[k] == nil { order.append(k) }
            buckets[k, default: []].append(d)
        }
        return order.compactMap { k in
            guard var members = buckets[k] else { return nil }
            members.sort { quality($0) > quality($1) }
            let b = members[0]
            let title = k.hasPrefix("run|") ? runTitle(b) : displayTitle(b)
            return WorkGroup(id: k, kind: b.kind, title: title, subtitle: subtitle(b, copies: members.count),
                             year: b.year, members: members)
        }
    }

    static func key(for d: Doc) -> String {
        switch d.kind {
        case .movies, .software:
            return "\(d.kind.rawValue)|\(normalize(d.title))|\(d.year.map { String($0) } ?? "")"
        case .liveAudio:
            // One show = band + date.
            let day = String(d.date.prefix(10))
            return "live|\(normalize(d.creator))|\(day.isEmpty ? d.id : day)"
        case .texts:
            // Magazine issues share a title once numbers and dates are taken out.
            // Issue titles often carry a theme after a dash or colon ("… Number 01 - Computer Graphics"): drop it.
            let head = d.title.components(separatedBy: CharacterSet(charactersIn: ":–—")).first ?? d.title
            let base = head.components(separatedBy: " - ").first ?? head
            let run = normalize(base.replacingOccurrences(
                of: "(?i)\\b(no\\.?|issue|vol\\.?|volume|number|#)\\s*\\d+|\\b\\d{1,4}\\b|\\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\b",
                with: " ", options: .regularExpression))
            let isPeriodical = d.collections.contains { $0.lowercased().contains("magazine") || $0.lowercased().contains("periodical") || $0.lowercased().contains("newsletter") }
            return isPeriodical && !run.isEmpty ? "run|\(run)" : "text|\(d.id)"
        case .video, .audio, .images:
            return "\(d.kind.rawValue)|\(d.id)"
        }
    }

    static func normalize(_ s: String) -> String {
        var t = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        t = t.replacingOccurrences(of: "\\(.*?\\)|\\[.*?\\]", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\b(720p|1080p|480p|hd|dvd|dvdrip|remastered|colori[sz]ed|restored|full movie|public domain)\\b", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "^(the|a|an|le|la|les) ", with: "", options: .regularExpression)
        return t.split(separator: " ").joined(separator: " ")
    }

    /// Higher is a better copy to show and download first.
    static func quality(_ d: Doc) -> Double {
        var q = log10(Double(d.downloads) + 1)
        switch d.kind {
        case .movies, .video:
            if d.formats.contains(where: { $0.lowercased().contains("h.264") }) { q += 3 }
            else if d.formats.contains("MPEG4") { q += 2 }
            q += min(Double(d.itemSize) / 1_000_000_000, 3) * 0.5
        case .liveAudio:
            if d.isSoundboard { q += 4 } else if d.isMatrix { q += 2 }
            if d.formats.contains(where: { $0.lowercased().contains("flac") }) { q += 1 }
        case .texts:
            if d.formats.contains(where: { $0.contains("PDF") }) { q += 1 }
        default: break
        }
        return q
    }

    /// "BYTE Magazine Volume 08 Number 05 - Programming" → "BYTE Magazine"
    static func runTitle(_ d: Doc) -> String {
        let head = d.title.components(separatedBy: CharacterSet(charactersIn: ":–—")).first ?? d.title
        let base = head.components(separatedBy: " - ").first ?? head
        let t = base.replacingOccurrences(
            of: "(?i)\\b(no\\.?|issue|vol\\.?|volume|number|#)\\s*\\d+|\\b\\d{1,4}\\b|\\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\b|[,()\\[\\]]",
            with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? d.title : t
    }

    static func displayTitle(_ d: Doc) -> String {
        if d.kind == .liveAudio, !d.creator.isEmpty {
            return d.venue.isEmpty ? d.creator : "\(d.creator) — \(d.venue)"
        }
        return d.title
    }

    static func subtitle(_ d: Doc, copies: Int) -> String {
        var parts: [String] = []
        switch d.kind {
        case .liveAudio:
            if !d.date.isEmpty { parts.append(String(d.date.prefix(10))) }
            if !d.coverage.isEmpty { parts.append(d.coverage) }
            parts.append(d.isSoundboard ? "SBD" : d.isMatrix ? "Matrix" : "AUD")
        default:
            if let y = d.year { parts.append(String(y)) }
            if !d.creator.isEmpty { parts.append(d.creator) }
        }
        if copies > 1 { parts.append(d.kind == .liveAudio ? "\(copies) sources" : d.kind == .texts ? "\(copies) issues" : "\(copies) copies") }
        return parts.joined(separator: " · ")
    }
}

/// Orders groups by how well they fit what the person asked, not just by keyword hits.
enum Ranker {
    static func rank(_ groups: [WorkGroup], plan: SearchPlan) -> [WorkGroup] {
        let embedding = NLEmbedding.sentenceEmbedding(for: .english)
        let request = ([plan.phrase] + plan.keywords).joined(separator: " ")
        // Earlier keywords are the main subject; phrases must match whole.
        func fold(_ s: String) -> String { s.lowercased().folding(options: .diacriticInsensitive, locale: nil) }
        var weighted: [(String, Double)] = plan.keywords.enumerated().map { (fold($1), 1 / (1 + 0.6 * Double($0))) }
        weighted += plan.creators.map { (fold($0), 1.0) }
        weighted += plan.phrases.map { (fold($0), 1.2) }
        let excluded = plan.excludes.map(fold)
        let totalWeight = weighted.reduce(0) { $0 + $1.1 }
        // The request itself minus media words and years, e.g. "expo 67 footage" → "expo 67".
        let typed = plan.excludes.reduce(plan.phrase) { $0.replacingOccurrences(of: "-" + $1, with: " ") }
        let core = fold(typed)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !QueryPlanner.mediaWords.contains($0) && !(Int($0).map { $0 > 1800 } ?? false) }
            .joined(separator: " ")

        return groups.filter { g in
            // Web-search hits bypass the archive query, so enforce -exclusions here too.
            let t = fold(g.best.title)
            return !excluded.contains { t.contains($0) }
        }
        .map { g in
            var g = g
            let d = g.best
            let text = ([d.title, d.creator] + d.subjects.prefix(8) + [String(d.description.prefix(300))]).joined(separator: " ")
            let lowerText = fold(text)

            var why: [String] = []
            let hits = weighted.filter { lowerText.contains($0.0) }
            if !hits.isEmpty { why.append("Matches " + hits.map { "“\($0.0)”" }.joined(separator: ", ")) }

            var semantic = 0.0
            if let embedding, !request.isEmpty {
                let dist = embedding.distance(between: request, and: String(text.prefix(500)), distanceType: .cosine)
                semantic = max(0, 1 - dist / 2)
            }
            let termScore = totalWeight == 0 ? 0.5 : hits.reduce(0) { $0 + $1.1 } / totalWeight
            let popularity = min(log10(Double(g.totalDownloads) + 1) / 6, 1)
            let copiesBonus = min(Double(g.copies - 1) * 0.03, 0.15)
            var fit = 1.0
            if let a = plan.yearFrom, let y = d.year, y < a - 1 { fit -= 0.3 }
            if let b = plan.yearTo, let y = d.year, y > b + 1 { fit -= 0.3 }
            if plan.soundboardOnly && d.kind == .liveAudio && !d.isSoundboard { fit -= 0.4 }

            g.score = (semantic * 0.3 + termScore * 0.5 + popularity * 0.2 + copiesBonus) * fit
            if !d.snippets.isEmpty { g.score += 0.2; why.append("Found inside the text") }
            if core.split(separator: " ").count >= 2 && lowerText.replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression).contains(core) {
                g.score += 0.35; why.insert("Exact match for “\(core)”", at: 0)
            }
            if plan.wantsPeriodical && g.kind == .texts {
                if g.id.hasPrefix("run|") { g.score += 0.4; why.insert("Magazine run · \(g.copies) issues", at: 0) }
                else { g.score -= 0.1 }
            }
            if d.viaWeb { g.score += 0.15; why.append("Also found by web search") }
            // Trailers, newsreels and clips stay findable but rank below the film, unless asked for.
            if g.kind == .movies || g.kind == .video, let role = FilmRole.fromTitle(d.title) {
                g.role = role
                let asked = fold(plan.phrase).contains(role.rawValue) || (role == .clip && fold(plan.phrase).contains("excerpt"))
                if !asked { g.score -= role == .trailer ? 0.25 : 0.12 }
                why.append(role.label + (asked ? "" : " — shown after the films"))
            }
            g.uploadRuntime = g.members.compactMap(\.runtimeMinutes).max()
            if d.runsInBrowser { g.score += 0.3; why.insert("Plays right in Crate", at: 0) }
            if g.copies > 1 { why.append("\(g.copies) uploads grouped; showing the best copy") }
            if popularity > 0.6 { why.append("Widely downloaded") }
            g.why = why
            return g
        }
        .sorted { $0.score > $1.score }
    }
}

/// Refine chips built from whatever is on screen.
enum FacetBuilder {
    static func facets(for docs: [Doc], kind: MediaKind?) -> [Facet] {
        var out: [Facet] = []
        func top(_ field: Facet.Field, _ values: [String], limit: Int, label: (String) -> String = { $0 }) {
            let counts = Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +)
            out += counts.sorted { $0.value > $1.value }.prefix(limit)
                .filter { $0.value > 1 }
                .map { Facet(field: field, value: $0.key, label: label($0.key), count: $0.value) }
        }
        if kind == .liveAudio {
            let s = docs.map { $0.isSoundboard ? "sbd" : $0.isMatrix ? "matrix" : "aud" }
            top(.source, s, limit: 3) { ["sbd": "Soundboard", "matrix": "Matrix", "aud": "Audience"][$0] ?? $0 }
        }
        top(.decade, docs.compactMap { $0.year.map { String($0 / 10 * 10) } }, limit: 6) { "\($0)s" }
        let interesting: Set<String> = ["h.264", "MPEG4", "h.264 HD", "512Kb MPEG4", "Text PDF", "EPUB", "Flac", "24bit Flac", "VBR MP3", "ZIP", "ISO Image", "Comic Book RAR", "Comic Book ZIP"]
        top(.format, docs.flatMap { $0.formats.filter { interesting.contains($0) } }, limit: 5) { "Has \($0)" }
        top(.collection, docs.flatMap { $0.collections }.filter { !$0.hasPrefix("fav-") && $0 != "opensource" && $0 != "community" }, limit: 6)
        top(.language, docs.flatMap(\.languages), limit: 4)
        return out
    }
}
