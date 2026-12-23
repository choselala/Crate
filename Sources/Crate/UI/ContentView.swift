import SwiftUI

enum SidebarItem: Hashable {
    case discover, all, kind(MediaKind), favorites, downloads, history
}

struct ContentView: View {
    @Environment(SearchEngine.self) private var engine
    @Environment(Library.self) private var library
    @Environment(Downloader.self) private var downloader
    @Environment(Updater.self) private var updater
    @State private var sidebar: SidebarItem? = .discover
    @State private var selection: WorkGroup.ID?
    /// An item opened from Favorites or History (may not be in the current results).
    @State private var pinned: WorkGroup?
    @State private var opening: String?

    var body: some View {
        @Bindable var engine = engine
        NavigationSplitView {
            List(selection: $sidebar) {
                Label("Discover", systemImage: "sparkles").tag(SidebarItem.discover)
                Section("Results") {
                    row(.all, "All results", "square.grid.2x2", engine.groups.count)
                    ForEach(MediaKind.allCases) { k in
                        row(.kind(k), k.title, k.symbol, engine.count(k))
                    }
                }
                Section("Yours") {
                    row(.favorites, "Favorites", "heart", library.favorites.count)
                    row(.downloads, "Downloads", "arrow.down.circle", downloader.activeCount)
                    row(.history, "History", "clock", nil)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } content: {
            Group {
                switch sidebar ?? .discover {
                case .discover: DiscoverView(run: run)
                case .all, .kind: ResultsView(selection: $selection, showKind: { k in sidebar = k.map { .kind($0) } ?? .all })
                case .favorites: FavoritesView(selectedID: shownGroup?.best.id, open: open)
                case .downloads: DownloadsView()
                case .history: HistoryView(run: run, selectedID: shownGroup?.best.id, open: open)
                }
            }
            .navigationSplitViewColumnWidth(min: 420, ideal: 760)
        } detail: {
            if let g = shownGroup {
                DetailView(group: g)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 520)
            } else if opening != nil {
                ProgressView("Opening…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Pick something", systemImage: "rectangle.stack",
                                       description: Text("Click a result to see its copies, files and why it matched."))
            }
        }
        .searchable(text: $engine.text, placement: .toolbar, prompt: "Ask the archive — e.g. Dead ’77 soundboards")
        .onSubmit(of: .search) { run(engine.text) }
        .safeAreaInset(edge: .bottom, spacing: 0) { ChyronBar() }
        .tint(Theme.accent)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { UpdateToolbarItem() }
            ToolbarItem(placement: .primaryAction) { AccountButton() }
        }
        .task {
            updater.isIdle = { [engine, downloader] in !engine.isSearching && downloader.activeCount == 0 }
            updater.resumeQuery = { [engine] in engine.text }
            updater.start()
            let handed = Keys.shared.importLocalFile()
            if !handed.isEmpty { engine.status.say("Added " + handed.map(\.title).joined(separator: ", ") + " keys") }
            // iCloud Drive/Claude/keys.env fills any key Crate doesn't have yet (never overwrites one set here).
            let fromFile = Keys.shared.importSharedFile(overwrite: false)
            if !fromFile.isEmpty { engine.status.say("Added " + fromFile.map(\.title).joined(separator: ", ") + " from keys.env") }
            let imported = await Keys.shared.importFromKeychain()
            if !imported.isEmpty {
                engine.status.say("Using your saved " + imported.map(\.title).joined(separator: " and ") + " key from the keychain")
            }
            UsageJournal.shared.log("launch")
            // After a one-click update, come back to the same search.
            if let q = UserDefaults.standard.string(forKey: "resumeQuery") {
                UserDefaults.standard.removeObject(forKey: "resumeQuery")
                if !q.isEmpty { run(q) }
            }
        }
        .onChange(of: engine.isSearching) { _, searching in
            if !searching, let p = engine.plan, library.isWatched(p.phrase) {
                library.markSeen(p.phrase, ids: engine.groups.flatMap { $0.members.map(\.id) })
            }
        }
        .onChange(of: selection) { _, _ in
            // Opened-items history: anything shown in the side panel because it was clicked
            // (not re-sorted while browsing the History list itself).
            if sidebar != .history, let g = engine.groups.first(where: { $0.id == selection }) ?? pinned.flatMap({ $0.id == selection ? $0 : nil }) {
                library.rememberOpened(g)
            }
        }
        .onChange(of: sidebar) { _, new in
            switch new {
            case .kind(let k): engine.kindFilter = k
            case .all: engine.kindFilter = nil
            default: break
            }
            engine.clearPicks()
        }
    }

    /// What the side panel shows: in Favorites / History / Downloads only what was opened there;
    /// in results the picked group, else the first one.
    private var shownGroup: WorkGroup? {
        switch sidebar ?? .discover {
        case .favorites, .history, .downloads:
            return pinned.flatMap { p in selection == p.id ? p : nil }
        default:
            if let g = engine.groups.first(where: { $0.id == selection }) { return g }
            if let p = pinned, p.id == selection { return p }
            return engine.visibleGroups.first
        }
    }

    /// Opens a saved item (favorite or history entry) in the side panel, fetching it when it isn't in the results.
    private func open(_ item: Library.Favorite) {
        if let g = engine.groups.first(where: { $0.members.contains { $0.id == item.id } }) {
            pinned = g; selection = g.id; return
        }
        if let p = pinned, p.best.id == item.id { selection = p.id; return }
        opening = item.id
        selection = nil
        Task {
            let docs = (try? await IAClient().docs(for: [item.id])) ?? []
            guard opening == item.id else { return }     // another click came in meanwhile
            opening = nil
            guard let d = docs.first(where: { $0.id == item.id }) else {
                engine.status.say("Couldn’t load \(item.title) from archive.org")
                return
            }
            let g = WorkGroup(id: "item:" + d.id, kind: d.kind, title: item.title.isEmpty ? d.title : item.title,
                              subtitle: item.subtitle.isEmpty ? Grouper.subtitle(d, copies: 1) : item.subtitle,
                              year: d.year, members: [d])
            pinned = g
            selection = g.id
        }
    }

    private func run(_ query: String) {
        library.remember(query)
        engine.kindFilter = nil
        sidebar = .all
        selection = nil
        engine.search(query)
    }

    private func badge(_ count: Int?) -> Text? {
        guard let count, count > 0 else { return nil }
        return Text("\(count)")
    }

    @ViewBuilder
    private func row(_ item: SidebarItem, _ title: String, _ symbol: String, _ count: Int?) -> some View {
        Label(title, systemImage: symbol)
            .badge(badge(count))
            .tag(item)
    }
}
