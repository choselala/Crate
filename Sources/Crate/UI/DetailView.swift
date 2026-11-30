import SwiftUI
import AppKit

struct DetailView: View {
    @Environment(SearchEngine.self) private var engine
    @Environment(Library.self) private var library
    @Environment(Downloader.self) private var downloader
    @Environment(\.openWindow) private var openWindow
    let group: WorkGroup

    @State private var chosen: Doc.ID?
    @State private var meta: IAClient.ItemMetadata?
    @State private var loading = false
    @State private var showAllFiles = false
    @State private var checks: [CrossCheck] = []

    private var doc: Doc { group.members.first { $0.id == chosen } ?? group.best }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !group.why.isEmpty || !doc.snippets.isEmpty { why }
                if group.copies > 1 {
                    if group.kind == .texts { coverWall } else { copies }
                }
                if !checks.isEmpty { crossChecks }
                files
                if !doc.description.isEmpty {
                    section("About") {
                        Text(String(doc.description.prefix(900)) + (doc.description.count > 900 ? "…" : ""))
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(22)
        }
        .background(Ambient(url: doc.thumbnailURL))
        .task(id: doc.id) { await load() }
        .onChange(of: group.id) { _, _ in chosen = nil; showAllFiles = false }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 18) {
            Thumbnail(url: doc.id == group.best.id ? group.artURL : doc.thumbnailURL, symbol: group.kind.symbol)
                .frame(width: 150, height: group.kind == .movies ? 220 : 150)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 8) {
                Text(group.kind.title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(group.title).font(.title2.weight(.semibold)).lineLimit(5).textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(group.subtitle).foregroundStyle(.secondary)
                    if let r = group.imdbRating, let tt = group.imdbID {
                        Button { NSWorkspace.shared.open(URL(string: "https://www.imdb.com/title/\(tt)/")!) } label: { IMDbBadge(rating: r) }
                            .buttonStyle(.plain).help("Open on IMDb")
                    }
                    if let role = group.role { Text(role.label).font(.caption.weight(.semibold)).foregroundStyle(role == .feature ? Theme.accent : .secondary) }
                }
                Text(doc.id).font(.caption.monospaced()).foregroundStyle(.tertiary).textSelection(.enabled)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { headerButtons(compact: false) }
                    HStack(spacing: 8) { headerButtons(compact: true) }
                }
                .controlSize(.large)
                .padding(.top, 6)
                if doc.lending != .free {
                    Label(Account.shared.loan(doc.id)?.summary ?? (doc.lending == .borrowable ? "Lending library · borrow free with your archive.org account" : "Restricted: print-disabled access only"),
                          systemImage: "books.vertical").font(.caption).foregroundStyle(.secondary)
                } else if meta?.isRestricted == true {
                    Label("Stream-only: play it on archive.org", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Main actions. In a narrow panel the secondary ones shrink to icons instead of being cut off.
    @ViewBuilder
    private func headerButtons(compact: Bool) -> some View {
        let exp = Experience.label(group, doc)
        if let exp {
            Button { Experience.open(group, doc, with: openWindow) } label: { Label(exp.0, systemImage: exp.1) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("p", modifiers: .command)
        }
        Group {
            if exp != nil {
                Button { Archive.open(doc, from: "detail") } label: { Label("archive.org", systemImage: "safari") }
                    .buttonStyle(.bordered)
            } else {
                Button { Archive.open(doc, from: "detail") } label: { Label("Open on archive.org", systemImage: "safari") }
                    .buttonStyle(.borderedProminent)
            }
        }
        .keyboardShortcut(.return, modifiers: .command)
        .help("Open on archive.org (⌘↩)")
        Button { startDownload() } label: {
            if compact { Image(systemName: "arrow.down.circle") } else { Label(downloadLabel, systemImage: "arrow.down.circle") }
        }
        .disabled(bestFiles.isEmpty)
        .help(bestFiles.isEmpty ? (doc.lending != .free ? "Lending-library book: borrow it to read" : meta?.isRestricted == true ? "Stream-only on archive.org" : "Loading files…") : downloadLabel + "\n" + bestFiles.map(\.name).joined(separator: "\n"))
        Button { library.toggleFavorite(group) } label: {
            Image(systemName: library.isFavorite(group.best.id) ? "heart.fill" : "heart")
                .foregroundStyle(library.isFavorite(group.best.id) ? Color.pink : Color.primary)
        }
        .help("Favorite")
    }

    private var why: some View {
        section("Why it’s here") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(group.why, id: \.self) { Label($0, systemImage: "checkmark.circle").font(.callout) }
                ForEach(doc.snippets, id: \.self) { s in
                    Text("“\(s)”").font(.callout).italic().padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var copies: some View {
        section(group.kind == .liveAudio ? "Sources (\(group.copies))" : group.kind == .texts ? "Issues (\(group.copies))" : "Copies (\(group.copies))") {
            VStack(spacing: 2) {
                ForEach(group.members) { m in
                    let isOn = m.id == doc.id
                    Button { chosen = m.id } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.title).lineLimit(1)
                                Text(copyDetail(m)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if m.id == group.best.id { Text("best").font(.caption.weight(.semibold)).foregroundStyle(.tint) }
                            Button { Archive.open(m, from: "detail-copy") } label: { Image(systemName: "arrow.up.right.square") }
                                .buttonStyle(.borderless).help("Open this copy on archive.org")
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(isOn ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var files: some View {
        section("Files") {
            if loading && meta == nil {
                ProgressView().controlSize(.small)
            } else if let meta {
                let shown = showAllFiles ? meta.files.filter { !$0.name.hasSuffix("_meta.xml") && !$0.name.hasSuffix("_files.xml") } : bestFiles
                if shown.isEmpty && !showAllFiles {
                    Text(doc.lending != .free ? "Borrowed books are read in Crate; their files are DRM-locked for Adobe Digital Editions or Thorium." : "No downloadable files.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(shown) { f in
                        HStack {
                            Image(systemName: f.isPrivate || f.isEncrypted ? "lock" : "doc")
                                .foregroundStyle(.secondary)
                            Text(f.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(f.format).font(.caption).foregroundStyle(.secondary)
                            Text(f.size > 0 ? ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file) : "")
                                .font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
                            Button { downloader.download(identifier: doc.id, title: group.title, files: [f]) } label: {
                                Image(systemName: "arrow.down.circle")
                            }
                            .buttonStyle(.borderless).disabled(f.isPrivate || f.isEncrypted)
                            .help(f.isEncrypted ? "DRM-locked (LCP/ACS): opens only in Thorium or Adobe Digital Editions after borrowing" : "Download")
                        }
                        .font(.callout)
                    }
                    Button(showAllFiles ? "Show best files only" : "Show all \(meta.files.count) files") { showAllFiles.toggle() }
                        .buttonStyle(.link).padding(.top, 4)
                }
            }
        }
    }

    /// Magazine runs: every issue's cover, grouped by year. Click a cover to read that issue.
    private var coverWall: some View {
        let byYear = Dictionary(grouping: group.members) { $0.year ?? 0 }
        let years = byYear.keys.sorted()
        return section("Issues (\(group.copies))") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(years, id: \.self) { y in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(y == 0 ? "Undated" : String(y)).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64, maximum: 84), spacing: 8)], spacing: 8) {
                            ForEach((byYear[y] ?? []).sorted { $0.date < $1.date }) { m in
                                Button { read(m) } label: {
                                    Color.clear.aspectRatio(0.75, contentMode: .fit)
                                        .overlay { RemoteImage(url: m.thumbnailURL, symbol: "book") }
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(m.id == doc.id ? Theme.accent : Theme.stroke, lineWidth: m.id == doc.id ? 2 : 1))
                                }
                                .buttonStyle(.plain)
                                .help(m.title)
                                .contextMenu {
                                    Button("Read") { read(m) }
                                    Button("Show details") { chosen = m.id }
                                    Button("Open on archive.org") { Archive.open(m, from: "cover-wall") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func read(_ d: Doc) {
        openWindow(id: "reader", value: ReaderTarget(identifier: d.id, title: d.title, lending: d.lending != .free ? true : nil))
    }

    // MARK: Helpers

    private var bestFiles: [IAClient.IAFile] {
        meta.map { SearchEngine.bestFiles($0, kind: group.kind) } ?? []
    }

    private var downloadLabel: String {
        let files = bestFiles
        guard !files.isEmpty else { return "Download" }
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        let size = total > 0 ? " · " + ByteCountFormatter.string(fromByteCount: total, countStyle: .file) : ""
        return files.count == 1 ? "Download\(size)" : "Download \(files.count) files\(size)"
    }

    private func startDownload() {
        downloader.download(identifier: doc.id, title: group.title, files: bestFiles)
    }

    private func copyDetail(_ m: Doc) -> String {
        var parts: [String] = []
        if m.kind == .liveAudio { parts.append(m.isSoundboard ? "SBD" : m.isMatrix ? "Matrix" : "AUD") }
        let fmts = m.formats.filter { IAClient.isMediaFormat($0) }.prefix(3)
        if !fmts.isEmpty { parts.append(fmts.joined(separator: ", ")) }
        if m.itemSize > 0 { parts.append(ByteCountFormatter.string(fromByteCount: m.itemSize, countStyle: .file)) }
        parts.append("\(m.downloads.formatted()) downloads")
        return parts.joined(separator: " · ")
    }

    private func load() async {
        meta = nil
        checks = []
        loading = true
        meta = await engine.metadata(for: doc.id)
        loading = false
        let found = await CrossRef.checks(group: group, doc: doc, meta: meta)
        if !Task.isCancelled { withAnimation(.snappy) { checks = found } }
    }

    /// Other sources that agree (or don't) with this item: page counts, track lists, running times.
    private var crossChecks: some View {
        section("Cross-checked") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(checks) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: c.ok == true ? "checkmark.seal.fill" : c.ok == false ? "exclamationmark.triangle.fill" : "info.circle")
                            .foregroundStyle(c.ok == true ? Color.green : c.ok == false ? Color.orange : Color.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.source).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(c.text).font(.callout)
                        }
                        Spacer(minLength: 0)
                        if let u = c.url {
                            Button { NSWorkspace.shared.open(u) } label: { Image(systemName: "arrow.up.right.square") }
                                .buttonStyle(.borderless).help("Open on \(c.source)")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}
