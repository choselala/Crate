import Foundation

enum MediaKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case movies, video, liveAudio, audio, texts, software, images

    var id: String { rawValue }

    var title: String {
        switch self {
        case .movies: "Movies"
        case .video: "Video"
        case .liveAudio: "Live audio"
        case .audio: "Audio"
        case .texts: "Books & magazines"
        case .software: "Software"
        case .images: "Photos & maps"
        }
    }

    var symbol: String {
        switch self {
        case .movies: "film"
        case .video: "play.rectangle"
        case .liveAudio: "music.mic"
        case .audio: "waveform"
        case .texts: "book"
        case .software: "desktopcomputer"
        case .images: "photo.on.rectangle"
        }
    }

    /// Collections treated as "proper films". Everything else with mediatype:movies counts as Video.
    /// Spelled as archive.org spells them (the query is case-sensitive); compared lower-cased.
    static let filmCollectionNames: [String] = [
        "feature_films", "moviesandfilms", "silent_films", "film_noir",
        "SciFi_Horror", "Comedy_Films", "cultmovies", "classic_cartoons",
    ]
    static let filmCollections: Set<String> = Set(filmCollectionNames.map { $0.lowercased() })

    /// The Lucene clause that limits a query to this kind.
    var luceneClause: String {
        let films = MediaKind.filmCollectionNames.joined(separator: " OR ")
        switch self {
        case .movies: return "mediatype:movies AND collection:(\(films))"
        case .video: return "mediatype:movies AND NOT collection:(\(films))"
        case .liveAudio: return "mediatype:etree"
        case .audio: return "mediatype:audio"
        case .texts: return "mediatype:texts"
        case .software: return "mediatype:software"
        case .images: return "mediatype:image"
        }
    }

    static func classify(mediatype: String, collections: [String]) -> MediaKind? {
        switch mediatype.lowercased() {
        case "movies":
            let lower = Set(collections.map { $0.lowercased() })
            return lower.isDisjoint(with: filmCollections) ? .video : .movies
        case "etree": return .liveAudio
        case "audio": return .audio
        case "texts": return .texts
        case "software": return .software
        case "image": return .images
        default: return nil
        }
    }
}
