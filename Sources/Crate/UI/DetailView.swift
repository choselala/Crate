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

    private var doc: Doc { group.members.first { $0.id == chosen } ?? group.best }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !group.why.isEmpty || !doc.snippets.isEmpty { why }
                if group.copies > 1 {
                    if group.kind == .texts { coverWall } else { copies }
                }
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
            Thumbnail(url: doc.thumbnailURL, symbol: group.kind.symbol)
                .frame(width: 150, height: group.kind == .movies ? 220 : 150)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 8) {
                Text(group.kind.title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(group.title).font(.title.weight(.semibold)).textSelection(.enabled)
                Text(group.subtitle).foregroundStyle(.secondary)
                Text(doc.id).font(.caption.monospaced()).foregroundStyle(.tertiary).textSelection(.enabled)
                HStack(spacing: 8) {
                    if group.isPlayable {
                        Button {
                            openWindow(id: "player", value: PlayerTarget(queue: [group.playerItem(doc)]))
                        } label: {
                            Label(group.kind == .liveAudio || group.kind == .audio ? "Listen" : "Play",
                                  systemImage: group.kind == .liveAudio || group.kind == .audio ? "headphones" : "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("p", modifiers: .command)
                    }
                    if group.kind == .texts {
                        Button { read(doc) } label: { Label("Read", systemImage: "book") }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut("r", modifiers: .command)
                    }
                    if group.kind == .texts || group.isPlayable {
                        Button { Archive.open(doc, from: "detail") } label: {
                            Label("Open on archive.org", systemImage: "safari")
                        }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.return, modifiers: .command)
                    } else {
                        Button { Archive.open(doc, from: "detail") } label: {
                            Label("Open on archive.org", systemImage: "safari")
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                    }

                    Button { startDownload() } label: {
                        Label(downloadLabel, systemImage: "arrow.down.circle")
                    }
                    .disabled(bestFiles.isEmpty)
                    .help(bestFiles.isEmpty ? (meta?.isRestricted == true ? "Stream-only on archive.org" : "Loading files…") : bestFiles.map(\.name).joined(separator: "\n"))

                    Button { library.toggleFavorite(group) } label: {
                        Image(systemName: library.isFavorite(group.best.id) ? "heart.fill" : "heart")
                            .foregroundStyle(library.isFavorite(group.best.id) ? Color.pink : Color.primary)
                    }
                    .help("Favorite")
                }
                .controlSize(.large)
                .padding(.top, 6)
                if meta?.isRestricted == true {
                    Label("Stream-only: play it on archive.org", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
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
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(shown) { f in
                        HStack {
                            Image(systemName: f.isPrivate ? "lock" : "doc")
                                .foregroundStyle(.secondary)
                            Text(f.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(f.format).font(.caption).foregroundStyle(.secondary)
                            Text(f.size > 0 ? ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file) : "")
                                .font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
                            Button { downloader.download(identifier: doc.id, title: group.title, files: [f]) } label: {
                                Image(systemName: "arrow.down.circle")
                            }
                            .buttonStyle(.borderless).disabled(f.isPrivate)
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
        openWindow(id: "reader", value: ReaderTarget(identifier: d.id, title: d.title))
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
        loading = true
        meta = await engine.metadata(for: doc.id)
        loading = false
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
