import Foundation
import Observation
import AVFoundation

/// What a player window plays: one item, or a queue (channel surfing / a playlist).
struct PlayerTarget: Codable, Hashable {
    struct Item: Codable, Hashable {
        var identifier: String
        var title: String
        var kind: MediaKind
        /// Other recordings of the same show (soundboard / audience…), for the source switch.
        var alternates: [Alt] = []
    }
    struct Alt: Codable, Hashable { var identifier: String; var label: String }

    var queue: [Item]
    var start: Int = 0
    var surf: Bool = false
}

/// Streams archive.org video and audio with AVFoundation (hardware decoding, nothing downloaded),
/// remembers where you stopped, and moves through a queue.
@MainActor @Observable
final class PlayerModel {
    let target: PlayerTarget
    private(set) var index: Int
    private(set) var identifier: String
    private(set) var title = ""
    private(set) var isAudio = false
    private(set) var tracks: [IAClient.IAFile] = []
    private(set) var trackIndex = 0
    private(set) var thumbs: [URL] = []
    private(set) var duration: Double = 0
    private(set) var status = "Loading…"
    private(set) var failed: String?

    let player = AVQueuePlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var lastSaved: Double = 0
    @ObservationIgnored private let client = IAClient()
    @ObservationIgnored private var trackOf: [ObjectIdentifier: Int] = [:]

    init(target: PlayerTarget) {
        self.target = target
        self.index = min(max(target.start, 0), max(target.queue.count - 1, 0))
        self.identifier = target.queue.first?.identifier ?? ""
    }

    var item: PlayerTarget.Item? { target.queue.indices.contains(index) ? target.queue[index] : nil }
    var hasNext: Bool { index + 1 < target.queue.count }
    var hasPrevious: Bool { index > 0 }

    func start() async {
        observe()
        await load(index: index)
    }

    func stop() {
        saveResume(force: true)
        player.pause()
        if let t = timeObserver { player.removeTimeObserver(t) }
        if let e = endObserver { NotificationCenter.default.removeObserver(e) }
        timeObserver = nil; endObserver = nil
    }

    // MARK: Loading

    func load(index i: Int, identifier override: String? = nil, keepPlace: Bool = false) async {
        guard target.queue.indices.contains(i) else { return }
        let keepTrack = trackIndex
        let keepTime = player.currentTime().seconds
        saveResume(force: true)
        index = i
        let it = target.queue[i]
        identifier = override ?? it.identifier
        title = it.title
        isAudio = it.kind == .liveAudio || it.kind == .audio
        failed = nil
        status = "Opening \(it.title)…"
        player.removeAllItems()
        tracks = []; thumbs = []; duration = 0; trackIndex = 0

        guard let meta = await metadataOrNil(identifier) else {
            failed = "Couldn't reach archive.org for this item."
            if target.surf, hasNext { await load(index: i + 1) }
            return
        }
        if isAudio {
            tracks = Self.audioTracks(meta)
            guard !tracks.isEmpty else { return unplayable(i, "No streamable audio (it may be stream-restricted on the site).") }
            let first = keepPlace ? min(keepTrack, tracks.count - 1) : 0
            queueTracks(from: first)
            if keepPlace, keepTime.isFinite, keepTime > 1 { _ = await player.seek(to: CMTime(seconds: keepTime, preferredTimescale: 600)) }
            status = "\(tracks.count) tracks"
        } else {
            guard let file = Self.videoFile(meta) else { return unplayable(i, "No streamable video file here.") }
            thumbs = meta.files.filter { $0.format == "Thumbnail" && $0.name.contains(".thumbs/") }
                .map(\.name).sorted()
                .map { IAClient.downloadURL(identifier, $0) }
            duration = file.seconds ?? 0
            player.insert(AVPlayerItem(url: IAClient.downloadURL(identifier, file.name)), after: nil)
            if let resume = resumePoint(), !target.surf {
                _ = await player.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
                status = "Resumed at \(Self.clock(resume))"
            } else {
                status = file.format
            }
        }
        player.play()
        UsageJournal.shared.log(isAudio ? "listen" : "play", ["id": identifier, "surf": target.surf])
    }

    private func unplayable(_ i: Int, _ why: String) {
        failed = why
        if target.surf, hasNext { Task { await load(index: i + 1) } }
    }

    private func metadataOrNil(_ id: String) async -> IAClient.ItemMetadata? {
        try? await client.metadata(id)
    }

    // MARK: Queue control

    func next() { guard hasNext else { return }; Task { await load(index: index + 1) } }
    func previous() { guard hasPrevious else { return }; Task { await load(index: index - 1) } }
    func togglePlay() { player.timeControlStatus == .playing ? player.pause() : player.play() }

    func playTrack(_ i: Int) {
        guard tracks.indices.contains(i) else { return }
        player.removeAllItems()
        queueTracks(from: i)
        player.play()
    }

