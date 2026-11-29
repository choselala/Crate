import SwiftUI
import AVKit

/// macOS's own player view: hardware decoding, picture-in-picture, full screen, native controls.
struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer
    var compact = false

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = compact ? .inline : .floating
        v.allowsPictureInPicturePlayback = true
        v.showsFullScreenToggleButton = !compact
        v.videoGravity = .resizeAspect
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

/// "Lights down" for films and video, a show player for live recordings, a jukebox for radio and 78s.
struct PlayerView: View {
    @State private var model: PlayerModel
    @FocusState private var focused: Bool

    init(target: PlayerTarget) {
        _model = State(initialValue: PlayerModel(target: target))
    }

    var body: some View {
        Group {
            if model.isAudio { audioBody } else { videoBody }
        }
        .background(Color.black)
        .navigationTitle(model.title)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup {
                if model.target.queue.count > 1 {
                    Button { model.previous() } label: { Image(systemName: "backward.end.fill") }
                        .disabled(!model.hasPrevious).help("Previous (←)")
                    Button { model.next() } label: { Image(systemName: "forward.end.fill") }
                        .disabled(!model.hasNext).help(model.target.surf ? "Next channel (→ or N)" : "Next (→)")
                }
                Button {
                    NSWorkspace.shared.open(URL(string: "https://archive.org/details/\(model.identifier)")!)
                } label: { Image(systemName: "safari") }
                    .help("Open on archive.org")
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.rightArrow) { model.next(); return .handled }
        .onKeyPress(.leftArrow) { model.previous(); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "nN")) { _ in model.next(); return .handled }
        .onKeyPress(.space) { model.togglePlay(); return .handled }
        .task { focused = true; await model.start() }
        .onDisappear { model.stop() }
    }

    private var subtitle: String {
        var parts: [String] = []
        if model.target.surf { parts.append("Channel \(model.index + 1) of \(model.target.queue.count)") }
        else if model.target.queue.count > 1 { parts.append("\(model.index + 1) of \(model.target.queue.count)") }
        parts.append(model.failed ?? model.status)
        return parts.joined(separator: " · ")
    }

    // MARK: Video

    private var videoBody: some View {
        VStack(spacing: 0) {
            ZStack {
                NativePlayer(player: model.player)
                if let failed = model.failed {
                    VStack(spacing: 10) {
                        Image(systemName: "tv.slash").font(.largeTitle)
                        Text(failed).multilineTextAlignment(.center)
                        if model.hasNext { Button("Next") { model.next() } }
                    }
                    .foregroundStyle(.secondary)
                    .padding(24)
                    .glassCard()
                }
                if model.target.surf {
                    VStack {
                        HStack {
                            Text("CH \(model.index + 1)")
                                .font(.system(size: 22, weight: .heavy, design: .monospaced))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(16)
                    .allowsHitTesting(false)
                }
            }
            if !model.thumbs.isEmpty { filmstrip }
        }
    }

    /// archive.org's own preview frames: click one to jump to that point.
    private var filmstrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 4) {
                ForEach(Array(model.thumbs.enumerated()), id: \.offset) { i, url in
                    Button { model.seek(fraction: Double(i) / Double(max(model.thumbs.count, 1))) } label: {
                        RemoteImage(url: url, symbol: "film", store: .shared, fit: false)
                            .frame(width: 96, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    .buttonStyle(.plain)
                    .help(model.duration > 0 ? "Jump to \(PlayerModel.clock(model.duration * Double(i) / Double(model.thumbs.count)))" : "Jump here")
                }
            }
            .padding(8)
        }
        .frame(height: 70)
        .background(Color(white: 0.06))
    }

    // MARK: Audio (show player / jukebox)

    private var audioBody: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { RemoteImage(url: URL(string: "https://archive.org/services/img/\(model.identifier)")!, symbol: "music.note") }
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
                Text(model.title).font(.title2.weight(.bold)).lineLimit(3)
                if let alts = model.item?.alternates, alts.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("SOURCE").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        Picker("Source", selection: Binding(get: { model.identifier }, set: { model.switchSource($0) })) {
                            ForEach(alts, id: \.identifier) { Text($0.label).tag($0.identifier) }
                        }
                        .labelsHidden()
                        .help("Switch recording — keeps your place in the show")
                    }
                }
                Spacer()
                NativePlayer(player: model.player, compact: true).frame(height: 60)
            }
            .padding(20)
            .frame(width: 300)
            .frame(maxHeight: .infinity)
            .background(Ambient(url: URL(string: "https://archive.org/services/img/\(model.identifier)")))
            .clipped()

            List {
                ForEach(Array(model.tracks.enumerated()), id: \.offset) { i, t in
                    Button { model.playTrack(i) } label: {
                        HStack(spacing: 10) {
                            Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                            if i == model.trackIndex {
                                Image(systemName: "speaker.wave.2.fill").foregroundStyle(Theme.accent).font(.caption)
                            }
                            Text(t.title.isEmpty ? (t.name as NSString).deletingPathExtension : t.title)
                                .fontWeight(i == model.trackIndex ? .semibold : .regular)
                                .lineLimit(1)
                            Spacer()
                            Text(t.seconds.map(PlayerModel.clock) ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .overlay {
                if let failed = model.failed {
                    ContentUnavailableView("Can't play this here", systemImage: "speaker.slash", description: Text(failed))
                }
            }
        }
    }
}
