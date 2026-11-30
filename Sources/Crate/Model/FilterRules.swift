import Foundation

// RARBG-style filter rows.
//
// THE RULES TABLE BELOW IS DATA. Scheduled tune-ups may add rules or pretty names here (a few per run), when the
// usage journal shows a big "Other" pill or archive.org collections with no friendly name. Each rule says which pill
// a result belongs to, by collection, by words in its title/subjects, or by file format. First match wins within
// a row; a result can still appear under several pills of a format row. `lucene` lets Crate fetch more results
// for a pill when the ones on screen run out.

struct FilterRule: Sendable {
    let row: String
    let pill: String
    var collections: [String] = []      // archive.org collection ids (prefix match, case-insensitive)
    var words: [String] = []            // whole words in title or subjects
    var formats: [String] = []          // archive.org format names (substring, case-insensitive)
    var lucene: String? = nil           // extra Lucene clause to fetch more of this pill
}

enum FilterRules {
    static let rules: [FilterRule] = [
        // Films — genre and source collections
        .init(row: "genre", pill: "Noir", collections: ["film_noir"], words: ["noir"], lucene: "collection:film_noir"),
        .init(row: "genre", pill: "Sci-fi & horror", collections: ["scifi_horror"], words: ["science fiction", "horror", "sci-fi"], lucene: "collection:SciFi_Horror"),
        .init(row: "genre", pill: "Comedy", collections: ["comedy_films"], words: ["comedy"], lucene: "collection:Comedy_Films"),
        .init(row: "genre", pill: "Silent", collections: ["silent_films"], words: ["silent"], lucene: "collection:silent_films"),
        .init(row: "genre", pill: "Western", words: ["western", "westerns"]),
        .init(row: "genre", pill: "Cartoons", collections: ["classic_cartoons", "animationandcartoons"], words: ["cartoon", "animation", "animated"]),
        .init(row: "genre", pill: "Documentary", words: ["documentary", "documentaries"]),
        .init(row: "genre", pill: "Cult", collections: ["cultmovies"], words: ["cult", "exploitation"]),

        // Video — what kind of footage
        .init(row: "vtype", pill: "Newsreel", collections: ["newsreels", "universal_newsreels"], words: ["newsreel", "newsreels", "movietone", "pathe"]),
        .init(row: "vtype", pill: "Commercials", collections: ["classic_tv_commercials", "tvcommercials"], words: ["commercial", "commercials", "advertisement", "advert"]),
        .init(row: "vtype", pill: "TV", collections: ["classic_tv", "tvarchive", "television"], words: ["tv", "television", "episode", "broadcast"]),
        .init(row: "vtype", pill: "Home movies", collections: ["home_movies", "homemovies"], words: ["home movie", "home movies", "8mm", "super 8"]),
        .init(row: "vtype", pill: "Ephemeral", collections: ["prelinger", "ephemera"], words: ["educational", "industrial", "instructional", "propaganda"]),
        .init(row: "vtype", pill: "Music", words: ["music video", "concert", "performance"]),
        .init(row: "vtype", pill: "Documentary", words: ["documentary"]),
        .init(row: "vtype", pill: "Animation", collections: ["animationandcartoons"], words: ["cartoon", "animation"]),

        // Audio — what kind of recording
        .init(row: "atype", pill: "78 rpm", collections: ["georgeblood", "78rpm"], words: ["78rpm", "78 rpm", "shellac"], lucene: "collection:78rpm"),
        .init(row: "atype", pill: "Old-time radio", collections: ["oldtimeradio", "otr"], words: ["radio", "otr", "broadcast"], lucene: "collection:oldtimeradio"),
        .init(row: "atype", pill: "Audiobook", collections: ["librivoxaudio", "audio_bookspoetry"], words: ["audiobook", "librivox"], lucene: "collection:librivoxaudio"),
        .init(row: "atype", pill: "Podcast", collections: ["podcasts"], words: ["podcast"]),
        .init(row: "atype", pill: "Netlabel", collections: ["netlabels"]),
        .init(row: "atype", pill: "Spoken word", words: ["lecture", "speech", "spoken word", "interview", "sermon"]),

        // Books & magazines
        .init(row: "ttype", pill: "Comic", collections: ["comics", "comicbooks", "comic_books"], words: ["comic", "comics", "manga"]),
        .init(row: "ttype", pill: "Newspaper", collections: ["newspapers"], words: ["newspaper", "gazette"]),
        .init(row: "ttype", pill: "Manual", collections: ["manuals", "computermanuals", "manuals_contributions"], words: ["manual", "handbook", "guide"]),
        .init(row: "ttype", pill: "Catalog", words: ["catalog", "catalogue", "brochure"]),
        .init(row: "ttype", pill: "Magazine", collections: ["magazine_rack", "pulpmagazinearchive", "computermagazines", "periodicals"], words: ["magazine", "zine", "issue"]),

        // Software platforms
        .init(row: "platform", pill: "MS-DOS", collections: ["softwarelibrary_msdos", "msdos"], words: ["dos", "ms-dos"]),
        .init(row: "platform", pill: "Windows 3.x", collections: ["softwarelibrary_win3", "win3x"]),
        .init(row: "platform", pill: "Apple II", collections: ["softwarelibrary_apple", "apple_ii", "apple2"], words: ["apple ii"]),
        .init(row: "platform", pill: "Classic Mac", collections: ["softwarelibrary_mac", "macintosh"], words: ["macintosh"]),
        .init(row: "platform", pill: "C64", collections: ["softwarelibrary_c64", "c64"], words: ["commodore 64", "c64"]),
        .init(row: "platform", pill: "Amiga", collections: ["softwarelibrary_amiga", "amiga"], words: ["amiga"]),
        .init(row: "platform", pill: "Atari", collections: ["softwarelibrary_atari", "atari"], words: ["atari"]),
        .init(row: "platform", pill: "ZX Spectrum", collections: ["softwarelibrary_zx", "zx_spectrum"], words: ["spectrum"]),
        .init(row: "platform", pill: "Arcade", collections: ["internetarcade"], words: ["arcade"]),
        .init(row: "platform", pill: "Consoles", collections: ["consolelivingroom", "softwarelibrary_console"], words: ["nes", "snes", "genesis", "atari 2600"]),
        .init(row: "platform", pill: "Flash", collections: ["softwarelibrary_flash"], words: ["flash"]),

        // Photos & maps
        .init(row: "itype", pill: "Map", collections: ["maps", "mapsandatlases"], words: ["map", "maps", "atlas", "carte", "cartes"]),
        .init(row: "itype", pill: "Poster", words: ["poster", "posters", "affiche"]),
        .init(row: "itype", pill: "Postcard", words: ["postcard", "postcards", "carte postale"]),
        .init(row: "itype", pill: "Art", words: ["painting", "drawing", "print", "engraving", "lithograph", "illustration"]),
        .init(row: "itype", pill: "Photo", words: ["photo", "photos", "photograph", "photographs", "photography", "snapshot"]),

        // File formats (a result can match several)
        .init(row: "vformat", pill: "MP4", formats: ["h.264", "mpeg4"], lucene: "format:\"h.264\""),
        .init(row: "vformat", pill: "MPEG-2", formats: ["mpeg2"]),
        .init(row: "vformat", pill: "Matroska", formats: ["matroska"]),
        .init(row: "vformat", pill: "Ogg", formats: ["ogg video", "theora"]),
        .init(row: "vformat", pill: "AVI / DivX", formats: ["divx", "cinepack", "avi", "xvid"]),
        .init(row: "aformat", pill: "FLAC", formats: ["flac"], lucene: "format:flac"),
        .init(row: "aformat", pill: "24-bit", formats: ["24bit"]),
        .init(row: "aformat", pill: "MP3", formats: ["mp3"]),
        .init(row: "aformat", pill: "Shorten", formats: ["shorten"]),
        .init(row: "aformat", pill: "WAV", formats: ["wave"]),
        .init(row: "tformat", pill: "PDF", formats: ["text pdf", "image container pdf", "additional text pdf"]),
        .init(row: "tformat", pill: "EPUB", formats: ["epub"]),
        .init(row: "tformat", pill: "Comic archive", formats: ["comic book"]),
        .init(row: "tformat", pill: "DjVu", formats: ["djvu"]),
        .init(row: "quality", pill: "HD", formats: ["h.264 hd", "hires mpeg4", "h.264 720p", "h.264 1080p", "mpeg4 hd"]),
    ]