    /// Switch to another recording of the same show, keeping the track and the time.
    func switchSource(_ id: String) {
        guard id != identifier else { return }
        Task { await load(index: index, identifier: id, keepPlace: true) }
    }

    func seek(fraction: Double) {
        let total = duration > 0 ? duration : (player.currentItem?.duration.seconds ?? 0)
        guard total.isFinite, total > 0 else { return }
        player.seek(to: CMTime(seconds: total * fraction, preferredTimescale: 600))
    }

    /// AVQueuePlayer gives near-gapless playback from one track into the next.
    private func queueTracks(from i: Int) {
        trackIndex = i
        trackOf = [:]
        for (n, t) in tracks.enumerated() where n >= i {
            let item = AVPlayerItem(url: IAClient.downloadURL(identifier, t.name))
            trackOf[ObjectIdentifier(item)] = n
            player.insert(item, after: nil)
        }
    }

    private func observe() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 2), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.ended(note.object as? AVPlayerItem) }
        }
    }

    private func tick() {
        if isAudio, let cur = player.currentItem, let i = trackOf[ObjectIdentifier(cur)] {
            if i != trackIndex { trackIndex = i }
        }
        if duration == 0, let d = player.currentItem?.duration.seconds, d.isFinite { duration = d }
        saveResume(force: false)
    }

    private func ended(_ item: AVPlayerItem?) {
        guard item != nil, player.items().count <= 1 else { return }
        // Last item of this entry finished.
        if !isAudio { clearResume() }
        if target.surf || isAudio, hasNext { next() }
    }

    // MARK: Resume

    private var resumeKey: String { "resume.\(identifier)" }

    private func resumePoint() -> Double? {
        let t = UserDefaults.standard.double(forKey: resumeKey)
        guard t > 15 else { return nil }
        if duration > 0, t > duration - 30 { return nil }
        return t
    }

    private func saveResume(force: Bool) {
        guard !isAudio, !identifier.isEmpty else { return }
        let t = player.currentTime().seconds
        guard t.isFinite, t > 0 else { return }
        if force || abs(t - lastSaved) >= 5 {
            UserDefaults.standard.set(t, forKey: resumeKey)
            lastSaved = t
        }
    }

    private func clearResume() { UserDefaults.standard.removeObject(forKey: resumeKey) }

    // MARK: Picking files

    static func videoFile(_ m: IAClient.ItemMetadata) -> IAClient.IAFile? {
        let files = m.files.filter { !$0.isPrivate }
        func pick(_ test: (String) -> Bool) -> IAClient.IAFile? {
            files.filter { test($0.format.lowercased()) && $0.name.lowercased().hasSuffix(".mp4") }.max { $0.size < $1.size }
        }
        // h.264 first (best quality that streams everywhere), then any MP4.
        return pick { $0.contains("h.264") } ?? pick { $0.contains("mpeg4") } ?? pick { _ in true }
            ?? files.first(where: { ["mov", "m4v"].contains(($0.name as NSString).pathExtension.lowercased()) })
    }

    static func audioTracks(_ m: IAClient.ItemMetadata) -> [IAClient.IAFile] {
        let files = m.files.filter { !$0.isPrivate }
        // MP3 streams start fastest; fall back to Ogg/FLAC isn't supported by AVFoundation, so MP3/M4A/WAV only.
        for pick in ["vbr mp3", "128kbps mp3", "64kbps mp3", "mp3", "m4a", "apple lossless", "wave"] {
            let set = files.filter { $0.format.lowercased().contains(pick) }
            if !set.isEmpty {
                return set.sorted { a, b in
                    let ta = Int(a.track.split(separator: "/").first ?? "") ?? Int.max
                    let tb = Int(b.track.split(separator: "/").first ?? "") ?? Int.max
                    return ta == tb ? a.name.localizedStandardCompare(b.name) == .orderedAscending : ta < tb
                }
            }
        }
        return []
    }

    static func clock(_ s: Double) -> String {
        guard s.isFinite else { return "–" }
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

extension WorkGroup {
    var isPlayable: Bool { kind != .texts && kind != .software && kind != .images }

    /// A player queue entry; live shows carry their other recordings for the source switch.
    func playerItem(_ d: Doc? = nil) -> PlayerTarget.Item {
        let doc = d ?? best
        let alts: [PlayerTarget.Alt] = kind == .liveAudio
            ? members.map { m in
                let src = m.isSoundboard ? "Soundboard" : m.isMatrix ? "Matrix" : "Audience"
                return PlayerTarget.Alt(identifier: m.id, label: "\(src) · \(m.id)")
            }
            : []
        return PlayerTarget.Item(identifier: doc.id, title: title, kind: kind, alternates: alts)
    }
}
