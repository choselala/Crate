import SwiftUI

/// The in-app experience for each kind of item, from one place.
@MainActor
enum Experience {
    /// Label for a specific item (lending-library books say Borrow).
    static func label(_ group: WorkGroup, _ doc: Doc) -> (String, String)? {
        if group.kind == .texts, doc.lending != .free {
            return Account.shared.loan(doc.id) != nil ? ("Read", "book") : ("Borrow", "books.vertical")
        }
        return label(group.kind)
    }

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
            openWindow(id: "reader", value: ReaderTarget(identifier: doc.id, title: doc.title, lending: doc.lending != .free ? true : nil))
        case .software:
            openWindow(id: "software", value: SoftwareTarget(identifier: doc.id, title: group.title))
        case .images:
            openWindow(id: "lighttable", value: ImageTarget(identifier: doc.id, title: group.title))
        }
    }
}
