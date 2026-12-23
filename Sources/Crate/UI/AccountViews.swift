import SwiftUI
import WebKit

/// archive.org's own login page inside Crate. Signs in with "Email me a code" or a password;
/// Crate never handles the password. Closes itself as soon as the session appears.
struct SignInSheet: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var signedIn = false
    private func dismiss() { dismissWindow(id: "signin") }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Sign in to archive.org", systemImage: "person.crop.circle").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            WebPage(url: URL(string: "https://archive.org/account/login")!) { _ in
                Task {
                    await Account.shared.refresh()
                    if Account.shared.isSignedIn && !signedIn {
                        signedIn = true
                        UsageJournal.shared.log("sign_in")
                        try? await Task.sleep(for: .milliseconds(600))
                        dismiss()
                    }
                }
            }
            Divider()
            Text("Tip: “Email me a code” is the quickest way in. Google’s button may not work inside apps — Google blocks sign-in from embedded browsers.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(width: 560, height: 720)
    }
}

/// A WKWebView on Crate's persistent web data (so the archive.org session is shared and kept).
struct WebPage: NSViewRepresentable {
    let url: URL
    var css: String? = nil
    /// Left and right always go to the page (archive.org's reader turns pages with them), wherever the focus was.
    var arrowKeys = false
    var onLoad: (WKWebView) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(onLoad: onLoad) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        if let css {
            let js = "var s=document.createElement('style');s.textContent=`\(css)`;document.documentElement.appendChild(s);"
            cfg.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let v = arrowKeys ? ArrowKeyWebView(frame: .zero, configuration: cfg) : WKWebView(frame: .zero, configuration: cfg)
        v.navigationDelegate = context.coordinator
        v.uiDelegate = context.coordinator
        v.allowsBackForwardNavigationGestures = true
        v.load(URLRequest(url: url))
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onLoad: (WKWebView) -> Void
        private var popups: [NSWindow] = []
        init(onLoad: @escaping (WKWebView) -> Void) { self.onLoad = onLoad }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onLoad(webView) }

        /// Pop-ups (e.g. "Sign in with Google") open in a small window that keeps its link to the page.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
            popup.uiDelegate = self
            popup.navigationDelegate = self
            let w = NSWindow(contentRect: popup.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "Sign in"
            w.contentView = popup
            w.isReleasedWhenClosed = false
            w.center()
            w.makeKeyAndOrderFront(nil)
            popups.append(w)
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            popups.filter { $0.contentView === webView }.forEach { $0.close() }
            popups.removeAll { $0.contentView === webView }
        }
    }
}

/// The page only hears the keyboard while it has the focus, and a new window doesn't give it that.
/// So an arrow key pressed in this window first moves the focus to the page, unless it is there already.
final class ArrowKeyWebView: WKWebView {
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, let window = self.window, event.window === window, event.keyCode == 123 || event.keyCode == 124,
               event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
               (window.firstResponder as? NSView)?.isDescendant(of: self) != true {
                window.makeFirstResponder(self)
            }
            return event
        }
    }
}

/// Toolbar control: who's signed in, with sign in / out and the loans list.
struct AccountButton: View {
    @Environment(\.openWindow) private var openWindow
    private var account: Account { Account.shared }

    var body: some View {
        Menu {
            if let name = account.screenName {
                Text("Signed in as \(name)")
                if !account.loans.isEmpty {
                    Section("Borrowed") {
                        ForEach(account.loans) { l in
                            Button("\(l.title) — \(l.summary)") {
                                openWindow(id: "reader", value: ReaderTarget(identifier: l.id, title: l.title, lending: true))
                            }
                        }
                    }
                }
                Button("Sign Out") { Task { await account.signOut() } }
            } else {
                Button("Sign in to archive.org…") { openWindow(id: "signin") }
                Text("Needed to borrow lending-library books")
            }
        } label: {
            Image(systemName: account.isSignedIn ? "person.crop.circle.fill" : "person.crop.circle")
                .foregroundStyle(account.isSignedIn ? Theme.accent : Color.secondary)
        }
        .menuIndicator(.hidden)
        .help(account.screenName.map { "archive.org: \($0)" } ?? "Sign in to archive.org to borrow books")
    }
}

