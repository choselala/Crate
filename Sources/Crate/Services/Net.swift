import AdonisKit
import Foundation

/// Crate's one web client: AdonisKit's `PoliteNet` with Crate's name, request rates and usage journal.
/// Refusals are written to the usage journal so the scheduled tune-ups can see which site pushed back.
enum Net {
    typealias NetError = PoliteNet.NetError

    static let userAgent = "Crate/0.1 (personal archive.org browser for macOS; +https://github.com/choselala/crate)"

    /// Requests per second, per site. Conservative on purpose: Crate is one person clicking.
    private static let rates: [String: Double] = [
        "archive.org": 8, "be-api.us.archive.org": 2, "iiif.archive.org": 10,
        "api.themoviedb.org": 15, "www.omdbapi.com": 5, "api.tavily.com": 1,
        "query.wikidata.org": 1.3, "www.wikidata.org": 3, "musicbrainz.org": 0.67,
        "openlibrary.org": 3, "api.setlist.fm": 1.5, "api.github.com": 1,
    ]

    static let shared = PoliteNet(
        appName: "Crate", userAgent: userAgent, rates: rates,
        cacheDir: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Crate/net", isDirectory: true),
        siteKey: { siteKey($0) },
        expectsJSON: { expectsJSON($0) },
        onPushback: { p in
            Task { @MainActor in
                UsageJournal.shared.log("net_pushback", ["host": p.host, "code": p.code, "slowed": p.slowed, "refused": p.refused, "bot": p.botChecks])
            }
        })

    /// archive.org's many hosts (ia800…, www.) share one budget; others are per host.
    private static func siteKey(_ host: String) -> String {
        if host == "archive.org" || host == "www.archive.org" || host.hasSuffix(".archive.org") && host.hasPrefix("ia") { return "archive.org" }
        return host
    }

    private static func expectsJSON(_ r: URLRequest) -> Bool {
        let u = r.url?.absoluteString ?? ""
        return PoliteNet.usuallyJSON(r) || u.contains("/metadata/") || u.contains("/services/")
    }
}

extension TimeInterval {
    static let day: TimeInterval = 86_400
}
