import SwiftUI
import AppKit

@main
struct CrateApp: App {
    @State private var engine = SearchEngine()
    @State private var library = Library()
    @State private var downloader = Downloader()
    @State private var updater = Updater()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate() }
    }

    var body: some Scene {
        WindowGroup("Crate") {
            ContentView()
                .environment(engine)
                .environment(library)
                .environment(downloader)
                .environment(updater)
                .frame(minWidth: 1040, minHeight: 660)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Stop Search") { engine.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!engine.isSearching)
            }
        }

        Settings {
            SettingsView()
                .environment(downloader)
        }
    }
}
