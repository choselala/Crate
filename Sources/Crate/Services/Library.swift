import Foundation
import Observation

/// Favorites and search history, kept as small JSON files in Application Support.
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

    private let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Crate", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() {
        favorites = load("favorites.json") ?? []
        history = load("history.json") ?? []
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

    func remember(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        history.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        history.insert(q, at: 0)
        if history.count > 100 { history.removeLast(history.count - 100) }
        save(history, "history.json")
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
