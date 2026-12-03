import Foundation
import Observation

/// Favorites, search history and opened-item history, kept as small JSON files in Application Support.
@MainActor @Observable
final class Library {
    struct Favorite: Codable, Identifiable, Hashable {
        var id: String          // identifier
        var title: String
        var subtitle: String
        var kind: MediaKind
        var added: Date
        var detailsURL: URL { URL(string: "https://archive.org/details/\(id)")! }
        var thumbnailURL: URL { URL(string: "https://archive.org/services/img/\(id)")! }
    }

    private(set) var favorites: [Favorite] = []
    private(set) var history: [String] = []
    /// Items opened in the side panel, newest first (`added` = when last opened).
    private(set) var opened: [Favorite] = []
    private(set) var watches: [Watch] = []

    /// A saved search Crate re-checks for new uploads.
    struct Watch: Codable, Identifiable, Hashable {
        var id: String { query.lowercased() }
        var query: String
        var lucene: [String]          // the archive queries the search ran
        var seen: Set<String>         // identifiers already shown
        var newCount = 0
        var lastChecked: Date?
    }

    private let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Crate", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() {
        favorites = load("favorites.json") ?? []
        history = load("history.json") ?? []
        opened = load("opened.json") ?? []
        watches = load("watches.json") ?? []
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains { $0.id == id } }

    func toggleFavorite(_ g: WorkGroup) {
        if let i = favorites.firstIndex(where: { $0.id == g.best.id }) {
            favorites.remove(at: i)
        } else {
            UsageJournal.shared.log("favorite", ["id": g.best.id, "kind": g.kind.rawValue])
            favorites.insert(Favorite(id: g.best.id, title: g.title, subtitle: g.subtitle, kind: g.kind, added: Date()), at: 0)
        }
        save(favorites, "favorites.json")
    }

    func removeFavorite(_ id: String) {
        favorites.removeAll { $0.id == id }
        save(favorites, "favorites.json")
    }

    func isWatched(_ query: String) -> Bool { watches.contains { $0.id == query.lowercased() } }

    func toggleWatch(query: String, lucene: [String], seen: [String]) {
        if let i = watches.firstIndex(where: { $0.id == query.lowercased() }) {
            watches.remove(at: i)
        } else {
            watches.insert(Watch(query: query, lucene: lucene, seen: Set(seen), lastChecked: Date()), at: 0)
            UsageJournal.shared.log("watch", ["q": query])
        }
        save(watches, "watches.json")
    }

    /// Asks archive.org for the newest uploads matching each watched search.
    func refreshWatches() async {
        let client = IAClient()
        for i in watches.indices {
            if let t = watches[i].lastChecked, Date().timeIntervalSince(t) < 3600, watches[i].newCount > 0 { continue }
            var ids = Set<String>()
            for q in watches[i].lucene.prefix(3) {
                if let page = try? await client.advancedSearch(q, rows: 30, sort: "publicdate desc") {
                    ids.formUnion(page.docs.map(\.id))
                }
            }
            watches[i].newCount = ids.subtracting(watches[i].seen).count
            watches[i].lastChecked = Date()
        }
        save(watches, "watches.json")
    }

    /// Opening a watched search marks what it shows as seen.
    func markSeen(_ query: String, ids: [String]) {
        guard let i = watches.firstIndex(where: { $0.id == query.lowercased() }) else { return }
        watches[i].seen.formUnion(ids)
        watches[i].newCount = 0
        save(watches, "watches.json")
    }

    func remember(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        history.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        history.insert(q, at: 0)
        if history.count > 100 { history.removeLast(history.count - 100) }
        save(history, "history.json")
    }

    func rememberOpened(_ g: WorkGroup) {
        let id = g.best.id
        opened.removeAll { $0.id == id }
        opened.insert(Favorite(id: id, title: g.title, subtitle: g.subtitle, kind: g.kind, added: Date()), at: 0)
        if opened.count > 200 { opened.removeLast(opened.count - 200) }
        save(opened, "opened.json")
    }

    func removeOpened(_ ids: Set<String>) {
        opened.removeAll { ids.contains($0.id) }
        save(opened, "opened.json")
    }

    func clearOpened() {
        opened = []
        save(opened, "opened.json")
        UsageJournal.shared.log("opened_cleared")
    }

    func removeHistory(_ queries: Set<String>) {
        history.removeAll { queries.contains($0) }
        save(history, "history.json")
        UsageJournal.shared.log("history_removed", ["count": queries.count])
    }

    func clearHistory() {
        history = []
        save(history, "history.json")
        UsageJournal.shared.log("history_cleared")
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
        try? enc.encode(value).write(to: dir.appendingPathComponent(name), options: .atomic)
    }
}
