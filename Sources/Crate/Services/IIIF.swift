import Foundation

/// Pages of a book or magazine, from archive.org's IIIF manifest (with the BookReader page URLs as a fallback).
struct BookPages: Sendable {
    struct Page: Identifiable, Sendable, Hashable {
        let id: Int              // 0-based
        let label: String
        let service: String?     // IIIF Image API base, when known
        let full: String?        // a full-size image URL from the manifest
        let aspect: Double       // height / width
        let identifier: String

        /// An image at roughly `width` pixels wide.
        func url(width: Int) -> URL {
            if let service {
                return URL(string: "\(service)/full/\(width),/0/default.jpg")!
            }
            if let full, full.contains("/full/") {
                let s = full.replacingOccurrences(of: "/full/max/", with: "/full/\(width),/")
                    .replacingOccurrences(of: "/full/full/", with: "/full/\(width),/")
                if let u = URL(string: s) { return u }
            }
            return URL(string: "https://archive.org/download/\(identifier)/page/n\(id)_w\(width).jpg")!
        }
    }

    let identifier: String
    let title: String
    let pages: [Page]

    static func load(_ identifier: String) async throws -> BookPages {
        let client = IAClient()
        var req = URLRequest(url: URL(string: "https://iiif.archive.org/iiif/\(identifier)/manifest.json")!)
        req.setValue(IAClient.userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 25
        if let (data, resp) = try? await client.session.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
            let pages = parse(json, identifier: identifier)
            if !pages.isEmpty {
                let title = label(json["label"]) ?? identifier
                return BookPages(identifier: identifier, title: title, pages: pages)
            }
        }
        // Fallback: page count from metadata, images from BookReader's page URLs.
        let meta = try await client.metadata(identifier)
        let count = meta.fields["imagecount"]?.int ?? 0
        guard count > 0 else { throw IAClient.IAError.api("No readable pages (this may be a lending-only item).") }
        let title = meta.fields["title"]?.string ?? identifier
        let pages = (0..<count).map {
            Page(id: $0, label: "\($0 + 1)", service: nil, full: nil, aspect: 1.3, identifier: identifier)
        }
        return BookPages(identifier: identifier, title: title, pages: pages)
    }

    private static func parse(_ m: JSONValue, identifier: String) -> [Page] {
        // IIIF 3: items = canvases; v2: sequences[0].canvases
        let canvases = m["items"]?.array ?? m["sequences"]?.array?.first?["canvases"]?.array ?? []
        return canvases.enumerated().compactMap { i, c in
            let w = Double(c["width"]?.int ?? 1000), h = Double(c["height"]?.int ?? 1300)
            // v3: canvas.items[0].items[0].body ; v2: canvas.images[0].resource
            let body = c["items"]?.array?.first?["items"]?.array?.first?["body"]
                ?? c["images"]?.array?.first?["resource"]
            guard let body else { return nil }
            let full = body["id"]?.string ?? body["@id"]?.string
            let svc = body["service"]?.array?.first ?? body["service"]
            let service = (svc?["id"]?.string ?? svc?["@id"]?.string).map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            return Page(id: i, label: label(c["label"]) ?? "\(i + 1)", service: service, full: full,
                        aspect: w > 0 ? h / w : 1.3, identifier: identifier)
        }
    }

    /// IIIF labels are a string, or a language map like {"none": ["n1"]}.
    private static func label(_ v: JSONValue?) -> String? {
        guard let v else { return nil }
        if let s = v.string, v.object == nil { return s }
        return v.object?.values.first?.strings.first
    }
}
