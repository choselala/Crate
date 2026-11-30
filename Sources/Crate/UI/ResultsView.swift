import SwiftUI
import AppKit

struct ResultsView: View {
    @Environment(SearchEngine.self) private var engine
    @Environment(\.openWindow) private var openWindow
    @Binding var selection: WorkGroup.ID?
    var showKind: (MediaKind?) -> Void = { _ in }

    private let cardWidth: CGFloat = 168

    var body: some View {
        let items = engine.visibleGroups
        let selected = items.first { $0.id == selection }
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let plan = engine.plan {
                    VStack(alignment: .leading, spacing: 0) {
                        PlanBar(plan: plan)
                        FilterRows(showKind: showKind)
                    }
                }
                if items.isEmpty {
                    Group {
                        if engine.isSearching {
                            ProgressView("Searching…")
                        } else {
                            ContentUnavailableView("Nothing here yet", systemImage: "magnifyingglass",
                                                   description: Text(engine.plan == nil ? "Type a request above, or pick one in Discover." : "Try removing a token or a filter."))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 360)
                } else {
                    HeroView(group: items[0]) { selection = items[0].id }
                        .padding(.horizontal, 16)

                    if engine.kindFilter == nil {
                        let rest = Array(items.dropFirst())
                        ForEach(MediaKind.allCases) { kind in
                            let row = rest.filter { $0.kind == kind && !($0.role?.isExtra ?? false) }
                            if !row.isEmpty { shelf(kind, Array(row.prefix(24)), total: row.count) }
                            if kind == .movies {
                                let extras = rest.filter { ($0.kind == .movies || $0.kind == .video) && ($0.role?.isExtra ?? false) }
                                if !extras.isEmpty { extrasShelf(Array(extras.prefix(24))) }
                            }
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth, maximum: 230), spacing: 16)], spacing: 20) {
                            ForEach(items.dropFirst()) { g in card(g) }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.bottom, 24)
            .animation(.snappy, value: items.map(\.id))
        }
        .background(Ambient(url: (selected ?? items.first)?.artURL))
    }

    private func shelf(_ kind: MediaKind, _ row: [WorkGroup], total: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label(kind.title, systemImage: kind.symbol).font(.title3.weight(.bold))
                Text("\(total)").foregroundStyle(.secondary)
                Spacer()
                if kind == .video || kind == .audio {
                    Button {
                        openWindow(id: "player", value: PlayerTarget(queue: row.prefix(40).map { $0.playerItem() }, surf: true))
                    } label: {
                        Label(kind == .video ? "Channel surf" : "Play all", systemImage: kind == .video ? "tv" : "play.circle")
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .help(kind == .video ? "Play these back to back, like flipping channels (→ skips)" : "Play these one after another")
                }
                if total > row.count {
                    Button("See all") { showKind(kind) }.buttonStyle(.link).tint(Theme.accent)
                }
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(row) { g in card(g).frame(width: kind == .movies ? cardWidth : cardWidth * 1.15) }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// Trailers, newsreels and clips: kept, but on their own shelf so the film itself leads.
    private func extrasShelf(_ row: [WorkGroup]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("Trailers, newsreels & clips", systemImage: "film.stack").font(.title3.weight(.bold))
                Text("\(row.count)").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(row) { g in card(g).frame(width: cardWidth * 1.15) }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func card(_ g: WorkGroup) -> some View {
        ResultCard(group: g, selected: selection == g.id)
            .onTapGesture { selection = g.id }
            .simultaneousGesture(TapGesture(count: 2).onEnded { Archive.open(g.best, from: "card-doubleclick") })
    }
}

/// The featured best match: artwork-backed, glassy, with the main actions one click away.
struct HeroView: View {
    @Environment(Library.self) private var library
    @Environment(\.openWindow) private var openWindow
    @Environment(Downloader.self) private var downloader
    let group: WorkGroup
    let select: () -> Void

    var body: some View {
        let d = group.best
        HStack(alignment: .bottom, spacing: 24) {
                RemoteImage(url: group.artURL, symbol: group.kind.symbol)
                    .frame(width: group.kind == .movies ? 140 : 180, height: group.kind == .movies ? 206 : 180)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
                VStack(alignment: .leading, spacing: 8) {
                    Text(eyebrow).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(Theme.accent)
                    Text(group.title).font(.system(size: 34, weight: .bold)).lineLimit(2).minimumScaleFactor(0.5)
                    HStack(spacing: 8) {
                        Text(group.subtitle).font(.title3).foregroundStyle(.secondary)
                        if let r = group.imdbRating { IMDbBadge(rating: r) }
                        if let rt = group.realRuntime { Text(rt.runtimeLabel).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                    if let why = group.why.first { Text(why).font(.callout).foregroundStyle(.secondary) }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { actions(d) }
                        VStack(alignment: .leading, spacing: 8) { actions(d) }
                    }
                    .controlSize(.large)
                    .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            .padding(24)
        .frame(maxWidth: .infinity, minHeight: 280, alignment: .bottomLeading)
        .background {
            ZStack {
                RemoteImage(url: group.backdropURL ?? group.artURL, symbol: group.kind.symbol)
                    .blur(radius: group.backdropURL == nil ? 40 : 6).scaleEffect(1.3).opacity(0.75)
                LinearGradient(colors: [Theme.base.opacity(0.95), Theme.base.opacity(0.55), Theme.base.opacity(0.15)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.stroke))
        .contentShape(Rectangle())
        .onTapGesture { select() }
    }

    @ViewBuilder
    private func actions(_ d: Doc) -> some View {
                        if let exp = Experience.label(group, d) {
                            Button { Experience.open(group, d, with: openWindow) } label: {
                                Label(exp.0, systemImage: exp.1).padding(.horizontal, 6)
                            }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)
                        }
                        Button { Archive.open(d, from: "hero") } label: {
                            Label("Open on archive.org", systemImage: "safari").padding(.horizontal, 6)
                        }
                        .buttonStyle(.bordered)
                        Button { select() } label: { Label("Details", systemImage: "info.circle") }
                            .buttonStyle(.bordered)
                        Button { library.toggleFavorite(group) } label: {
                            Image(systemName: library.isFavorite(d.id) ? "heart.fill" : "heart")
                                .foregroundStyle(library.isFavorite(d.id) ? Color.pink : Color.primary)
                        }
                        .buttonStyle(.bordered).help("Favorite")
    }

    private var eyebrow: String {
        var parts = ["BEST MATCH", group.kind.title.uppercased()]
        if group.copies > 1 {
            parts.append(group.kind == .liveAudio ? "\(group.copies) SOURCES" : group.kind == .texts ? "\(group.copies) ISSUES" : "\(group.copies) COPIES GROUPED")
        }
        return parts.joined(separator: " · ")
    }
}

/// What the app understood, as removable tokens. One click undoes a bad guess.
struct PlanBar: View {
    @Environment(SearchEngine.self) private var engine
    @Environment(Library.self) private var library
    let plan: SearchPlan

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: plan.source == "rules" ? "text.magnifyingglass" : "apple.intelligence")
                    .foregroundStyle(.secondary)
                    .help("Understood via \(plan.source)")
                ForEach(plan.tokens.map { TokenChip(token: $0.0, label: $0.1) }) { chip in
                    Button { engine.remove(chip.token) } label: {
                        HStack(spacing: 4) {
                            Text(chip.label)
                            Image(systemName: "xmark").font(.caption2.weight(.bold)).opacity(0.6)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Remove and search again")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .overlay(alignment: .trailing) {
            let watched = library.isWatched(plan.phrase)
            Button {
                let lucene = plan.effectiveKinds.flatMap { plan.luceneQueries(for: $0) }
                library.toggleWatch(query: plan.phrase, lucene: lucene, seen: engine.groups.flatMap { $0.members.map(\.id) })
            } label: {
                Label(watched ? "Watching" : "Watch", systemImage: watched ? "star.fill" : "star")
                    .font(.callout)
                    .foregroundStyle(watched ? Theme.accent : Color.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 12)
            .help(watched ? "Stop watching this search" : "Watch this search — Discover will show new uploads that match")
        }
    }
}

struct TokenChip: Identifiable {
    let token: SearchPlan.Token
    let label: String
    var id: String { token.id }
}

/// RARBG-style filter rows: a label on the left, one choice per row, live counts. Instant; no new query
/// unless a choice leaves too few results, then Crate fetches more that match it.
struct FilterRows: View {
    @Environment(SearchEngine.self) private var engine
    var showKind: (MediaKind?) -> Void

    var body: some View {
        let rows = engine.filterRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows) { row in
                    HStack(alignment: .center, spacing: 10) {
                        Text(row.label.uppercased())
                            .font(.caption.weight(.semibold)).tracking(0.6)
                            .foregroundStyle(.secondary)
                            .frame(width: 92, alignment: .leading)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(row.pills) { pill in pillButton(row, pill) }
                            }
                        }
                    }
                }
                if !engine.picks.isEmpty || engine.fetchingMore {
                    HStack {
                        if engine.fetchingMore { ProgressView().controlSize(.small); Text("Fetching more…").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if !engine.picks.isEmpty {
                            Button("Clear filters") { engine.clearPicks() }.buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private func pillButton(_ row: FilterRowModel, _ pill: FilterPill) -> some View {
        let on = row.id == "category" ? engine.kindFilter?.rawValue == pill.value : engine.picks[row.id] == pill.value
        return Button {
            if row.id == "category" { showKind(on ? nil : MediaKind(rawValue: pill.value)) }
            else { withAnimation(.snappy) { engine.pick(row.id, pill.value) } }
        } label: {
            HStack(spacing: 5) {
                if row.id == "themes" { Image(systemName: "apple.intelligence").font(.caption2) }
                Text(pill.label)
                Text("\(pill.count)").font(.caption.monospacedDigit()).opacity(0.6)
            }
            .font(.callout.weight(on ? .semibold : .regular))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.raised), in: Capsule())
            .foregroundStyle(on ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
        }
        .buttonStyle(.plain)
        .help(row.id == "themes" ? "Theme suggested by Apple Intelligence from these results" : on ? "Click again to clear" : "Show only \(pill.label)")
    }
}

struct ResultCard: View {
    @Environment(Library.self) private var library
    let group: WorkGroup
    let selected: Bool

    private var aspect: CGFloat {
        switch group.kind {
        case .movies: 2.0 / 3.0
        case .texts: 3.0 / 4.0
        case .liveAudio, .audio: 1
        case .video, .software: 4.0 / 3.0
        case .images: 1
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay { Thumbnail(url: group.artURL, symbol: group.kind.symbol) }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .topTrailing) {
                    Button { library.toggleFavorite(group) } label: {
                        Image(systemName: library.isFavorite(group.best.id) ? "heart.fill" : "heart")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(library.isFavorite(group.best.id) ? Color.pink : Color.white)
                            .padding(7)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .help("Favorite")
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 4) {
                        if group.copies > 1 { Badge(text: "×\(group.copies)") }
                        if let r = group.role, r != .feature { Badge(text: r.label.uppercased()) }
                        if group.role == .feature, let rt = group.uploadRuntime { Badge(text: rt.runtimeLabel) }
                        if let rating = group.imdbRating { IMDbBadge(rating: rating) }
                        if group.kind == .liveAudio && group.best.isSoundboard { Badge(text: "SBD") }
                        if !group.best.snippets.isEmpty { Badge(text: "IN TEXT") }
                        if group.best.runsInBrowser { Badge(text: "PLAYS") }
                        if group.kind == .texts && group.best.lending == .borrowable { Badge(text: "BORROW") }
                    }
                    .padding(6)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(selected ? Theme.accent : Theme.stroke, lineWidth: selected ? 3 : 1)
                }
            Text(group.title).font(.callout.weight(.semibold)).lineLimit(2)
            Text(group.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Open on archive.org") { Archive.open(group.best, from: "card-menu") }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(group.best.detailsURL.absoluteString, forType: .string)
            }
            Button(library.isFavorite(group.best.id) ? "Remove from Favorites" : "Add to Favorites") { library.toggleFavorite(group) }
        }
    }
}

/// IMDb's yellow mark with the rating, as in Retitle.
struct IMDbBadge: View {
    let rating: String
    var body: some View {
        HStack(spacing: 3) {
            Text("IMDb")
                .font(.system(size: 9, weight: .black))
                .padding(.horizontal, 3).padding(.vertical, 1)
                .background(Color(red: 0.96, green: 0.77, blue: 0.09), in: RoundedRectangle(cornerRadius: 3))
                .foregroundStyle(.black)
            Text(rating).font(.caption2.weight(.bold)).foregroundStyle(.white)
        }
        .padding(.horizontal, 5).padding(.vertical, 3)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
        .help("IMDb rating")
    }
}

struct Badge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
            .foregroundStyle(.white)
    }
}

struct Thumbnail: View {
    let url: URL
    let symbol: String
    var body: some View { RemoteImage(url: url, symbol: symbol) }
}
