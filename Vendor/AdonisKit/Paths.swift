import Foundation

/// The standard places. Named AppPaths so it doesn't collide with an app's own `Paths`.
public struct AppPaths: Sendable {
    /// Folder name under Application Support and Logs, e.g. "Crate".
    public let appName: String
    public init(appName: String) { self.appName = appName }

    /// ~/Library/Application Support/<App>, created on demand. Live data goes here, never in iCloud.
    public var support: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// ~/Library/Logs/<App>
    public var logs: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/\(appName)", isDirectory: true)
    }

    /// iCloud Drive/Claude
    public static var iCloudClaude: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Claude", isDirectory: true)
    }
}
