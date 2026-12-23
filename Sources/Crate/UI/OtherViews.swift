import AdonisKit
import SwiftUI
import AppKit

// MARK: Discover — click instead of type

struct DiscoverView: View {
    @Environment(Library.self) private var library
    @Environment(\.openWindow) private var openWindow
    @State private var onThisDay: [Doc] = []
    let run: (String) -> Void

    static let starters: [(MediaKind, [String])] = [
        (.movies, ["Film noir from the 1940s", "Silent comedies", "1960s zombie horror, black and white", "Hitchcock’s British films"]),
        (.video, ["1950s TV commercials", "Home movies of Montréal", "Expo 67 footage"]),
        (.liveAudio, ["Grateful Dead ’77 soundboards", "Smashing Pumpkins live in the 90s", "Shows recorded in Montréal"]),
        (.audio, ["Old-time radio detective dramas", "1920s jazz 78s"]),
        (.texts, ["BYTE magazine 1983", "French computer magazines from the 80s", "\"type in this program\""]),
        (.software, ["MS-DOS adventure games", "Classic Mac games from the 1990s", "Amiga demos"]),
        (.images, ["Old maps of Montréal", "NASA space photos", "Vintage travel posters"]),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Dig in").font(.largeTitle.weight(.bold))
                        Text("Click a starter, or type your own request in plain words.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        if let q = Self.starters.flatMap({ $0.1 }).randomElement() { run(q) }
                    } label: { Label("Surprise me", systemImage: "dice") }
                    .controlSize(.large)
                }
                if !library.watches.isEmpty { watchingShelf }
                if !onThisDay.isEmpty { onThisDayShelf }
                ForEach(Self.starters.indices, id: \.self) { i in
                    let kind = Self.starters[i].0
                    let queries = Self.starters[i].1
                    VStack(alignment: .leading, spacing: 10) {
                        Label(kind.title, systemImage: kind.symbol).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                            ForEach(queries, id: \.self) { q in
                                Button { run(q) } label: {
                                    Text(q)
                                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                                        .padding(.horizontal, 14)
                                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.stroke))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if !library.history.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Recent", systemImage: "clock").font(.headline)
                            Spacer()
                            Button("Clear") { withAnimation { library.clearHistory() } }
                                .buttonStyle(.link).font(.caption).help("Clear all search history")
                        }
                        ForEach(library.history.prefix(8), id: \.self) { q in
                            Button(q) { run(q) }.buttonStyle(.link)
                                .contextMenu {
                                    Button("Remove from History", role: .destructive) { withAnimation { library.removeHistory([q]) } }
                                }
                        }
                    }
                }
            }
            .padding(24)
        }
        .background(Ambient(url: nil))
        .task {
            await library.refreshWatches()
            if onThisDay.isEmpty { onThisDay = await Self.loadOnThisDay() }
        }
    }

    /// Saved searches, with how many new uploads match since last time.
    private var watchingShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Watching", systemImage: "star").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                ForEach(library.watches) { w in
                    Button { run(w.query) } label: {
                        HStack {
                            Text(w.query).lineLimit(2)
                            Spacer()
                            if w.newCount > 0 {
                                Text("\(w.newCount) new").font(.caption.weight(.bold))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Theme.accent, in: Capsule()).foregroundStyle(.black)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                        .padding(.horizontal, 14)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(w.newCount > 0 ? Theme.accent : Theme.stroke))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Live recordings made on today's date in past years.
    private var onThisDayShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("On this day · \(Date().formatted(.dateTime.month(.wide).day()))", systemImage: "calendar")
                .font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(onThisDay) { d in
                        Button {
                            let item = PlayerTarget.Item(identifier: d.id, title: Grouper.displayTitle(d), kind: .liveAudio)
                            openWindow(id: "player", value: PlayerTarget(queue: [item]))
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Color.clear.aspectRatio(1, contentMode: .fit)
                                    .overlay { RemoteImage(url: d.thumbnailURL, symbol: "music.mic") }
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(d.creator.isEmpty ? d.title : d.creator).font(.callout.weight(.semibold)).lineLimit(1)
                                Text("\(String(d.date.prefix(4))) · \(d.venue.isEmpty ? d.coverage : d.venue)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 150)
                        }
                        .buttonStyle(.plain)
                        .help("Listen to \(d.title)")
                    }
                }
            }
        }
    }

    static func loadOnThisDay() async -> [Doc] {
        let c = Calendar.current.dateComponents([.month, .day], from: Date())
        guard let m = c.month, let d = c.day else { return [] }
        let md = String(format: "%02d-%02d", m, d)
        let days = (1960...2015).map { "date:[\($0)-\(md) TO \($0)-\(md)]" }.joined(separator: " OR ")
        let q = "mediatype:etree AND (\(days))"
        let docs = (try? await IAClient().advancedSearch(q, rows: 60, sort: "downloads desc").docs) ?? []
        // One per band, most-loved first.
        var seen = Set<String>()
        return docs.filter { seen.insert($0.creator.lowercased()).inserted }.prefix(16).map { $0 }
    }
}

