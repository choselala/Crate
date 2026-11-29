import SwiftUI

/// The in-app experience for each kind of item, from one place.
@MainActor
enum Experience {
    static func label(_ kind: MediaKind) -> (String, String)? {
        switch kind {
        case .movies, .video: ("Play", "play.fill")
        case .liveAudio, .audio: ("Listen", "headphones")
        case .texts: ("Read", "book")
        case .software: ("Play now", "gamecontroller")
        case .images: ("View", "photo.on.rectangle")
        }
    }

    static func open(_ group: WorkGroup, _ doc: Doc, with openWindow: OpenWindowAction) {
        switch group.kind {
        case .movies, .video, .liveAudio, .audio:
            openWindow(id: "player", value: PlayerTarget(queue: [group.playerItem(doc)]))
        case .texts:
            openWindow(id: "reader", value: ReaderTarget(identifier: doc.id, title: doc.title))
        case .software:
            openWindow(id: "software", value: SoftwareTarget(identifier: doc.id, title: group.title))
        case .images:
            openWindow(id: "lighttable", value: ImageTarget(identifier: doc.id, title: group.title))
        }
    }
}
