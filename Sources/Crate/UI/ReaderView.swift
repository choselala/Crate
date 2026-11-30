import SwiftUI

/// What the reader window opens: one archive.org text item.
struct ReaderTarget: Codable, Hashable {
    var identifier: String
    var title: String
    /// Lending-library book: borrow first, then read in archive.org's reader.
    var lending: Bool? = nil
}

/// Picks the right reader: Crate's own for free books, the lending flow for library books.
struct ReaderWindow: View {
    let target: ReaderTarget
    var body: some View {
        if target.lending == true { LendingReaderView(target: target) } else { ReaderView(target: target) }
    }
}

/// A page-turning reader: two-page spreads (cover alone), a page-turn animation, a thumbnail strip,
/// arrow keys / space / clicking either half to turn.
struct ReaderView: View {
    let target: ReaderTarget

    @State private var book: BookPages?
    @State private var error: String?
    @State private var index = 0              // first page of the visible spread
    @State private var spreads = true
    @State private var flip: Flip?
    @State private var showStrip = true
    @FocusState private var focused: Bool

    struct Flip: Equatable {
        var forward: Bool
        var from: Int, to: Int
        var angle: Double
        var secondHalf: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            if let book {
                stage(book)
                if showStrip { strip(book) }
            } else if let error {
                ContentUnavailableView {
                    Label("Can't open this one here", systemImage: "book.closed")
                } description: {
                    Text(error)
                } actions: {
                    Button("Open on archive.org") {
                        NSWorkspace.shared.open(URL(string: "https://archive.org/details/\(target.identifier)")!)
                    }
                }
            } else {
                ProgressView("Opening \(target.title)…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(white: 0.07))
        .navigationTitle(book?.title ?? target.title)
        .navigationSubtitle(book.map { pageLabel($0) } ?? "")
        .toolbar {
            ToolbarItemGroup {
                Picker("Layout", selection: $spreads) {
                    Image(systemName: "book").tag(true).help("Two-page spreads")
                    Image(systemName: "doc").tag(false).help("Single page")
                }
                .pickerStyle(.segmented)
                Button { showStrip.toggle() } label: { Image(systemName: "rectangle.split.3x1") }
                    .help("Show or hide page thumbnails")
                Button {
                    NSWorkspace.shared.open(URL(string: "https://archive.org/details/\(target.identifier)/page/n\(index)")!)
                } label: { Image(systemName: "safari") }
                    .help("Open this page on archive.org")
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.rightArrow) { turn(forward: true); return .handled }
        .onKeyPress(.space) { turn(forward: true); return .handled }
        .onKeyPress(.leftArrow) { turn(forward: false); return .handled }
        .onChange(of: spreads) { _, _ in index = normalized(index) }
        .task {
            focused = true
            UsageJournal.shared.log("reader_open", ["id": target.identifier])
            do { book = try await BookPages.load(target.identifier) }
            catch { self.error = error.localizedDescription }
        }
    }

    // MARK: Stage

    private func stage(_ book: BookPages) -> some View {
        GeometryReader { geo in
            let pages = visible(book, start: flip.map { $0.secondHalf ? $0.to : $0.from } ?? index)
            let under = flip.map { visible(book, start: $0.to) }
            ZStack {
                // The spread underneath, revealed as a page turns.
                if let under, let flip {
                    spreadView(under, in: geo.size).opacity(flip.secondHalf ? 0 : 1)
                }
                spreadView(pages, in: geo.size, turning: flip)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { location in turn(forward: location.x > geo.size.width / 2) }
            .task(id: index) { prefetch(book) }
        }
        .padding(20)
    }

    private func spreadView(_ pages: [BookPages.Page], in size: CGSize, turning: Flip? = nil) -> some View {
        let count = CGFloat(max(pages.count, 1))
        let maxAspect = pages.map(\.aspect).max() ?? 1.3
        let pageWidth = min((size.width - 40) / (spreads ? 2 : 1), (size.height - 40) / maxAspect)
        let pxWidth = Self.pagePx
        return HStack(spacing: 0) {
            ForEach(Array(pages.enumerated()), id: \.element.id) { slot, page in
                pageImage(page, width: pageWidth, px: pxWidth)
                    .rotation3DEffect(.degrees(angle(for: slot, of: pages.count, turning: turning)),
                                      axis: (x: 0, y: 1, z: 0),
                                      anchor: slot == 0 && pages.count == 2 ? .trailing : .leading,
                                      perspective: 0.45)
                    .zIndex(isTurning(slot, of: pages.count, turning) ? 1 : 0)
            }
        }
        .frame(width: pageWidth * count, alignment: .center)
        .overlay {
            // A soft spine down the middle of a spread.
            if pages.count == 2 {
                LinearGradient(colors: [.clear, .black.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 36)
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
    }

    private func pageImage(_ page: BookPages.Page, width: CGFloat, px: Int) -> some View {
        RemoteImage(url: page.url(width: px), symbol: "doc.text", store: .pages, fit: true)
            .frame(width: width, height: width * page.aspect)
            .background(Color(white: 0.92))
            .overlay(alignment: .bottom) {
                Text(page.label).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).padding(4)
                    .opacity(0.0)   // labels live in the window subtitle; kept for accessibility
            }
            .accessibilityLabel("Page \(page.label)")
    }

    /// The turning page swings around the spine: forward turns lift the right page, backward the left.
    private func angle(for slot: Int, of count: Int, turning: Flip?) -> Double {
        guard let t = turning, isTurning(slot, of: count, t) else { return 0 }
        return t.angle
    }

    private func isTurning(_ slot: Int, of count: Int, _ t: Flip?) -> Bool {
        guard let t else { return false }
        let rightSlot = count - 1
        if t.forward { return t.secondHalf ? slot == 0 : slot == rightSlot }
        return t.secondHalf ? slot == rightSlot : slot == 0
    }

    // MARK: Thumbnails

    private func strip(_ book: BookPages) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(book.pages) { p in
                        let on = visible(book, start: index).contains(p)
                        Button { jump(to: p.id) } label: {
                            RemoteImage(url: p.url(width: 120), symbol: "doc.text", store: .shared, fit: true)
                                .frame(width: 56, height: 56 * p.aspect)
                                .background(Color(white: 0.85))
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2))
                                .opacity(on ? 1 : 0.7)
                        }
                        .buttonStyle(.plain)
                        .id(p.id)
                        .help("Page \(p.label)")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .frame(height: 100)
            .background(.ultraThinMaterial)
            .onChange(of: index) { _, i in withAnimation(.snappy) { proxy.scrollTo(i, anchor: .center) } }
        }
    }

    // MARK: Turning

    /// One fixed size for page images, so prefetched pages are the ones shown (sharp on Retina at reading size).
    static let pagePx = 1200

    private func step() -> Int { spreads ? 2 : 1 }

    /// Spreads start after the cover: [0], [1,2], [3,4]…
    private func normalized(_ i: Int) -> Int {
        guard spreads, i > 0 else { return max(0, i) }
        return i % 2 == 1 ? i : i - 1
    }

    private func visible(_ book: BookPages, start: Int) -> [BookPages.Page] {
        let s = normalized(start)
        guard s < book.pages.count else { return [] }
        if !spreads || s == 0 { return [book.pages[s]] }
        return Array(book.pages[s..<min(s + 2, book.pages.count)])
    }

    private func target(forward: Bool) -> Int? {
        guard let book else { return nil }
        let s = normalized(index)
        let next: Int
        if forward { next = spreads && s == 0 ? 1 : s + step() } else { next = spreads && s <= 1 ? 0 : s - step() }
        guard next >= 0, next < book.pages.count, next != s else { return nil }
        return next
    }

    private func turn(forward: Bool) {
        guard flip == nil, let to = target(forward: forward) else { return }
        let from = index
        // First half: the old page lifts to the spine.
        flip = Flip(forward: forward, from: from, to: to, angle: 0, secondHalf: false)
        withAnimation(.easeIn(duration: 0.22)) {
            flip?.angle = forward ? -90 : 90
        } completion: {
            // Second half: the new page settles from the spine.
            flip = Flip(forward: forward, from: from, to: to, angle: forward ? 90 : -90, secondHalf: true)
            withAnimation(.easeOut(duration: 0.24)) {
                flip?.angle = 0
            } completion: {
                index = to
                flip = nil
            }
        }
    }

    private func jump(to page: Int) {
        flip = nil
        index = normalized(page)
    }

    private func prefetch(_ book: BookPages) {
        let ahead = (1...4).map { normalized(index) + $0 }.filter { $0 < book.pages.count }
        for i in ahead {
            let url = book.pages[i].url(width: Self.pagePx)
            Task { _ = await ImageStore.pages.image(url) }
        }
    }

    private func pageLabel(_ book: BookPages) -> String {
        let v = visible(book, start: index)
        guard let first = v.first else { return "" }
        let range = v.count > 1 ? "\(first.id + 1)–\(v[1].id + 1)" : "\(first.id + 1)"
        return "\(range) of \(book.pages.count)"
    }
}
