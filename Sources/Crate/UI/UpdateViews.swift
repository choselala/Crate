import SwiftUI

/// The toolbar's quiet update indicator: a green dot when current, an amber "Update" pill when a build is ready.
struct UpdateBadge: View {
    @Environment(Updater.self) private var updater
    @State private var showPanel = false

    var body: some View {
        Button { showPanel.toggle() } label: {
            HStack(spacing: 6) {
                switch updater.phase {
                case .checking:
                    ProgressView().controlSize(.mini)
                case .available:
                    Circle().fill(Theme.accent).frame(width: 8, height: 8)
                    Text("Update").font(.caption.weight(.semibold))
                case .downloading, .installing:
                    ProgressView(value: updater.progress).progressViewStyle(.circular).controlSize(.mini)
                    Text("Updating…").font(.caption)
                case .failed:
                    Circle().fill(Color.red.opacity(0.8)).frame(width: 7, height: 7)
                default:
                    Circle().fill(Color.green.opacity(0.65)).frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, updater.phase == .available ? 8 : 4)
            .padding(.vertical, 4)
            .background(updater.phase == .available ? Theme.accent.opacity(0.18) : Color.clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .popover(isPresented: $showPanel, arrowEdge: .bottom) { UpdatePanel() }
    }

    private var helpText: String {
        switch updater.phase {
        case .available: "Crate \(updater.latest?.version ?? "") is ready — click to update"
        case .failed(let why): "Update problem: \(why)"
        default: "Crate \(updater.currentVersion) — up to date"
        }
    }
}

struct UpdatePanel: View {
    @Environment(Updater.self) private var updater
    @Environment(SearchEngine.self) private var engine

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch updater.phase {
            case .available, .downloading, .installing, .failed:
                Text("Crate \(updater.latest?.version ?? "")").font(.title3.weight(.bold))
                Text("You have \(updater.currentVersion)").font(.caption).foregroundStyle(.secondary)
                if let notes = updater.latest?.notes, !notes.isEmpty {
                    ScrollView {
                        Text(notes).font(.callout).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                    .frame(maxHeight: 140)
                    .glassCard(radius: 10, padding: 10)
                }
                if updater.phase == .downloading || updater.phase == .installing || !updater.lines.isEmpty {
                    ProgressView(value: updater.progress)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(updater.lines.suffix(5).enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button(updater.isFailed ? "Try Again" : "Update Now") {
                        Task { await updater.install(resumeQuery: engine.text) }
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .disabled(updater.phase == .downloading || updater.phase == .installing)
                }
            default:
                Label("Crate \(updater.currentVersion) is up to date", systemImage: "checkmark.circle")
                    .font(.callout.weight(.semibold))
                if let t = updater.lastChecked {
                    Text("Checked \(t.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                }
                Button("Check Now") { Task { await updater.check() } }
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