    /// Friendly names for collections. Unknown ones are tidied automatically (underscores → spaces, title case).
    static let collectionNames: [String: String] = [
        "feature_films": "Feature films", "moviesandfilms": "Movies", "film_noir": "Film noir", "silent_films": "Silent films",
        "scifi_horror": "Sci-fi & horror", "comedy_films": "Comedy films", "cultmovies": "Cult movies",
        "classic_cartoons": "Classic cartoons", "prelinger": "Prelinger Archives", "classic_tv": "Classic TV",
        "classic_tv_commercials": "TV commercials", "newsandpublicaffairs": "News & public affairs",
        "etree": "Live Music Archive", "gratefuldead": "Grateful Dead", "georgeblood": "Great 78 Project",
        "78rpm": "78 rpm records", "oldtimeradio": "Old-time radio", "librivoxaudio": "LibriVox",
        "netlabels": "Netlabels", "audio_music": "Music", "opensource_audio": "Community audio",
        "magazine_rack": "Magazine rack", "pulpmagazinearchive": "Pulp magazines", "computermagazines": "Computer magazines",
        "americana": "American libraries", "toronto": "University of Toronto", "europeanlibraries": "European libraries",
        "internetarchivebooks": "Internet Archive books", "inlibrary": "Lending library", "printdisabled": "Print-disabled",
        "comics": "Comics", "softwarelibrary": "Software library", "softwarelibrary_msdos": "MS-DOS games",
        "softwarelibrary_msdos_games": "MS-DOS games", "internetarcade": "Internet Arcade", "consolelivingroom": "Console Living Room",
        "softwarelibrary_win3": "Windows 3.x", "tvarchive": "TV News Archive", "home_movies": "Home movies",
        "image_maps": "Maps", "flickrcommons": "Flickr Commons", "nasa": "NASA", "brooklynmuseum": "Brooklyn Museum",
        "smithsonian": "Smithsonian", "library_of_congress": "Library of Congress", "biodiversity": "Biodiversity Heritage Library",
    ]

