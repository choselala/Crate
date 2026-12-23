import AdonisKit
import SwiftUI
import AppKit

@main
struct CrateApp: App {
    @State private var engine = SearchEngine()
    @State private var library = Library()
    @State private var downloader = Downloader()
    @State private var updater = Updater()

    init() {
        AppLog.start()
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
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            CommandGroup(after: .toolbar) {
                Button("Stop Search") { engine.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!engine.isSearching)
            }
            CommandGroup(after: .newItem) {
                Button("Show Downloads Folder") {
                    try? FileManager.default.createDirectory(at: downloader.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(downloader.folder)
                }
                .keyboardShortcut("l", modifiers: [.command, .option])
            }
        }

        WindowGroup("Reader", id: "reader", for: ReaderTarget.self) { $target in
            if let target {
                ReaderWindow(target: target)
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

        WindowGroup("Light Table", id: "lighttable", for: ImageTarget.self) { $target in
            if let target { LightTableView(target: target).frame(minWidth: 720, minHeight: 520) }
        }
        .windowToolbarStyle(.unified)

        WindowGroup("Software", id: "software", for: SoftwareTarget.self) { $target in
            if let target { SoftwareView(target: target).frame(minWidth: 760, minHeight: 560) }
        }
        .windowToolbarStyle(.unified)

        Window("Sign in to archive.org", id: "signin") {
            SignInSheet()
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environment(downloader)
                .environment(updater)
                .environment(engine)
        }
    }
}
