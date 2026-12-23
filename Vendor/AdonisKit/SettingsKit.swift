import SwiftUI
import AppKit

// MARK: - SettingsKit: the shared look of Settings in every app
//
// It depends on nothing app-specific.
//   • StatusDot: ● green = working · ● amber = needs a look · ● red = not working / missing · ○ grey = off or optional
//   • ServiceIcon: the service's own logo (its site icon, fetched once, cached), an SF Symbol until it loads
//   • ServiceRow: logo · name · short status · dot. The whole story of an account or source on one line.
//   • KeyLightsRow: one light per key the app uses, against the shared keys.env (iCloud Drive → Claude)

public enum Health: Int, Comparable {
    case off = 0, ok = 1, warn = 2, bad = 3
    public static func < (a: Health, b: Health) -> Bool { a.rawValue < b.rawValue }
    public var color: Color {
        switch self {
        case .ok: return .green
        case .warn: return .orange
        case .bad: return .red
        case .off: return .secondary
        }
    }
}

public struct StatusDot: View {
    public let health: Health
    public var size: CGFloat = 9
    public init(health: Health, size: CGFloat = 9) {
        self.health = health
        self.size = size
    }
    public var body: some View {
        Circle()
            .fill(health == .off ? Color.clear : health.color)
            .overlay(Circle().strokeBorder(health.color.opacity(health == .off ? 0.6 : 0), lineWidth: 1.2))
            .frame(width: size, height: size)
            .shadow(color: health == .off ? .clear : health.color.opacity(0.55), radius: 2.5)
            .accessibilityLabel(health == .ok ? "Working" : health == .warn ? "Needs attention" : health == .bad ? "Not working" : "Off")
    }
}

/// Site icons, fetched once from DuckDuckGo's icon service (only the service's domain is sent) and cached on disk.
@MainActor
public enum IconCache {
    private static var mem: [String: NSImage] = [:]
    private static var dir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent((Bundle.main.bundleIdentifier ?? "app") + "/service-icons")
    }
    public static func cached(_ domain: String) -> NSImage? {
        if let i = mem[domain] { return i }
        let i = NSImage(contentsOf: dir.appendingPathComponent(domain + ".png"))
        if let i { mem[domain] = i }
        return i
    }
    public static func load(_ domain: String) async -> NSImage? {
        if let i = cached(domain) { return i }
        guard let u = URL(string: "https://icons.duckduckgo.com/ip3/\(domain).ico"),
              let (d, r) = try? await URLSession.shared.data(from: u),
              (r as? HTTPURLResponse)?.statusCode == 200, let img = NSImage(data: d), img.isValid else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent(domain + ".png"))
        }
        mem[domain] = img
        return img
    }
}

public struct ServiceIcon: View {
    public let domain: String?
    public var symbol = "globe"
    public var size: CGFloat = 18
    // An ObservableObject instead of @State: @State is a macro in some SDKs, and a Mac with Command Line Tools only can't expand it.
    @StateObject private var box = IconBox()
    public init(domain: String?, symbol: String = "globe", size: CGFloat = 18) {
        self.domain = domain
        self.symbol = symbol
        self.size = size
    }
    private var img: NSImage? { box.img }

    public var body: some View {
        Group {
            if let img {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: symbol).resizable().aspectRatio(contentMode: .fit).foregroundStyle(.secondary).padding(1)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .task(id: domain) {
            guard let domain else { return }
            if let c = IconCache.cached(domain) { box.img = c } else { box.img = await IconCache.load(domain) }
        }
    }
}

public final class IconBox: ObservableObject { @Published var img: NSImage? }

/// logo · name ………… short status ●
public struct ServiceRow: View {
    public let name: String
    public var domain: String? = nil
    public var symbol = "globe"
    public let health: Health
    public var status: String = ""
    public init(name: String, domain: String? = nil, symbol: String = "globe", health: Health, status: String = "") {
        self.name = name
        self.domain = domain
        self.symbol = symbol
        self.health = health
        self.status = status
    }
    public var body: some View {
        HStack(spacing: 8) {
            ServiceIcon(domain: domain, symbol: symbol)
            Text(name).fontWeight(.medium)
            Spacer(minLength: 8)
            Text(status).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            StatusDot(health: health)
        }
    }
}

/// A key the app uses, compared with the shared keys.env.
public struct KeyLight: Identifiable {
    public let id: String          // name in keys.env, e.g. TMDB_API_KEY
    public let label: String       // short, e.g. TMDB
    public let inApp: Bool
    public let inFile: Bool
    public var optional = false
    public var purpose = ""        // what the app uses it for (tooltip)
    public init(id: String, label: String, inApp: Bool, inFile: Bool, optional: Bool = false, purpose: String = "") {
        self.id = id
        self.label = label
        self.inApp = inApp
        self.inFile = inFile
        self.optional = optional
        self.purpose = purpose
    }

    public var health: Health {
        if inApp && inFile { return .ok }
        if inApp || inFile { return .warn }
        return optional ? .off : .bad
    }
    public var help: String {
        let what = purpose.isEmpty ? "" : " (\(purpose))"
        if inApp && inFile { return "\(label)\(what): saved here and in keys.env" }
        if inApp { return "\(label)\(what): saved here, but not in keys.env. Save to Keys File shares it with your other Macs and apps." }
        if inFile { return "\(label)\(what): in keys.env, but not in this app. Import Keys File brings it in." }
        return optional ? "\(label)\(what): optional, not set" : "\(label)\(what): missing here and in keys.env"
    }
}

extension Array where Element == KeyLight {
    public var worst: Health { map(\.health).max() ?? .off }
}

/// ● TMDB  ● OMDb  ● Plex  ○ setlist.fm   [Save 1 to Keys File] [Import 1]
public struct KeyLightsRow: View {
    public let lights: [KeyLight]
    public let save: () -> Void
    public let importKeys: () -> Void
    public init(lights: [KeyLight], save: @escaping () -> Void, importKeys: @escaping () -> Void) {
        self.lights = lights
        self.save = save
        self.importKeys = importKeys
    }
    public var body: some View {
        let toSave = lights.filter { $0.inApp && !$0.inFile }.count
        let toImport = lights.filter { !$0.inApp && $0.inFile }.count
        HStack(spacing: 12) {
            ForEach(lights) { l in
                HStack(spacing: 5) { StatusDot(health: l.health); Text(l.label) }.help(l.help)
            }
            Spacer(minLength: 4)
            if toSave > 0 { Button("Save \(toSave) to Keys File", action: save) }
            if toImport > 0 { Button("Import \(toImport)", action: importKeys) }
        }
    }
}

/// The Accounts tab's icon gets a warning badge while any key or account needs a look.
public func accountsTabSymbol(_ health: Health) -> String {
    health >= .warn ? "person.crop.circle.badge.exclamationmark" : "person.crop.circle"
}

/// The key to the dots, as a section footer: ● Working  ● Needs a look  ● Missing  ○ Off
public struct HealthLegend: View {
    public var items: [(Health, String)] = [(.ok, "Working"), (.warn, "Needs a look"), (.bad, "Missing or failing"), (.off, "Off / not yet")]
    public init() {}
    public init(items: [(Health, String)]) { self.items = items }
    public var body: some View {
        HStack(spacing: 12) {
            ForEach(items.indices, id: \.self) { i in
                HStack(spacing: 4) { StatusDot(health: items[i].0, size: 7); Text(items[i].1) }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}
