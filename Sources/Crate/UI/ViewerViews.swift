import SwiftUI
import WebKit

// MARK: - Light table (photos, maps, posters) with deep zoom

struct ImageTarget: Codable, Hashable {
    var identifier: String
    var title: String
}

/// Every image in an item laid out like prints on a light table; click one to zoom in deeply.
struct LightTableView: View {
    let target: ImageTarget
    @State private var book: BookPages?
    @State private var error: String?
    @State private var selected: Int?

    var body: some View {
        Group {
            if let book {
                if let i = selected ?? (book.pages.count == 1 ? 0 : nil) {
                    ZoomView(page: book.pages[i], count: book.pages.count, index: i,
                             back: book.pages.count > 1 ? { selected = nil } : nil,
                             step: { d in selected = min(max(i + d, 0), book.pages.count - 1) })
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 18)], spacing: 18) {
                            ForEach(book.pages) { p in
                                Button { selected = p.id } label: {
                                    RemoteImage(url: p.url(width: 400), symbol: "photo", fit: true)
                                        .frame(height: 200)
                                        .padding(8)
                                        .background(Color(white: 0.96))
                                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(24)
                    }
                    .background(Color(white: 0.16))
                }
            } else if let error {
                ContentUnavailableView("Can't show this one here", systemImage: "photo", description: Text(error))
            } else {
                ProgressView("Laying out \(target.title)…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(target.title)
        .toolbar {
            Button {
                NSWorkspace.shared.open(URL(string: "https://archive.org/details/\(target.identifier)")!)
            } label: { Image(systemName: "safari") }.help("Open on archive.org")
        }
        .task {
            UsageJournal.shared.log("lighttable_open", ["id": target.identifier])
            do { book = try await BookPages.load(target.identifier) } catch { self.error = error.localizedDescription }
        }
    }
}

/// Pinch or scroll-zoom, drag to pan, double-click to toggle 1× / 3×. Loads a sharper image as you zoom.
struct ZoomView: View {
    let page: BookPages.Page
    let count: Int
    let index: Int
    var back: (() -> Void)?
    var step: (Int) -> Void

    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.08)
                RemoteImage(url: page.url(width: scale > 1.6 ? 3000 : 1600), symbol: "photo", store: .pages, fit: true)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { v in scale = min(max(base * v.magnification, 1), 8) }
                            .onEnded { _ in base = scale; if scale == 1 { offset = .zero; dragStart = .zero } }
                            .simultaneously(with: DragGesture()
                                .onChanged { v in
                                    guard scale > 1 else { return }
                                    offset = CGSize(width: dragStart.width + v.translation.width, height: dragStart.height + v.translation.height)
                                }
                                .onEnded { _ in dragStart = offset })
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            if scale > 1 { scale = 1; base = 1; offset = .zero; dragStart = .zero } else { scale = 3; base = 3 }
                        }
                    }
            }
            .clipped()
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 12) {
                if let back { Button { back() } label: { Label("Light table", systemImage: "square.grid.2x2") } }
                if count > 1 {
                    Button { reset(); step(-1) } label: { Image(systemName: "chevron.left") }.disabled(index == 0)
                    Text("\(index + 1) of \(count)").font(.caption.monospacedDigit())
                    Button { reset(); step(1) } label: { Image(systemName: "chevron.right") }.disabled(index >= count - 1)
                }
                Text("Pinch or double-click to zoom").font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
            .glassCard(radius: 12, padding: 6)
            .padding(14)
        }
    }

    private func reset() { scale = 1; base = 1; offset = .zero; dragStart = .zero }
}

// MARK: - Software: play it now

struct SoftwareTarget: Codable, Hashable {
    var identifier: String
    var title: String
}

/// archive.org's in-browser emulator, started only on click, with the item's screenshots and its manual.
struct SoftwareView: View {
    let target: SoftwareTarget
    @Environment(\.openWindow) private var openWindow
    @State private var playing = false
    @State private var shots: [URL] = []
    @State private var manual: Doc?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if playing {
                    EmbeddedPage(url: URL(string: "https://archive.org/embed/\(target.identifier)")!)
                } else {
                    VStack(spacing: 18) {
                        RemoteImage(url: shots.first ?? URL(string: "https://archive.org/services/img/\(target.identifier)")!,
                                    symbol: "desktopcomputer", fit: true)
                            .frame(maxWidth: 520, maxHeight: 340)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .opacity(0.85)
                        Button {
                            playing = true
                            UsageJournal.shared.log("emulator_start", ["id": target.identifier])
                        } label: {
                            Label("Play now", systemImage: "play.fill").font(.title3.weight(.semibold)).padding(.horizontal, 12)
                        }
                        .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.large)
                        Text("Runs in archive.org's emulator. Click inside it to give it the keyboard.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !shots.isEmpty || manual != nil {
                HStack(spacing: 10) {
                    if let manual {
                        Button {
                            openWindow(id: "reader", value: ReaderTarget(identifier: manual.id, title: manual.title))
                        } label: { Label("Manual", systemImage: "book") }
                        .help(manual.title)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(shots, id: \.self) { u in
                                RemoteImage(url: u, symbol: "photo")
                                    .frame(width: 120, height: 80)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                }
                .padding(10)
                .frame(height: 100)
                .background(Color(white: 0.08))
            }
        }
        .navigationTitle(target.title)
        .toolbar {
            if playing {
                Button { playing = false } label: { Image(systemName: "stop.fill") }.help("Stop the emulator")
            }
            Button {
                NSWorkspace.shared.open(URL(string: "https://archive.org/details/\(target.identifier)")!)
            } label: { Image(systemName: "safari") }.help("Open on archive.org")
        }
        .task { await loadExtras() }
    }

    private func loadExtras() async {
        let client = IAClient()
        if let meta = try? await client.metadata(target.identifier) {
            shots = meta.files
                .filter { f in ["png", "jpeg", "jpg", "animated gif", "gif"].contains { f.format.lowercased() == $0 || f.format.lowercased().contains($0) } }
                .filter { !$0.name.contains("__ia_thumb") && !$0.name.hasSuffix("_thumb.jpg") && $0.size > 8_000 }
                .prefix(12)
                .map { IAClient.downloadURL(target.identifier, $0.name) }
        }
        // Look for the game's manual among archive.org's texts.
        let title = SearchPlan.escape(Grouper.normalize(target.title))
        guard !title.isEmpty else { return }
        let q = "title:(\(title)) AND (manual OR manuals) AND mediatype:texts"
        manual = try? await client.advancedSearch(q, rows: 5).docs.first
    }
}

/// A web page inside the app (only used for archive.org's emulator embed).
struct EmbeddedPage: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.load(URLRequest(url: url))
        return v
    }
    func updateNSView(_ v: WKWebView, context: Context) {}
}