// MARK: Favorites

struct FavoritesView: View {
    @Environment(Library.self) private var library
    let selectedID: String?
    let open: (Library.Favorite) -> Void

    var body: some View {
        if library.favorites.isEmpty {
            ContentUnavailableView("No favorites yet", systemImage: "heart", description: Text("Click the heart on any result."))
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 16)], spacing: 18) {
                    ForEach(library.favorites) { f in
                        VStack(alignment: .leading, spacing: 6) {
                            Color.clear.aspectRatio(1, contentMode: .fit)
                                .overlay { Thumbnail(url: f.thumbnailURL, symbol: f.kind.symbol) }
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12)
                                        .strokeBorder(Theme.accent, lineWidth: selectedID == f.id ? 3 : 0)
                                }
                            Text(f.title).font(.callout.weight(.semibold)).lineLimit(2)
                            Text(f.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { open(f) }
                        .contextMenu {
                            Button("Show Details") { open(f) }
                            Button("Open on archive.org") { NSWorkspace.shared.open(f.detailsURL) }
                            Button("Remove from Favorites") { library.removeFavorite(f.id) }
                        }
                    }
                }
                .padding(16)
            }
        }
    }
}

// MARK: Downloads

struct DownloadsView: View {
    @Environment(Downloader.self) private var downloader

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(downloader.folder.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Open Folder") {
                    try? FileManager.default.createDirectory(at: downloader.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(downloader.folder)
                }
                if downloader.failedCount > 0 {
                    Button("Retry Failed (\(downloader.failedCount))") { downloader.retryFailed() }
                }
                Button("Clear Finished") { downloader.clearFinished() }
            }
            .padding(12)
            Divider()
            if downloader.jobs.isEmpty {
                ContentUnavailableView("No downloads", systemImage: "arrow.down.circle", description: Text("Use Download on any item."))
            } else {
                List(downloader.jobs) { job in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.title).font(.callout.weight(.semibold)).lineLimit(1)
                            Text(job.file).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            switch job.state {
                            case .running:
                                ProgressView(value: job.fraction)
                                Text("\(ByteCountFormatter.string(fromByteCount: job.received, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: job.expected, countStyle: .file))")
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            case .queued: Text("Waiting for a free slot…").font(.caption).foregroundStyle(.secondary)
                            case .retrying(let why): Text(why).font(.caption).foregroundStyle(.orange)
                            case .done: Text("Done").font(.caption).foregroundStyle(.green)
                            case .failed(let why): Text(why).font(.caption).foregroundStyle(.red)
                            case .cancelled: Text("Cancelled").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if job.isActive {
                            Button { downloader.cancel(job) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless)
                        } else if case .failed = job.state {
                            Button { downloader.retry(job) } label: { Image(systemName: "arrow.clockwise.circle") }
                                .buttonStyle(.borderless).help("Try again")
                        } else if job.state == .done {
                            Button { downloader.reveal(job) } label: { Image(systemName: "magnifyingglass.circle") }
                                .buttonStyle(.borderless).help("Show in Finder")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

// MARK: History

struct HistoryView: View {
    @Environment(Library.self) private var library
    let run: (String) -> Void
    let selectedID: String?
    let open: (Library.Favorite) -> Void

    enum Tab: String, CaseIterable { case searches = "Searches", opened = "Opened" }
    @AppStorage("historyTab") private var tab: Tab = .searches
    @State private var selecting = false
    @State private var selected: Set<String> = []     // queries, or identifiers on the Opened tab
    @State private var confirmClear = false
    @State private var hovered: String?

    private var keys: [String] { tab == .searches ? library.history : library.opened.map(\.id) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if keys.isEmpty {
                ContentUnavailableView(tab == .searches ? "No searches yet" : "Nothing opened yet",
                                       systemImage: tab == .searches ? "magnifyingglass" : "clock",
                                       description: tab == .opened ? Text("Items you click on show up here.") : nil)
                    .frame(maxHeight: .infinity)
            } else if tab == .searches {
                List(library.history, id: \.self) { q in searchRow(q) }.listStyle(.inset)
            } else {
                List(library.opened) { f in openedRow(f) }.listStyle(.inset)
            }
        }
        .confirmationDialog(tab == .searches ? "Clear all search history?" : "Clear all opened items?", isPresented: $confirmClear) {
            Button("Clear All \(keys.count)", role: .destructive) {
                withAnimation { if tab == .searches { library.clearHistory() } else { library.clearOpened() } }
                selecting = false; selected = []
            }
        } message: {
            Text("Favorites and watched searches are kept.")
        }
        .onExitCommand { if selecting { selecting = false; selected = [] } }
        .onChange(of: tab) { _, _ in selecting = false; selected = [] }
    }

    private func remove(_ set: Set<String>) {
        withAnimation { if tab == .searches { library.removeHistory(set) } else { library.removeOpened(set) } }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("History").font(.title2.weight(.semibold))
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Text(selecting && !selected.isEmpty ? "\(selected.count) selected" : "\(keys.count)")
                .foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            if selecting {
                Button(selected.count == keys.count ? "Deselect All" : "Select All") {
                    selected = selected.count == keys.count ? [] : Set(keys)
                }
                Button(role: .destructive) {
                    remove(selected)
                    selected = []
                    if keys.isEmpty { selecting = false }
                } label: { Label("Delete", systemImage: "trash") }
                .disabled(selected.isEmpty)
                .keyboardShortcut(.delete, modifiers: [])
                Button("Done") { selecting = false; selected = [] }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
            } else if !keys.isEmpty {
                Button("Select") { selecting = true }
                Button("Clear All…") { confirmClear = true }
            }
        }
        .controlSize(.regular)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    /// Trailing control: select circle while selecting, remove button on hover.
    @ViewBuilder private func trailing(_ key: String) -> some View {
        let on = selected.contains(key)
        if selecting {
            // Circle select on the right, as in Mail and Photos.
            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                .contentTransition(.symbolEffect(.replace))
        } else if hovered == key {
            Button { remove([key]) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove from history")
        }
    }

    private func tap(_ key: String, _ action: () -> Void) {
        if selecting {
            if selected.contains(key) { selected.remove(key) } else { selected.insert(key) }
        } else { action() }
    }

    private func searchRow(_ q: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            Text(q).lineLimit(1)
            Spacer(minLength: 8)
            trailing(q)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? q : (hovered == q ? nil : hovered) }
        .onTapGesture { tap(q) { run(q) } }
        .contextMenu {
            Button("Search Again") { run(q) }
            Button("Remove from History", role: .destructive) { remove([q]) }
        }
    }

    private func openedRow(_ f: Library.Favorite) -> some View {
        HStack(spacing: 12) {
            Thumbnail(url: f.thumbnailURL, symbol: f.kind.symbol)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(f.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(f.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(f.added, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.tertiary)
            trailing(f.id)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(selectedID == f.id && !selecting ? Theme.accent.opacity(0.18) : .clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? f.id : (hovered == f.id ? nil : hovered) }
        .onTapGesture { tap(f.id) { open(f) } }
        .contextMenu {
            Button("Show Details") { open(f) }
            Button("Open on archive.org") { NSWorkspace.shared.open(f.detailsURL) }
            Button("Remove from History", role: .destructive) { remove([f.id]) }
        }
    }
}

// MARK: Chyron — live status line

struct ChyronBar: View {
    @Environment(SearchEngine.self) private var engine
    @Environment(Downloader.self) private var downloader
    @State private var showLog = false

    var body: some View {
        let status = engine.status
        HStack(spacing: 12) {
            Circle()
                .fill(status.isActive ? Color.orange : Color.green.opacity(0.7))
                .frame(width: 7, height: 7)
            Button { showLog.toggle() } label: {
                Text(status.current)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click for the full log")
            .popover(isPresented: $showLog, arrowEdge: .top) { LogView(status: status) }

            if status.isActive {
                ProgressView(value: status.progress).frame(width: 140)
                Text("\(Int(status.progress * 100))%").font(.caption.monospacedDigit()).frame(width: 34, alignment: .trailing)
                Button { engine.cancel() } label: { Image(systemName: "stop.circle") }
                    .buttonStyle(.borderless).help("Stop (⌘.)")
            }
            if downloader.activeCount > 0 {
                Label("\(downloader.activeCount)", systemImage: "arrow.down.circle").font(.caption)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct LogView: View {
    let status: StatusLog
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(status.lines) { line in
                        HStack(alignment: .top, spacing: 8) {
                            Text(line.time, format: .dateTime.hour().minute().second())
                                .foregroundStyle(.tertiary)
                            Text(line.text).foregroundStyle(line.isError ? Color.red : Color.primary)
                                .textSelection(.enabled)
                        }
                        .id(line.id)
                    }
                }
                .font(.caption.monospaced())
                .padding(12)
            }
            .onAppear { if let last = status.lines.last { proxy.scrollTo(last.id, anchor: .bottom) } }
        }
        .frame(width: 620, height: 320)
    }
}

// MARK: Settings

/// Settings, in Adam's common layout (the `mac-settings-layout` skill):
/// General · Search · Downloads · Accounts · Advanced · Updates.
struct SettingsView: View {
    @Environment(Downloader.self) private var downloader
    @Environment(\.openWindow) private var openWindow
    @AppStorage("settingsTab") private var tab = "general"
    @AppStorage("useAI") private var useAI = true
    @AppStorage("rowsPerQuery") private var rows = 100
    @AppStorage("usageJournal") private var journal = true
    @AppStorage("useWebSearch") private var web = true
    @State private var drafts: [Keys.Name: String] = [:]      // pasted, not yet saved
    @State private var keyStatus: [Keys.Name: String] = [:]
    @State private var fileKeys = Keys.sharedFile.read()
    @State private var debugText = ""
    @State private var keysFileStatus = ""
    private var account: Account { Account.shared }

    /// Saves any pasted key that wasn't saved yet (on close, and before keys.env actions).
    private func saveFields() {
        for (n, v) in drafts where !v.trimmingCharacters(in: .whitespaces).isEmpty { Keys.shared.set(n, v) }
        drafts = [:]
    }
    private func reloadFields() { drafts = [:]; fileKeys = Keys.sharedFile.read() }
    private func has(_ n: Keys.Name) -> Bool { Keys.shared.get(n) != nil }

    private struct Source { let name: Keys.Name, label: String, file: String, domain: String, symbol: String, link: String, purpose: String, optional: Bool }
    private static let sources: [Source] = [
        .init(name: .tmdb, label: "TMDB", file: "TMDB_API_KEY", domain: "themoviedb.org", symbol: "film",
              link: "https://www.themoviedb.org/settings/api", purpose: "posters, titles and runtimes", optional: false),
        .init(name: .omdb, label: "OMDb", file: "OMDB_API_KEY", domain: "omdbapi.com", symbol: "star",
              link: "https://www.omdbapi.com/apikey.aspx", purpose: "IMDb ratings", optional: false),
        .init(name: .tavily, label: "Tavily", file: "TAVILY_API_KEY", domain: "tavily.com", symbol: "magnifyingglass",
              link: "https://app.tavily.com", purpose: "web search of archive.org", optional: false),
        .init(name: .setlistfm, label: "setlist.fm", file: "SETLISTFM_API_KEY", domain: "setlist.fm", symbol: "music.note.list",
              link: "https://www.setlist.fm/settings/api", purpose: "setlists for live shows", optional: true),
    ]

    private var keyLights: [KeyLight] {
        Self.sources.map { s in
            KeyLight(id: s.file, label: s.label, inApp: has(s.name), inFile: !(fileKeys[s.file] ?? "").isEmpty,
                     optional: s.optional, purpose: s.purpose)
        }
    }
    private func keyHealth(_ s: Source) -> (Health, String) {
        guard has(s.name) else { return (s.optional ? .off : .bad, "No key") }
        if s.name == .tavily && !web { return (.off, "Key saved · Web search off") }
        return (.ok, "Key saved")
    }
    private var accountsHealth: Health {
        max(keyLights.worst, Self.sources.map { keyHealth($0).0 }.max() ?? .off)
    }
    private func foot(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary) }

    private static let defaultFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Crate Downloads")

    var body: some View {
        TabView(selection: $tab) {
            general.tag("general").tabItem { Label("General", systemImage: "gearshape") }
            search.tag("search").tabItem { Label("Search", systemImage: "magnifyingglass") }
            downloads.tag("downloads").tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
            accounts.tag("accounts").tabItem { Label("Accounts", systemImage: accountsTabSymbol(accountsHealth)) }
            advanced.tag("advanced").tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
            Form { CrateUpdatesSection() }.formStyle(.grouped)
                .tag("updates").tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
        }
        .frame(width: 620, height: 560)
        .onAppear {
            _ = Keys.shared.importSharedFile(overwrite: false)
            reloadFields()
        }
        .onDisappear { saveFields() }
    }

    // MARK: General: how requests are understood

    private var general: some View {
        Form {
            Section {
                Toggle("Use Apple Intelligence on device", isOn: $useAI)
                    .help("Turns plain words into a search plan; falls back to the built-in rules if it can’t help.")
            } header: { Text("Understanding Requests") } footer: {
                foot(QueryPlanner.modelAvailable ? "Available on this Mac." : "Not available here; built-in rules are used.")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Search

    private var search: some View {
        Form {
            Section {
                Stepper("Results per query: \(rows)", value: $rows, in: 50...500, step: 50)
                    .help("How many items each archive.org query asks for.")
            } header: { Text("Results") } footer: {
                foot("More finds deeper matches but takes longer.")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Downloads

    private var downloads: some View {
        Form {
            Section {
                LabeledContent("Save to") {
                    HStack {
                        Text(downloader.folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { pickFolder() }
                        Button { NSWorkspace.shared.activateFileViewerSelecting([downloader.folder]) } label: {
                            Image(systemName: "arrow.right.circle")
                        }
                        .buttonStyle(.borderless).help("Show in Finder")
                    }
                }
                if downloader.folder.standardizedFileURL != Self.defaultFolder.standardizedFileURL {
                    HStack { Spacer(); Button("Use Default") { downloader.setFolder(Self.defaultFolder) } }
                }
            } header: { Text("Download Folder") } footer: {
                foot("One folder per item, named by its identifier.")
                    .help("The default is ~/Downloads/Crate Downloads.")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Accounts

    private var accounts: some View {
        Form {
            Section {
                KeyLightsRow(lights: keyLights, save: { saveToKeysFile() }, importKeys: { importKeysFile() })
            } header: { Text("Keys at a Glance") } footer: {
                HealthLegend(items: [(.ok, "Here and in keys.env"), (.warn, "Only one of them"), (.bad, "Missing"), (.off, "Optional")])
            }

            Section {
                ServiceRow(name: "archive.org", domain: "archive.org", symbol: "building.columns",
                           health: account.isSignedIn ? .ok : .off, status: account.screenName ?? "Not signed in")
                HStack {
                    if account.isSignedIn {
                        Spacer()
                        Button("Sign Out", role: .destructive) { Task { await account.signOut() } }
                    } else {
                        Button("Sign In…") { openWindow(id: "signin") }
                        Spacer()
                    }
                }
            } footer: {
                foot("Borrow lending-library books.")
                    .help("Needed to borrow lending-library books. You stay signed in across restarts and updates.")
            }

            ForEach(Self.sources, id: \.file) { src in keySection(src) }

            Section {
                HStack {
                    Button("Import Keys File") { importKeysFile() }
                        .help("Overwrites Crate’s keys with the ones in keys.env.")
                    Button("Save to Keys File") { saveToKeysFile() }
                        .help("Writes Crate’s keys into keys.env and keeps its other lines.")
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Keys.sharedFile.url]) }
                }
                if !keysFileStatus.isEmpty { foot(keysFileStatus) }
            } header: { Text("Shared Keys File") } footer: {
                foot("iCloud Drive → Claude → keys.env, shared by all your apps.")
                    .help("Missing keys are filled from it at launch, and keys your other apps saved in the Keychain are picked up too.")
            }
        }
        .formStyle(.grouped)
    }

    private func importKeysFile() {
        saveFields()
        let n = Keys.shared.importSharedFile(overwrite: true).count
        reloadFields()
        keysFileStatus = n == 0 ? "Nothing new in keys.env" : "Imported \(n) key\(n == 1 ? "" : "s")"
    }

    private func saveToKeysFile() {
        saveFields()
        do { let n = try Keys.shared.saveToSharedFile(); keysFileStatus = "Saved \(n) key\(n == 1 ? "" : "s") to keys.env" }
        catch { keysFileStatus = "Couldn’t save: \(error.localizedDescription)" }
        fileKeys = Keys.sharedFile.read()
    }

    @ViewBuilder
    private func keySection(_ s: Source) -> some View {
        let h = keyHealth(s)
        Section {
            ServiceRow(name: s.label, domain: s.domain, symbol: s.symbol, health: h.0, status: h.1)
            CrateKeyEntry(placeholder: "\(s.label) API key",
                          text: Binding(get: { drafts[s.name] ?? "" }, set: { drafts[s.name] = $0 }),
                          link: s.link, hasKey: has(s.name),
                          save: { save(s.name) }, remove: { remove(s.name) })
            if let st = keyStatus[s.name] { foot(st) }
            if s.name == .tavily {
                Toggle("Also search the web", isOn: $web).help("Mixes Tavily web results into searches; uses Tavily’s free monthly credits.")
            }
        } footer: {
            foot(s.purpose.prefix(1).uppercased() + s.purpose.dropFirst() + ".")
        }
    }

    private func save(_ n: Keys.Name) {
        Keys.shared.set(n, drafts[n])
        drafts[n] = nil
        keyStatus[n] = "Saved"
    }

    private func remove(_ n: Keys.Name) {
        Keys.shared.set(n, nil)
        drafts[n] = nil
        keyStatus[n] = "Key removed"
    }

    // MARK: Advanced

    private var advanced: some View {
        Form {
            Section {
                Toggle("Keep a local usage journal", isOn: $journal)
                    .help("Searches, chips you remove and items you open are noted in iCloud Drive/Claude/Apps/Crate/usage, one file per Mac. Scheduled maintenance reads it to make small improvements, delivered as one-click updates.")
            } header: { Text("Usage Journal") } footer: {
                foot("Helps the scheduled tune-ups improve Crate.")
            }
            Section {
                HStack {
                    Button("Full-Text Response") { debugText = DebugLog.shared.dump("fts") }
                    Button("Lending Response") { debugText = DebugLog.shared.dump("loan-availability") }
                    Button("Network Health") { Task { debugText = await Net.shared.healthReport() } }
                }
                if !debugText.isEmpty {
                    ScrollView { Text(debugText).font(.caption.monospaced()).textSelection(.enabled) }.frame(height: 200)
                }
            } header: { Text("Debug") } footer: {
                foot("Raw archive.org answers and service health.")
            }
        }
        .formStyle(.grouped)
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = downloader.folder
        if panel.runModal() == .OK, let url = panel.url { downloader.setFolder(url) }
    }
}

/// Updates tab: the same Updater the toolbar's Restart to Update button uses.
struct CrateUpdatesSection: View {
    @Environment(Updater.self) private var updater
    @Environment(SearchEngine.self) private var engine

    var body: some View {
        Section {
            LabeledContent("Version", value: "\(updater.currentVersion) (\(updater.currentBuild))")
            HStack {
                Text(status).font(.callout).foregroundStyle(.secondary)
                Spacer()
                switch updater.phase {
                case .available, .failed:
                    Button(updater.isFailed ? "Try Again" : "Restart to Update") {
                        Task { await updater.install(resumeQuery: engine.text) }
                    }
                    .buttonStyle(.borderedProminent)
                case .downloading, .installing:
                    ProgressView(value: updater.progress).frame(width: 120)
                default:
                    Button("Check Now") { Task { await updater.check() } }
                        .disabled(updater.phase == .checking)
                }
            }
            if let line = updater.lines.last, updater.phase == .downloading || updater.phase == .installing || updater.isFailed {
                Text(line).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        } header: { Text("Updates") } footer: {
            Text("Checks GitHub every 5 minutes. Restart to Update downloads the new version and relaunches.")
                .font(.caption).foregroundStyle(.secondary)
                .help("Restart to Update downloads the new release, checks its signature, swaps it into Applications and relaunches, re-running your last search.")
        }
    }

    private var status: String {
        switch updater.phase {
        case .idle: return "Checks GitHub every 5 minutes"
        case .checking: return "Checking…"
        case .upToDate:
            if let t = updater.lastChecked {
                let when = Date().timeIntervalSince(t) < 60 ? "just now" : t.formatted(.relative(presentation: .named))
                return "Up to date · checked \(when)"
            }
            return "Up to date"
        case .available: return "Crate \(updater.latest?.version ?? "") is available"
        case .downloading: return "Downloading…"
        case .installing: return "Installing…"
        case .failed(let why): return why
        }
    }
}

/// Key field that hides once a key is saved ("Change Key…" opens it). Remove Key keeps the old way of clearing a key.
struct CrateKeyEntry: View {
    let placeholder: String
    @Binding var text: String
    let link: String
    let hasKey: Bool
    let save: () -> Void
    let remove: () -> Void
    @State private var open = false

    var body: some View {
        if hasKey && !open {
            HStack {
                Button("Change Key…") { open = true }.buttonStyle(.link)
                Spacer()
                Link("Get a key", destination: URL(string: link)!).font(.callout)
            }
        } else {
            SecureField(placeholder, text: $text).onSubmit { if !text.isEmpty { save(); open = false } }
            HStack {
                Button("Save Key") { save(); open = false }.disabled(text.isEmpty)
                if hasKey { Button("Cancel") { text = ""; open = false } }
                Spacer()
                Link("Get a key", destination: URL(string: link)!).font(.callout)
                if hasKey { Button("Remove Key", role: .destructive) { remove(); open = false } }
            }
        }
    }
}
