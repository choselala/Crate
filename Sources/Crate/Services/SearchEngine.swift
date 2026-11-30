import Foundation
import Observation

/// Runs a search end to end: plan → parallel archive queries → group duplicates → rank.
/// Results appear as soon as the first query answers and get re-ordered when ranking finishes.
@MainActor @Observable
final class SearchEngine {
    // Inputs
    var text = ""
    var useAppleIntelligence: Bool {
        get { UserDefaults.standard.object(forKey: "useAI") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "useAI") }
    }
    var rowsPerQuery: Int {
        get { let v = UserDefaults.standard.integer(forKey: "rowsPerQuery"); return v == 0 ? 100 : v }
        set { UserDefaults.standard.set(newValue, forKey: "rowsPerQuery") }
    }

    // Outputs
    private(set) var plan: SearchPlan?
    private(set) var groups: [WorkGroup] = []
    private(set) var totalFound = 0
    private(set) var isSearching = false
    var kindFilter: MediaKind?
    /// One chosen pill per filter row (row id → value), RARBG style.
    private(set) var picks: [String: String] = [:]
    /// Themes Apple Intelligence found in the results: theme → group ids.
    private(set) var themes: [String: Set<String>] = [:]
    private(set) var fetchingMore = false

    let status = StatusLog()
    private let client = IAClient()
    @ObservationIgnored private var current: Task<Void, Never>?
    @ObservationIgnored private var metadataCache: [String: IAClient.ItemMetadata] = [:]
    @ObservationIgnored private var valueCache: [String: [String]] = [:]
    @ObservationIgnored private var allDocs: [String: Doc] = [:]

    // MARK: Derived views

    var visibleGroups: [WorkGroup] {
        groups.filter { g in (kindFilter == nil || g.kind == kindFilter) && passes(g) }
    }

    func count(_ kind: MediaKind) -> Int { groups.filter { $0.kind == kind }.count }

    private func passes(_ g: WorkGroup, except: String? = nil) -> Bool {
        picks.allSatisfy { row, value in row == except || values(row, g).contains(value) }
    }

    func values(_ row: String, _ g: WorkGroup) -> [String] {
        if row == "themes" { return themes.filter { $0.value.contains(g.id) }.map(\.key) }
        let key = "\(g.id)|\(row)|\(g.role?.rawValue ?? "")|\(g.uploadRuntime ?? -1)"
        if let v = valueCache[key] { return v }
        let v = Filters.values(row, g)
        valueCache[key] = v
        return v
    }

    /// The filter rows for what's on screen, with live counts. Rows with nothing to choose between are hidden.
    var filterRows: [FilterRowModel] {
        var defs = Filters.rows(for: kindFilter)
        if !themes.isEmpty { defs.insert(("themes", "Themes"), at: min(1, defs.count)) }
        let inKind = groups.filter { kindFilter == nil || $0.kind == kindFilter }
        return defs.compactMap { def in
            let pool = inKind.filter { passes($0, except: def.id) }
            var counts: [String: Int] = [:]
            for g in pool { for v in values(def.id, g) { counts[v, default: 0] += 1 } }
            if let picked = picks[def.id], counts[picked] == nil { counts[picked] = 0 }
            guard counts.count > 1 || picks[def.id] != nil else { return nil }
            var pills = counts.map { FilterPill(value: $0.key, label: Filters.label(def.id, $0.key), count: $0.value) }
            if Filters.ordered.contains(def.id) {
                pills.sort { (Int($0.value) ?? 0, $0.value) < (Int($1.value) ?? 0, $1.value) }
            } else {
                pills.sort { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
            }
            let limit = ["collection": 8, "band": 8, "language": 6, "year": 14][def.id] ?? 10
            if pills.count > limit {
                let keep = picks[def.id]
                pills = Array(pills.prefix(limit)) + pills.dropFirst(limit).filter { $0.value == keep }
            }
            return FilterRowModel(id: def.id, label: def.label, pills: pills)
        }
    }

    /// Picks (or clears) a pill. When too few results are left, quietly fetches more that match it.
    func pick(_ row: String, _ value: String) {
        let on = picks[row] != value
        picks[row] = on ? value : nil
        UsageJournal.shared.log("filter", ["row": row, "pill": value, "on": on, "q": plan?.phrase ?? "", "left": visibleGroups.count])
        if on, visibleGroups.count < 12, let clause = Filters.lucene(row, value) { fetchMore(clause) }
    }

    func clearPicks() { picks = [:] }

    private func fetchMore(_ clause: String) {
        guard let p = plan, !fetchingMore else { return }
        let kinds = kindFilter.map { [$0] } ?? p.effectiveKinds
        let queries = kinds.compactMap { k in p.luceneQueries(for: k).first.map { (k, "(\($0)) AND \(clause)") } }
        guard !queries.isEmpty else { return }
        fetchingMore = true
        status.begin(steps: queries.count, "Fetching more for this filter…")
        Task {
            var found: [Doc] = []
            await withTaskGroup(of: [Doc].self) { tg in
                for (_, q) in queries {
                    tg.addTask { [client] in (try? await client.advancedSearch(q, rows: 100).docs) ?? [] }
                }
                for await docs in tg { found += docs; status.step("\(docs.count) more found") }
            }
            let fresh = found.filter { allDocs[$0.id] == nil }
            for d in fresh { allDocs[d.id] = d }
            let known = Set(groups.map(\.id))
            let plan = p
            let added = await Task.detached(priority: .userInitiated) {
                Ranker.rank(Grouper.group(fresh), plan: plan)
            }.value.filter { !known.contains($0.id) }
            groups += added
            fetchingMore = false
            status.finish("Added \(added.count) more results for this filter")
        }
    }

    // MARK: Running searches

    func search(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        text = q
        current?.cancel()
        current = Task {
            isSearching = true
            status.begin(steps: 1, "Reading your request…")
            let planner = QueryPlanner(useModel: useAppleIntelligence)
            let p = await planner.plan(q)
            guard !Task.isCancelled else { return }
            status.step("Understood via \(p.source): " + p.tokens.map { $0.1 }.joined(separator: " · "))
            await execute(p, freshStatus: false)
        }
    }

    /// Re-runs with one token removed from the plan (no re-planning needed).
    func remove(_ token: SearchPlan.Token) {
        guard var p = plan else { return }
        UsageJournal.shared.log("token_removed", ["q": p.phrase, "token": p.tokens.first { $0.0 == token }?.1 ?? token.id])
        p.remove(token)
        current?.cancel()
        current = Task { await execute(p, freshStatus: true) }
    }

    func cancel() {
        current?.cancel()
        isSearching = false
        status.finish("Stopped")
    }

    private func execute(_ p: SearchPlan, freshStatus: Bool) async {
        plan = p
        groups = []
        totalFound = 0
        picks = [:]
        themes = [:]
        valueCache = [:]
        guard p.isSearchable else {
            isSearching = false
            status.finish("Nothing left to search for — type a new request or pick one in Discover")
            return
        }
        isSearching = true

        let jobs: [(MediaKind, String)] = p.effectiveKinds.flatMap { k in p.luceneQueries(for: k).map { (k, $0) } }
        let wantsText = p.fullText && p.effectiveKinds.contains(.texts)
        let webOn = (UserDefaults.standard.object(forKey: "useWebSearch") as? Bool) ?? true
        let tavily: Tavily? = webOn ? Keys.shared.get(.tavily).map { Tavily(key: $0) } : nil
        let steps = jobs.count + (wantsText ? 1 : 0) + (tavily != nil ? 1 : 0) + 2
        if freshStatus { status.begin(steps: steps, "Searching with " + p.tokens.map { $0.1 }.joined(separator: " · ")) }
        else { status.addSteps(steps) }
        status.say("\(jobs.count) archive queries\(wantsText ? " + full text" : "") in parallel")

        var byID: [String: Doc] = [:]
        var relaxedUsed = false
        let started = Date()
        await fanOut(jobs, wantsText: wantsText, plan: p, into: &byID)
        guard !Task.isCancelled else { return }

        // Web search of archive.org (Tavily): catches items the catalogue describes badly.
        if let tavily {
            let ids = await tavily.archiveIdentifiers(p.phrase)
            let fresh = ids.filter { byID[$0] == nil }
            var found = (try? await client.docs(for: ids)) ?? []
            for i in found.indices { found[i].viaWeb = true }
            for d in found {
                if var e = byID[d.id] { e.viaWeb = true; byID[d.id] = e } else { byID[d.id] = d }
            }
            status.step("Web search: \(ids.count) archive.org pages · \(fresh.count) new")
        }

        // Thin results usually mean the catalogue is missing dates or uses other words: widen once.
        if byID.count < 20 {
            let relaxed = p.effectiveKinds.flatMap { k in p.luceneQueries(for: k, relaxed: true).map { (k, $0) } }
                .filter { j in !jobs.contains { $0.1 == j.1 } }
            if !relaxed.isEmpty {
                status.addSteps(relaxed.count)
                status.say("Only \(byID.count) matches — widening (any word, dates as a hint)")
                relaxedUsed = true
                await fanOut(relaxed, wantsText: false, plan: p, into: &byID)
            }
        }
        guard !Task.isCancelled else { return }

        let docs = Array(byID.values)
        allDocs = byID
        status.step("Grouped \(docs.count) items into \(Grouper.group(docs).count) works")
        let ranked = await Task.detached(priority: .userInitiated) {
            Ranker.rank(Grouper.group(docs), plan: p)
        }.value
        guard !Task.isCancelled else { return }
        groups = ranked
        isSearching = false
        status.finish("Ranked \(ranked.count) results")
        if Keys.shared.get(.tmdb) != nil || Keys.shared.get(.omdb) != nil { await enrichFilms() }
        await findThemes()
        UsageJournal.shared.log(ranked.isEmpty ? "zero_results" : "search", [
            "q": p.phrase, "planner": p.source, "tokens": p.tokens.map { $0.1 },
            "kinds": p.effectiveKinds.map(\.rawValue), "items": docs.count, "results": ranked.count,
            "relaxed": relaxedUsed, "secs": (Date().timeIntervalSince(started) * 10).rounded() / 10,
            "top": ranked.prefix(5).map { $0.title },
        ])
    }

    /// Runs archive queries in parallel, merging into `byID` and updating the chyron as each answers.
    private func fanOut(_ jobs: [(MediaKind, String)], wantsText: Bool, plan p: SearchPlan, into byID: inout [String: Doc]) async {
        let rows = rowsPerQuery
        let client = self.client
        await withTaskGroup(of: (String, Result<IAClient.SearchPage, Error>, MediaKind?).self) { tg in
            for (kind, q) in jobs {
                tg.addTask {
                    let r: Result<IAClient.SearchPage, Error> = await Result(asyncCatching: { try await client.advancedSearch(q, rows: rows) })
                    return (q, r, Optional(kind))
                }
            }
            if wantsText {
                let phrase = (p.phrases.map { "\"\($0)\"" } + p.keywords).joined(separator: " ")
                tg.addTask {
                    let r: Result<IAClient.SearchPage, Error> = await Result(asyncCatching: {
                        let hits = try await client.fullText(phrase)
                        var docs = try await client.docs(for: hits.map(\.identifier))
                        let snip = Dictionary(hits.map { ($0.identifier, $0.snippets) }, uniquingKeysWith: { a, _ in a })
                        for i in docs.indices { docs[i].snippets = snip[docs[i].id] ?? [] }
                        return IAClient.SearchPage(total: hits.count, docs: docs)
                    })
                    return ("full text: \(phrase)", r, nil)
                }
            }
            for await (label, result, kind) in tg {
                if Task.isCancelled { tg.cancelAll(); return }
                switch result {
                case .success(let page):
                    totalFound += page.total
                    var added = 0
                    for d in page.docs {
                        if var existing = byID[d.id] {
                            if existing.snippets.isEmpty && !d.snippets.isEmpty { existing.snippets = d.snippets; byID[d.id] = existing }
                        } else { byID[d.id] = d; added += 1 }
                    }
                    status.step("\(kind?.title ?? "Full text"): \(page.docs.count) of \(page.total.formatted()) · \(added) new")
                    groups = Grouper.group(Array(byID.values)).sorted { $0.totalDownloads > $1.totalDownloads }
                case .failure(let error):
                    status.step("\(kind?.title ?? "Full text") failed: \(error.localizedDescription)")
                    status.say("  ↳ \(label)", error: true)
                }
            }
        }
    }

    /// Cross-checks the top films: Wikidata links archive.org uploads to IMDb ids, TMDB gives artwork and the real
    /// running time, OMDb the IMDb rating. Comparing running times tells the film from its trailer or a newsreel.
    /// Runs after results are shown; every answer is cached, so repeat searches cost nothing.
    private func enrichFilms() async {
        let tmdb = Keys.shared.get(.tmdb).map { TMDB(key: $0) }
        let omdb = Keys.shared.get(.omdb).map { OMDb(key: $0) }
        let films = Array(groups.filter { $0.kind == .movies && $0.role != .trailer && $0.role != .newsreel }.prefix(24))
        guard !films.isEmpty else { return }
        let started = Date()
        let wd = await Wikidata.imdbIDs(forArchive: films.flatMap { $0.members.prefix(4).map(\.id) })
        guard !Task.isCancelled else { return }

        struct Facts: Sendable { var match: TMDB.Match?; var imdb: String?; var runtime: Double?; var rating: String? }
        let facts = await withTaskGroup(of: (String, Facts).self) { tg in
            for g in films {
                let title = g.best.title.replacingOccurrences(of: "\\(.*?\\)|\\[.*?\\]", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                let year = g.year
                let known = g.members.lazy.compactMap { wd[$0.id] }.first
                tg.addTask {
                    var f = Facts(imdb: known)
                    if let tmdb {
                        if let tt = f.imdb { f.match = await tmdb.find(imdb: tt) }
                        if f.match == nil { f.match = await tmdb.match(title: title, year: year) }
                        if let m = f.match {
                            let d = await tmdb.details(m.id)
                            f.runtime = d.runtime
                            if f.imdb == nil { f.imdb = d.imdb }
                        }
                    }
                    if let omdb, let tt = f.imdb, let info = await omdb.info(imdb: tt) {
                        f.rating = info.rating
                        if f.runtime == nil { f.runtime = info.runtime }
                    }
                    return (g.id, f)
                }
            }
            var out: [String: Facts] = [:]
            for await (id, f) in tg { out[id] = f }
            return out
        }
        guard !Task.isCancelled else { return }

        // Uploads with no catalogued length: read it from their files (top dozen only).
        var lengths: [String: Double] = [:]
        let needLength = films.filter { $0.uploadRuntime == nil && facts[$0.id]?.runtime != nil }.prefix(12)
        await withTaskGroup(of: (String, Double?).self) { tg in
            for g in needLength {
                let id = g.best.id
                tg.addTask { @MainActor in
                    let m = await self.metadata(for: id)
                    let secs = m?.files.filter { IAClient.isMediaFormat($0.format) }.compactMap(\.seconds).max()
                    return (g.id, secs.map { $0 / 60 })
                }
            }
            for await (id, mins) in tg { if let mins { lengths[id] = mins } }
        }
        guard !Task.isCancelled else { return }

        var confirmed = 0, rated = 0
        for i in groups.indices {
            guard let f = facts[groups[i].id] else { continue }
            if let m = f.match {
                groups[i].tmdbID = m.id
                groups[i].posterURL = m.poster ?? groups[i].posterURL
                groups[i].backdropURL = m.backdrop ?? groups[i].backdropURL
                if !m.title.isEmpty { groups[i].title = m.title }
            }
            groups[i].imdbID = f.imdb
            groups[i].imdbRating = f.rating
            groups[i].realRuntime = f.runtime
            if f.rating != nil { rated += 1 }
            if groups[i].uploadRuntime == nil { groups[i].uploadRuntime = lengths[groups[i].id] }
            var why = groups[i].why.filter { !$0.hasPrefix("Confirmed") && !$0.hasPrefix("Full film") && !$0.hasPrefix("Only ") }
            if let a = groups[i].uploadRuntime, let r = f.runtime, let role = FilmRole.judge(archive: a, real: r) {
                groups[i].role = role
                switch role {
                case .feature:
                    confirmed += 1
                    groups[i].score += 0.25
                    why.insert("Full film · \(a.runtimeLabel), matches the \(r.runtimeLabel) running time", at: 0)
                case .clip, .trailer, .newsreel:
                    groups[i].score -= 0.3
                    why.append("Only \(a.runtimeLabel) — the film runs \(r.runtimeLabel), so this is a clip or trailer")
                case .excerpt:
                    groups[i].score -= 0.15
                    why.append("Only \(a.runtimeLabel) of the \(r.runtimeLabel) film — cut or partial")
                }
            } else if f.match != nil || f.imdb != nil {
                why.append(f.imdb != nil && wdHas(groups[i], wd) ? "Confirmed via Wikidata" : "Confirmed on TMDB")
            }
            groups[i].why = why
        }
        groups.sort { $0.score > $1.score }
        status.say(String(format: "Films: %d matched · %d full-length confirmed · %d IMDb ratings · %.1f s",
                          facts.values.filter { $0.match != nil || $0.imdb != nil }.count, confirmed, rated, Date().timeIntervalSince(started)))
    }

    /// Asks the on-device model to group the results' subject tags into a few themes (the "Themes" filter row).
    private func findThemes() async {
        guard useAppleIntelligence, QueryPlanner.modelAvailable, groups.count >= 24 else { return }
        var counts: [String: Int] = [:]
        for g in groups { for s in Set(g.best.subjects.map { $0.lowercased() }) where s.count > 2 && s.count < 40 { counts[s, default: 0] += 1 } }
        let top = counts.filter { $0.value >= 2 }.sorted { $0.value > $1.value }.prefix(40).map(\.key)
        guard top.count >= 8 else { return }
        let found = await ThemeMaker.themes(subjects: Array(top), request: plan?.phrase ?? "")
        guard !Task.isCancelled, !found.isEmpty else { return }
        var out: [String: Set<String>] = [:]
        for (name, subjects) in found {
            let set = Set(subjects.map { $0.lowercased() })
            let ids = groups.filter { g in g.best.subjects.contains { set.contains($0.lowercased()) } }.map(\.id)
            if ids.count >= 2 && ids.count < groups.count { out[name] = Set(ids) }
        }
        themes = out
        if !out.isEmpty { status.say("Themes (Apple Intelligence): " + out.keys.sorted().joined(separator: " · ")) }
    }

    private func wdHas(_ g: WorkGroup, _ wd: [String: String]) -> Bool { g.members.contains { wd[$0.id] != nil } }

    // MARK: Item details

    func metadata(for id: String) async -> IAClient.ItemMetadata? {
        if let m = metadataCache[id] { return m }
        do {
            let m = try await client.metadata(id)
            metadataCache[id] = m
            return m
        } catch {
            status.say("Couldn't load \(id): \(error.localizedDescription)", error: true)
            return nil
        }
    }

    /// The files a one-click Download should fetch for this kind of item.
    static func bestFiles(_ m: IAClient.ItemMetadata, kind: MediaKind) -> [IAClient.IAFile] {
        let files = m.files.filter { !$0.isPrivate && !$0.isEncrypted }
        func byFormat(_ test: (String) -> Bool) -> [IAClient.IAFile] { files.filter { test($0.format.lowercased()) } }
        switch kind {
        case .movies, .video:
            let mp4 = byFormat { $0.contains("h.264") || $0 == "mpeg4" || $0.contains("mpeg4") }
            if let best = mp4.max(by: { $0.size < $1.size }) { return [best] }
            let any = byFormat { $0.contains("matroska") || $0.contains("mpeg") || $0.contains("ogg video") || $0.contains("quicktime") }
            return any.max(by: { $0.size < $1.size }).map { [$0] } ?? []
        case .liveAudio, .audio:
            for pick in ["flac", "vbr mp3", "mp3", "ogg vorbis", "wave"] {
                let set = byFormat { $0.contains(pick) }
                if !set.isEmpty { return set.sorted { $0.name < $1.name } }
            }
            return []
        case .texts:
            if let pdf = byFormat({ $0.contains("pdf") }).max(by: { $0.size < $1.size }) { return [pdf] }
            if let epub = byFormat({ $0.contains("epub") }).first { return [epub] }
            return byFormat { $0.contains("comic book") || $0.contains("djvu") }.prefix(1).map { $0 }
        case .images:
            let pics = files.filter { f in ["jpeg", "jpg", "png", "tiff", "jpeg 2000"].contains { f.format.lowercased().contains($0) } && f.source == "original" }
            return pics.max(by: { $0.size < $1.size }).map { [$0] } ?? []
        case .software:
            let originals = files.filter { $0.source == "original" }
            let archives = originals.filter { f in [".zip", ".iso", ".img", ".7z", ".dmg", ".adf", ".d64", ".dsk", ".rar"].contains { f.name.lowercased().hasSuffix($0) } }
            return archives.max(by: { $0.size < $1.size }).map { [$0] } ?? []
        }
    }
}

extension Result where Failure == Error {
    init(asyncCatching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