    /// Collections that say nothing useful about the item; never shown as pills.
    static let hiddenCollections: Set<String> = [
        "opensource", "opensource_movies", "opensource_media", "opensource_audio", "community", "communitytexts",
        "communityaudio", "communityvideo", "additional_collections", "fav-", "printdisabled", "inlibrary",
        "lendinglibrary", "browserlending", "internetarchivebooks", "folkscanomy", "deemphasize", "no-preview",
        "stream_only", "test_collection", "uploads", "ia_misc",
    ]

    static let languageNames: [String: String] = [
        "eng": "English", "en": "English", "english": "English", "fre": "French", "fra": "French", "fr": "French", "french": "French",
        "ger": "German", "deu": "German", "de": "German", "german": "German", "spa": "Spanish", "es": "Spanish", "spanish": "Spanish",
        "ita": "Italian", "it": "Italian", "italian": "Italian", "jpn": "Japanese", "ja": "Japanese", "japanese": "Japanese",
        "rus": "Russian", "ru": "Russian", "russian": "Russian", "por": "Portuguese", "pt": "Portuguese", "dut": "Dutch", "nld": "Dutch",
        "chi": "Chinese", "zho": "Chinese", "lat": "Latin", "latin": "Latin", "heb": "Hebrew", "ara": "Arabic", "pol": "Polish",
    ]

    static func prettyCollection(_ id: String) -> String {
        if let n = collectionNames[id.lowercased()] { return n }
        let spaced = id.replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    static func isHidden(_ collection: String) -> Bool {
        let c = collection.lowercased()
        return hiddenCollections.contains(c) || c.hasPrefix("fav-") || c.hasPrefix("opensource")
    }
}
