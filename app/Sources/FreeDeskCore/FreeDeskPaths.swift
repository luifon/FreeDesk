import Foundation

/// The file locations FreeDesk reads and writes, derived from one home folder.
///
/// FreeDesk keeps its files in `~/Library/Application Support/FreeDesk/`.
/// File-fed widgets are in its `widgets/` folder. The folder of the earlier
/// app name, `~/Library/Application Support/NotchWidget/`, is read only by the
/// one-time migration at start; producers that still write there are
/// converted by local adapter programs outside FreeDesk (`docs/widgets.md`).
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

    /// The paths of demo mode (`DemoMode`): both folders are inside
    /// `<support folder>/demo/`, so nothing outside it is read or written.
    public init(demoHome home: URL) {
        let normal = FreeDeskPaths(home: home)
        supportDirectory = normal.supportDirectory.appendingPathComponent(DemoMode.folderName, isDirectory: true)
        legacyDirectory = supportDirectory.appendingPathComponent("legacy", isDirectory: true)
    }

    /// Paths in another support folder (`FREEDESK_SUPPORT_DIR`); the legacy
    /// folder is inside it, so nothing outside it is read or written.
    public init(supportDirectory: URL) {
        self.supportDirectory = supportDirectory
        legacyDirectory = supportDirectory.appendingPathComponent("legacy", isDirectory: true)
    }

    /// The environment variable that moves every FreeDesk file to another
    /// folder, for checks of a new install without the user's files.
    public static let supportDirectoryVariable = "FREEDESK_SUPPORT_DIR"

    /// Paths for the current user's home folder; the folder in
    /// `FREEDESK_SUPPORT_DIR` when it is set to an absolute path; the demo
    /// folder in demo mode (`FREEDESK_DEMO=1`).
    public static var standard: FreeDeskPaths {
        standard(environment: ProcessInfo.processInfo.environment)
    }

    public static func standard(environment: [String: String]) -> FreeDeskPaths {
        if let dir = environment[supportDirectoryVariable], dir.hasPrefix("/") {
            return FreeDeskPaths(supportDirectory: URL(fileURLWithPath: dir, isDirectory: true))
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        return DemoMode.isOn ? FreeDeskPaths(demoHome: home) : FreeDeskPaths(home: home)
    }

    // MARK: FreeDesk's own files

    /// Every setting (`FreeDeskConfig`); shown and edited in Settings.
    public var config: URL { supportDirectory.appendingPathComponent(FreeDeskConfig.fileName) }
    /// Saved window layouts per workspace (`SavedLayouts`).
    public var layouts: URL { supportDirectory.appendingPathComponent(SavedLayouts.fileName) }
    /// The window records of workspaces and the active workspace
    /// (`WorkspaceState`); written by FreeDesk only.
    public var windows: URL { supportDirectory.appendingPathComponent(WorkspaceStateStore.fileName) }

    /// Location for the weather producer (`producers/weather/`): latitude,
    /// longitude, place name. FreeDesk itself does not read it.
    public var weatherConfig: URL { supportDirectory.appendingPathComponent("weather-config.json") }

    // MARK: Widgets

    /// Quota snapshots written by the optional AI usage producers.
    public var aiUsageDirectory: URL { supportDirectory.appendingPathComponent("ai-usage", isDirectory: true) }

    /// The folder of the widget files (`<id>.widget.json`) and their outbox
    /// files (`<id>.actions.jsonl`).
    public var widgetsDirectory: URL { supportDirectory.appendingPathComponent("widgets", isDirectory: true) }

    /// The widget file named `file` in `widgets.custom`.
    public func widgetFile(_ file: String) -> URL { widgetsDirectory.appendingPathComponent(file) }

    /// The outbox of widget `id`: FreeDesk appends, the producer reads.
    public func widgetOutbox(_ id: String) -> URL { widgetsDirectory.appendingPathComponent("\(id).actions.jsonl") }

    /// Items hidden by "dismiss until changed" (`WidgetDismissals`).
    public var widgetDismissals: URL { supportDirectory.appendingPathComponent(WidgetDismissals.fileName) }
    /// Meetings whose flash the operator stopped (`MeetingAcknowledgementStore`).
    public var meetingAcknowledgements: URL {
        supportDirectory.appendingPathComponent(MeetingAcknowledgementStore.fileName)
    }
}
