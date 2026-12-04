import SwiftUI
import AppKit

/// The standard update button of all of Adam's apps (the `app-self-update` skill): nothing while up to date,
/// "Restart to Update" when a newer release exists, "Updating…" while it downloads and installs.
struct UpdateToolbarItem: View {
    @Environment(Updater.self) private var updater
    @Environment(SearchEngine.self) private var engine

    var body: some View {
        switch updater.phase {
        case .available:
            Button { Task { await updater.install(resumeQuery: engine.text) } } label: {
                Label("Restart to Update", systemImage: "arrow.triangle.2.circlepath")
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help(whatsNew)
        case .downloading, .installing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Updating…").font(.caption)
            }
            .help("A new version is being prepared in the background")
        case .failed(let why):
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .help("Update problem: \(why)")
        default:
            EmptyView()
        }
    }

    private var whatsNew: String {
        let notes = (updater.latest?.notes ?? "")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "-*• ")) }
            .filter { !$0.isEmpty }
            .prefix(12)
            .map { "• " + $0 }
        // Crate installs only on click (the zip isn't fetched until then), so no "(Or just quit…)" line.
        return (["What's new:"] + (notes.isEmpty ? ["• Crate \(updater.latest?.version ?? "")"] : Array(notes))).joined(separator: "\n")
    }
}

/// App menu ▸ Check for Updates…: checks now and opens Settings on the Updates tab.
struct CheckForUpdatesButton: View {
    let updater: Updater
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Check for Updates…") {
            UserDefaults.standard.set("updates", forKey: "settingsTab")
            openSettings()
            NSApp.activate()
            Task { await updater.check() }
        }
    }
}
