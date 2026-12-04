import Foundation

/// The file locations FreeDesk reads and writes, derived from one home folder.
///
/// FreeDesk keeps its own files in `~/Library/Application Support/FreeDesk/`.
/// Two producers outside this repo still write to the folder of the earlier
/// app name, `~/Library/Application Support/NotchWidget/`: the news fetcher
/// (`news.json`, and it reads the vote and open outboxes from there) and the
/// finance producer (`finance.json`). Those files stay in the legacy folder
/// until the widget format (P2) and the finance producer change (L1) move them.
/// Every other file is in the FreeDesk folder.
public struct FreeDeskPaths: Sendable, Equatable {
    /// `~/Library/Application Support/FreeDesk/`.
    public let supportDirectory: URL
    /// `~/Library/Application Support/NotchWidget/`: read only for the
    /// producer files listed above and as the source of the one-time migration.
    public let legacyDirectory: URL

    public init(home: URL) {
        let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        supportDirectory = appSupport.appendingPathComponent("FreeDesk", isDirectory: true)
        legacyDirectory = appSupport.appendingPathComponent("NotchWidget", isDirectory: true)
    }

    /// Paths for the current user's home folder.
    public static var standard: FreeDeskPaths {
        FreeDeskPaths(home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
    }

    // MARK: FreeDesk's own files

    /// Every setting (`FreeDeskConfig`); shown and edited in Settings.
    public var config: URL { supportDirectory.appendingPathComponent(FreeDeskConfig.fileName) }
    /// Saved window layouts per workspace (`SavedLayouts`).
    public var layouts: URL { supportDirectory.appendingPathComponent(SavedLayouts.fileName) }

    /// Location for the weather page (latitude, longitude, place name).
    public var weatherConfig: URL { supportDirectory.appendingPathComponent("weather-config.json") }

    // MARK: Files that external producers own (legacy folder)

    /// Written by the news fetcher.
    public var newsSummary: URL { legacyDirectory.appendingPathComponent("news.json") }
    /// Vote outbox: FreeDesk appends, the news fetcher reads.
    public var newsVotes: URL { legacyDirectory.appendingPathComponent("news-votes.json") }
    /// Open outbox: FreeDesk appends, the news fetcher reads.
    public var newsOpens: URL { legacyDirectory.appendingPathComponent("news-opens.json") }
    /// Written by the finance producer.
    public var financeSummary: URL { legacyDirectory.appendingPathComponent("finance.json") }
}
