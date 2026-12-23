import AdonisKit
import Foundation

/// Crate's own files that every Mac should see: iCloud Drive/Claude/Apps/Crate/.
/// (Files the person downloads go to ~/Downloads/Crate Downloads; see Downloader.)
enum CrateFiles {
    static let shared = AppPaths.iCloudClaude.appendingPathComponent("Apps/Crate", isDirectory: true)
}
