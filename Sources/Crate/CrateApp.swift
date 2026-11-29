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

        WindowGroup("Reader", id: "reader", for: ReaderTarget.self) { $target in
            if let target {
                ReaderView(target: target)
                    .frame(minWidth: 760, minHeight: 560)
            }
        }
        .windowToolbarStyle(.unified)

        WindowGroup("Player", id: "player", for: PlayerTarget.self) { $target in
            if let target {
                PlayerView(target: target)
                    .frame(minWidth: 720, minHeight: 440)
            }
        }
        .windowToolbarStyle(.unified)

        Settings {
            SettingsView()
                .environment(downloader)
        }
    }
}