/// Lending-library books: borrow, read in archive.org's own reader (it keeps the loan alive), return.
struct LendingReaderView: View {
    @Environment(\.openWindow) private var openWindow
    let target: ReaderTarget
    @State private var availability: Account.Availability?
    @State private var working = false
    @State private var error: String?
    @State private var reading = false
    private var account: Account { Account.shared }

    var body: some View {
        Group {
            if !account.isSignedIn {
                panel(title: "This book is in archive.org’s lending library",
                      text: "Sign in once to borrow it. You’ll stay signed in.") {
                    Button { openWindow(id: "signin") } label: { Label("Sign in to archive.org", systemImage: "person.crop.circle") }
                        .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.large)
                }
            } else if reading || account.loan(target.identifier) != nil {
                WebPage(url: URL(string: "https://archive.org/details/\(target.identifier)?view=theater#page/n0/mode/2up")!,
                        css: "ia-topnav, .topnav, #topnav, header.ia-header, .ia-banners, #theatre-ia-wrap > .container-ia > .row:first-child { display:none !important; }",
                        arrowKeys: true)
            } else if let a = availability {
                panel(title: "Borrow this book",
                      text: a.canBorrow || a.canBrowse ? "Free with your archive.org account." :
                        a.waitlist > 0 ? "All copies are out · \(a.waitlist) waiting." : "No copy is free right now.") {
                    HStack(spacing: 10) {
                        if a.canBrowse {
                            Button { borrow(long: false) } label: { Label("Borrow for 1 hour", systemImage: "book") }
                                .buttonStyle(.borderedProminent).tint(Theme.accent)
                                .help("Renews automatically while you keep reading")
                        }
                        if a.canBorrow {
                            Button { borrow(long: true) } label: { Label("Borrow for 14 days", systemImage: "calendar") }
                                .buttonStyle(.bordered)
                        }
                        Button { NSWorkspace.shared.open(URL(string: "https://archive.org/details/\(target.identifier)")!) } label: {
                            Label("Open on archive.org", systemImage: "safari")
                        }
                        .buttonStyle(.bordered)
                    }
                    .controlSize(.large)
                    .disabled(working)
                }
            } else {
                ProgressView("Checking the lending library…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .bottom) {
            if let error {
                Text(error).font(.callout).padding(10).background(.red.opacity(0.85), in: Capsule()).foregroundStyle(.white).padding()
            }
        }
        .navigationTitle(target.title)
        .navigationSubtitle(account.loan(target.identifier)?.summary ?? "Lending library")
        .toolbar {
            if account.loan(target.identifier) != nil || reading {
                Button { giveBack() } label: { Label("Return", systemImage: "arrow.uturn.backward.circle") }
                    .help("Return this book now")
                    .disabled(working)
            }
        }
        .task(id: account.isSignedIn) {
            guard account.isSignedIn else { return }
            let a = await account.availability(target.identifier)
            availability = a
            if a.userHasLoan { reading = true }
        }
    }

    private func panel<A: View>(title: String, text: String, @ViewBuilder actions: () -> A) -> some View {
        VStack(spacing: 16) {
            RemoteImage(url: URL(string: "https://archive.org/services/img/\(target.identifier)")!, symbol: "book", fit: true)
                .frame(maxWidth: 260, maxHeight: 340)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(radius: 16, y: 6)
            Text(title).font(.title2.weight(.semibold))
            Text(text).foregroundStyle(.secondary)
            actions()
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.07))
    }

    private func borrow(long: Bool) {
        working = true; error = nil
        Task {
            do {
                try await account.borrow(target.identifier, title: target.title, long: long)
                reading = true
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }

    private func giveBack() {
        working = true; error = nil
        Task {
            do {
                try await account.giveBack(target.identifier)
                reading = false
                availability = await account.availability(target.identifier)
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }
}
