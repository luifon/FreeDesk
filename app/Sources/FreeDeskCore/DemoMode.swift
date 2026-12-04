import Foundation

/// Demo mode (`FREEDESK_DEMO=1`): FreeDesk runs for a screen recording that
/// other people may see.
///
/// - Every widget shows synthetic data, as with `FREEDESK_MOCK=1`.
/// - FreeDesk reads and writes only the demo support folder
///   `~/Library/Application Support/FreeDesk/demo/`; the normal
///   `config.json`, `windows.json`, notes and widget files are not read and
///   not changed. When the demo folder has no `config.json`, FreeDesk writes
///   `DemoMode.config` there. Delete the folder to start a demo again from
///   the same state.
/// - The Dock shows only the apps that the demo configuration names, and
///   workspaces move only those apps' windows. Other running apps are left
///   out of the Dock and their windows are not touched.
/// - Different from `FREEDESK_MOCK=1`: the macOS Dock is hidden, a workspace
///   switch minimizes and restores the windows of the named apps, and the
///   screenshots widget changes the macOS screenshot folder to the demo
///   folder (restored when FreeDesk quits or the widget is removed).
///
/// SYNTHETIC ONLY. This repo is public: the configuration names only apps
/// that every Mac has.
public enum DemoMode {
    public static let environmentKey = "FREEDESK_DEMO"

    /// True when this process runs in demo mode.
    public static var isOn: Bool { isOn(ProcessInfo.processInfo.environment) }

    public static func isOn(_ environment: [String: String]) -> Bool {
        environment[environmentKey] == "1"
    }

    /// The name of the demo support folder inside FreeDesk's support folder.
    public static let folderName = "demo"

    /// The synthetic row tags of the "needs me" demo and mock widget, with
    /// their colors.
    public static let needsMeTagColors = [
        TagColor(tag: "Home", color: "#62dcff"), TagColor(tag: "Health", color: "#73e9ac"),
        TagColor(tag: "Travel", color: "#c794ff"), TagColor(tag: "Admin", color: "#89aaff"),
    ]

    /// The configuration written to a demo folder that has no `config.json`.
    /// Two workspaces with apps that every Mac has, every built-in widget,
    /// and the two synthetic list widgets of `FREEDESK_MOCK=1` ("What needs
    /// me" and "Agents"). No command of the Mac's user is named.
    public static let config = FreeDeskConfig(
        workspaces: [
            Workspace(id: "work", name: "Work", shortcut: "cmd+opt+1",
                      apps: ["com.apple.finder", "com.apple.TextEdit", "com.apple.Safari", "com.apple.Notes",
                             "com.apple.iCal", "com.apple.Terminal", "com.apple.systempreferences"],
                      widgets: ["calendar", "needs-me", "agents", "system", "clocks", "focus", "controls",
                                "screenshots", "quick-note", "actions", "workspace"]),
            Workspace(id: "personal", name: "Personal", shortcut: "cmd+opt+2",
                      apps: ["com.apple.finder", "com.apple.TextEdit", "com.apple.Safari", "com.apple.Music",
                             "com.apple.Photos", "com.apple.Maps"],
                      widgets: ["calendar", "controls", "screenshots", "quick-note", "workspace"]),
        ],
        dock: DockSettings(keepWindowsOffDock: false, hideApps: []),
        widgets: WidgetSettings(
            clocks: [CityClock(city: "New York", short: "NY", timeZone: "America/New_York"),
                     CityClock(city: "London", short: "LDN", timeZone: "Europe/London"),
                     CityClock(city: "Tokyo", short: "TYO", timeZone: "Asia/Tokyo")],
            screenshots: ScreenshotSettings(folder: "~/Library/Application Support/FreeDesk/demo/Screenshots"),
            custom: [
                CustomWidget(id: "news", file: "news.widget.json", surfaces: [.notch]),
                CustomWidget(id: "weather", file: "weather.widget.json", surfaces: [.notch]),
                CustomWidget(id: "finance", file: "finance.widget.json", surfaces: [.notch]),
                CustomWidget(id: "needs-me", file: "needs-me.widget.json", surfaces: [.dock], tagColors: needsMeTagColors),
                CustomWidget(id: "agents", file: "agents.widget.json", surfaces: [.dock], dismissUntilChanged: true),
            ]),
        quickActions: [
            QuickAction(label: "Start focus", icon: "timer", action: .builtIn("focus-start")),
            QuickAction(label: "Mute mic", icon: "mic.slash", action: .builtIn("mic-mute")),
            QuickAction(label: "Next workspace", icon: "rectangle.2.swap", action: .builtIn("switch-workspace")),
            QuickAction(label: "Save layout", icon: "square.grid.2x2", action: .builtIn("save-layout")),
        ],
        notch: NotchSettings(pages: ["meetings", "news", "weather", "finance"])
    )

    /// The bundle ids that a configuration names in its workspaces (plain
    /// bundle ids, also of group members; instances are left out). In demo mode only these
    /// apps are in the Dock and in workspaces.
    public static func namedApps(_ config: FreeDeskConfig) -> Set<String> {
        Set(config.workspaces.flatMap(\.allApps).compactMap { if case .bundle(let id) = $0 { id } else { nil } })
    }

    /// Synthetic notification badges by bundle id. In demo mode the Dock
    /// shows these in place of the macOS Dock's badges, whether the app
    /// runs or not, so a recording shows badges and a group's total without
    /// any real message count.
    public static let badges: [String: String] = [
        "com.apple.Notes": "3",
        "com.apple.iCal": "1",
        "com.apple.TextEdit": "12",
    ]

    /// The demo badges of the Dock's app entries, by entry id.
    public static func badges(for apps: [DockAppEntry]) -> [String: String] {
        var out: [String: String] = [:]
        for app in apps {
            guard let id = app.bundleId,
                  let badge = badges.first(where: { $0.key.caseInsensitiveCompare(id) == .orderedSame })?.value else { continue }
            out[app.id] = badge
        }
        return out
    }
}
