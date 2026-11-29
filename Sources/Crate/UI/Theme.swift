import SwiftUI
import AppKit
import CoreImage

/// A + C: UHF-style shelves and hero, Weather-style glass and artwork-tinted atmosphere.
/// Dark first; light mode is a dimmed "dusk" grey, never paper white.
enum Theme {
    static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }

    static let base = dynamic(dark: NSColor(red: 0.055, green: 0.058, blue: 0.075, alpha: 1),
                              light: NSColor(red: 0.80, green: 0.79, blue: 0.77, alpha: 1))
    static let raised = dynamic(dark: NSColor(white: 1, alpha: 0.06), light: NSColor(white: 0, alpha: 0.06))
    static let stroke = dynamic(dark: NSColor(white: 1, alpha: 0.10), light: NSColor(white: 0, alpha: 0.10))
    static let accent = dynamic(dark: NSColor(red: 1.0, green: 0.71, blue: 0.28, alpha: 1),
                                light: NSColor(red: 0.72, green: 0.42, blue: 0.05, alpha: 1))
}

/// Loads and caches artwork, and works out each image's average colour for the ambient tint.
@MainActor
final class ImageStore {
    static let shared = ImageStore(limit: 600)
    /// Book pages are big, so they get their own small cache (about 50 pages ≈ a few dozen MB).
    static let pages = ImageStore(limit: 50)
    private let cache = NSCache<NSURL, NSImage>()
    private var colors: [URL: Color] = [:]
    private var inflight: [URL: Task<NSImage?, Never>] = [:]
    private let ci = CIContext(options: [.workingColorSpace: NSNull()])

    init(limit: Int) { cache.countLimit = limit }

    func image(_ url: URL) async -> NSImage? {
        if let i = cache.object(forKey: url as NSURL) { return i }
        if let t = inflight[url] { return await t.value }
        let t = Task<NSImage?, Never> {
            var req = URLRequest(url: url)
            req.setValue(IAClient.userAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
            return NSImage(data: data)
        }
        inflight[url] = t
        let img = await t.value
        inflight[url] = nil
        if let img { cache.setObject(img, forKey: url as NSURL) }
        return img
    }

    func averageColor(_ url: URL) async -> Color? {
        if let c = colors[url] { return c }
        guard let img = await image(url),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIAreaAverage",
                                    parameters: [kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent)]),
              let out = filter.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        ci.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        // Lift greys a little so black-and-white artwork still gives a faint mood.
        let c = Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255)
        colors[url] = c
        return c
    }
}

/// Artwork with a soft placeholder; replaces AsyncImage so images are shared with the tint cache.
struct RemoteImage: View {
    let url: URL
    var symbol = "photo"
    var store: ImageStore = .shared
    var fit = false
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.raised)
            if let image {
                if fit {
                    Image(nsImage: image).resizable().scaledToFit().transition(.opacity)
                } else {
                    Image(nsImage: image).resizable().scaledToFill().transition(.opacity)
                }
            } else {
                Image(systemName: symbol).font(.title).foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            image = nil
            let img = await store.image(url)
            withAnimation(.easeOut(duration: 0.25)) { image = img }
        }
    }
}

/// The atmospheric background: the base colour washed with the current artwork's colour from the top.
struct Ambient: View {
    let url: URL?
    @State private var tint: Color = .clear

    var body: some View {
        ZStack {
            Theme.base
            RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.12), .clear],
                           center: UnitPoint(x: 0.35, y: -0.1), startRadius: 10, endRadius: 900)
        }
        .ignoresSafeArea()
        .task(id: url) {
            guard let url, let c = await ImageStore.shared.averageColor(url) else { return }
            withAnimation(.easeInOut(duration: 0.8)) { tint = c }
        }
    }
}

extension View {
    /// Weather-style glass card.
    func glassCard(radius: CGFloat = 16, padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.stroke))
    }
}
