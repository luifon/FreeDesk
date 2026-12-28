import Foundation

/// The contents of `config.json`: every setting FreeDesk has.
///
/// The file and the Settings window show the same values. Sections for
/// features that later parts build (Dock, workspaces, widgets, dictation) are
/// already here, so the file has one shape from the start. The format is
/// documented in `docs/config.md` and `docs/config.schema.json`.
public struct FreeDeskConfig: Equatable, Sendable {
    /// The schema version this FreeDesk reads and writes.
    /// Version 2 (FreeDesk P2): the notch pages news, weather and finance are
    /// file-fed widgets listed in `widgets.custom`.
    /// Version 3: each workspace has one ordered `items` list (apps,
    /// instances, app groups, widgets, folders, links) in place of `apps`,
    /// `widgets`, `folders` and `links`.
    public static let currentSchemaVersion = 3

    public var schemaVersion: Int
    public var workspaces: [Workspace]
    /// Windows that always belong to one workspace (`WindowRule`).
    public var windowRules: [WindowRule] = []
    public var dock: DockSettings
    public var widgets: WidgetSettings
    /// Commands that widget items can run, by id. A widget file can only name
    /// one of these ids; it can never supply a command itself.
    public var actions: [ConfiguredAction]
    public var quickActions: [QuickAction]
    public var dictation: DictationSettings
    public var notch: NotchSettings
    /// Keys of `config.json` that this version does not know (`UnknownKeys`).
    public var unknownKeys = UnknownKeys()

    public init(schemaVersion: Int = FreeDeskConfig.currentSchemaVersion,
                workspaces: [Workspace], dock: DockSettings = .init(), widgets: WidgetSettings = .init(),
                actions: [ConfiguredAction] = [], quickActions: [QuickAction] = [],
                dictation: DictationSettings = .init(), notch: NotchSettings = .init()) {
        self.schemaVersion = schemaVersion
        self.workspaces = workspaces
        self.dock = dock
        self.widgets = widgets
        self.actions = actions
        self.quickActions = quickActions
        self.dictation = dictation
        self.notch = notch
    }

    /// The configuration FreeDesk writes when no `config.json` exists. It names
    /// only apps that every Mac has, and only widgets that work without
    /// another program, except Agents, which says how to set it up
    /// (`WidgetCatalog`). The "+ widget" picker above the Dock opens once on
    /// such a start. The notch shows only the meetings page: the news, weather and
    /// finance pages need producers that a new install does not have.
    public static let defaults: FreeDeskConfig = {
        var c = FreeDeskConfig(
            workspaces: [
                Workspace(id: "work", name: "Work", shortcut: "cmd+opt+1", apps: ["com.apple.finder"]),
                Workspace(id: "personal", name: "Personal", shortcut: "cmd+opt+2", apps: ["com.apple.finder"]),
            ],
            widgets: WidgetSettings(clocks: [
                CityClock(city: "London", short: "LON", timeZone: "Europe/London"),
                CityClock(city: "New York", short: "NY", timeZone: "America/New_York"),
            ]),
            quickActions: [
                QuickAction(label: "Start focus", icon: "timer", action: .builtIn("focus-start")),
                QuickAction(label: "Mute microphones", icon: "mic.slash", action: .builtIn("mic-mute")),
                QuickAction(label: "Next workspace", icon: "rectangle.2.swap", action: .builtIn("switch-workspace")),
                QuickAction(label: "Dock settings", icon: "dock.rectangle", action: .builtIn("dock-settings")),
            ],
            notch: NotchSettings(pages: ["meetings"])
        )
        // FreeDesk changes where macOS saves screenshots only after the user
        // turns it on (Settings › Widgets › Screenshots).
        c.widgets.screenshots.changeMacOSSettings = false
        for id in defaultWidgets.work { c = WidgetCatalog.adding(id, to: "work", in: c) }
        for id in defaultWidgets.personal { c = WidgetCatalog.adding(id, to: "personal", in: c) }
        return c
    }()

    /// The values for the sections that an existing `config.json` does not
    /// have: the defaults from before the widget gallery (2026-12-10). A file
    /// that worked before reads the same way; only a new install gets
    /// `defaults`.
    public static let fileDefaults = FreeDeskConfig(
        workspaces: [
            Workspace(id: "work", name: "Work", shortcut: "cmd+opt+1",
                      apps: ["com.apple.finder"], widgets: ["calendar", "clocks", "focus", "workspace"]),
            Workspace(id: "personal", name: "Personal", shortcut: "cmd+opt+2",
                      apps: ["com.apple.finder"], widgets: ["calendar", "workspace"]),
        ],
        widgets: WidgetSettings(custom: [
            CustomWidget(id: "news", file: "news.widget.json", surfaces: [.notch]),
            CustomWidget(id: "weather", file: "weather.widget.json", surfaces: [.notch]),
            CustomWidget(id: "finance", file: "finance.widget.json", surfaces: [.notch]),
        ]),
        quickActions: [
            QuickAction(label: "Dictate pt", icon: "mic", action: .builtIn("dictate-pt")),
            QuickAction(label: "Dictate en", icon: "mic", action: .builtIn("dictate-en")),
            QuickAction(label: "Start focus", icon: "timer", action: .builtIn("focus-start")),
        ],
        notch: NotchSettings(pages: ["meetings", "news", "weather", "finance"])
    )

    /// The Dock widgets of a new install, per workspace, in order.
    public static let defaultWidgets = (
        work: ["calendar", "screenshots", "quick-note", "actions", "agents", "clocks", "workspace"],
        personal: ["calendar", "screenshots", "quick-note", "workspace"]
    )
}

// MARK: - Workspaces

public struct Workspace: Equatable, Sendable, Identifiable {
    /// Stable id (`a-z`, `0-9`, `-`). Saved layouts and window records refer to
    /// it, so it does not change when the name changes.
    public var id: String
    public var name: String
    /// Hotkey that switches to this workspace, for example `cmd+opt+1`.
    public var shortcut: String
    /// The Dock's items in order: apps, instances, app groups, widget
    /// tiles, folders and links (`DockItem`).
    public var items: [DockItem]

    public init(id: String, name: String, shortcut: String, items: [DockItem]) {
        self.id = id
        self.name = name
        self.shortcut = shortcut
        self.items = items
    }

    /// A workspace whose list holds the apps (a bundle id or
    /// `instance:<id>`), then the folders, the links and the widget tiles:
    /// the order in which schema version 2 showed them.
    public init(id: String, name: String, shortcut: String, apps: [String] = [], widgets: [String] = [],
                folders: [FolderEntry] = [], links: [LinkEntry] = []) {
        self.init(id: id, name: name, shortcut: shortcut,
                  items: apps.map { .app(AppRef(value: $0)) } + folders.map { .folder($0) }
                      + links.map { .link($0) } + widgets.map { .widget($0) })
    }

    /// The prefix of an app entry that names an instance rule.
    public static let instancePrefix = "instance:"
}

public struct FolderEntry: Equatable, Sendable {
    /// A folder path; `~` stands for the home folder.
    public var path: String
    public var label: String
    public init(path: String, label: String) { self.path = path; self.label = label }
}

public struct LinkEntry: Equatable, Sendable {
    public var url: String
    public var label: String
    public init(url: String, label: String) { self.url = url; self.label = label }
}

// MARK: - Dock

public struct DockSettings: Equatable, Sendable {
    public enum Displays: String, CaseIterable, Sendable {
        /// One Dock, on the display named by `display`.
        case one
        /// One Dock on every display.
        case every
    }

    public enum Visibility: String, CaseIterable, Sendable {
        /// Always shown; hidden while another app is in full screen on that display.
        case alwaysHiddenInFullScreen = "always-hidden-in-full-screen"
        /// Hidden until the pointer reaches the bottom edge of the display.
        case autoHide = "auto-hide"
    }

    public var displays: Displays
    /// Which display shows the Dock when `displays` is `one`: `built-in`,
    /// `main` (the display with the menu bar), or `uuid:<display UUID>`.
    public var display: String
    public var visibility: Visibility
    /// Move or resize other apps' windows so they end above the Dock.
    public var keepWindowsOffDock: Bool
    /// Apps that never get a Dock icon.
    public var hideApps: [HideRule]
    /// Processes of one app that get their own Dock entry (for example a
    /// browser started with a separate profile).
    public var instances: [InstanceRule]
    /// Apps whose Dock icon is replaced by a widget tile.
    public var appWidgets: [AppWidget]
    /// Short labels under app icons, by bundle id (`DockLabels`).
    public var appLabels: [AppLabel]
    /// The "+ widget" tile at the right end of each Dock, which opens the
    /// widget picker. Default on.
    public var addWidgetTile = true

    public init(displays: Displays = .one, display: String = "built-in",
                visibility: Visibility = .alwaysHiddenInFullScreen, keepWindowsOffDock: Bool = true,
                hideApps: [HideRule] = [HideRule(kind: .bundleId, value: "com.google.chrome.for.testing")],
                instances: [InstanceRule] = [], appWidgets: [AppWidget] = [], appLabels: [AppLabel] = []) {
        self.displays = displays
        self.display = display
        self.visibility = visibility
        self.keepWindowsOffDock = keepWindowsOffDock
        self.hideApps = hideApps
        self.instances = instances
        self.appWidgets = appWidgets
        self.appLabels = appLabels
    }
}

public struct HideRule: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// Exact bundle id.
        case bundleId
        /// Text contained in the app's name (case-insensitive).
        case namePattern
    }
    public var kind: Kind
    public var value: String
    public init(kind: Kind, value: String) { self.kind = kind; self.value = value }
}

public struct InstanceRule: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    /// Path to a PNG or ICNS icon; `nil` uses the app's own icon.
    public var icon: String?
    public var bundleId: String
    /// Text that one of the process's start arguments contains.
    public var argumentContains: String
    /// Program and arguments that start the instance when it is not running;
    /// empty: FreeDesk starts the app normally.
    public var startCommand: [String]

    public init(id: String, label: String, icon: String? = nil, bundleId: String,
                argumentContains: String, startCommand: [String] = []) {
        self.id = id
        self.label = label
        self.icon = icon
        self.bundleId = bundleId
        self.argumentContains = argumentContains
        self.startCommand = startCommand
    }
}

public struct AppWidget: Equatable, Sendable {
    public var bundleId: String
    public var widget: String
    public init(bundleId: String, widget: String) { self.bundleId = bundleId; self.widget = widget }
}

/// The short label under an app's Dock icon (`dock.appLabels`).
public struct AppLabel: Equatable, Sendable {
    public var bundleId: String
    public var label: String
    public init(bundleId: String, label: String) { self.bundleId = bundleId; self.label = label }
}

// MARK: - Widgets

/// Widgets that FreeDesk itself implements. File-fed widgets are listed in
/// `widgets.custom` with their own ids.
public enum BuiltInWidget: String, CaseIterable, Sendable {
    case calendar, system, clocks, focus, controls, screenshots
    case quickNote = "quick-note"
    case actions, workspace, spotify
    case aiUsage = "ai-usage"
}

public struct WidgetSettings: Equatable, Sendable {
    public var system: SystemThresholds
    public var clocks: [CityClock]
    public var calendar: CalendarSettings
    public var screenshots: ScreenshotSettings
    public var quickNote: QuickNoteSettings
    public var focus: FocusSettings
    public var spotify: SpotifySettings
    public var custom: [CustomWidget]

    public init(system: SystemThresholds = .init(), clocks: [CityClock] = [], calendar: CalendarSettings = .init(),
                screenshots: ScreenshotSettings = .init(), quickNote: QuickNoteSettings = .init(),
                focus: FocusSettings = .init(), spotify: SpotifySettings = .init(), custom: [CustomWidget] = []) {
        self.system = system
        self.clocks = clocks
        self.calendar = calendar
        self.screenshots = screenshots
        self.quickNote = quickNote
        self.focus = focus
        self.spotify = spotify
        self.custom = custom
    }

    /// Built-in widgets that are turned off with their own setting
    /// (`quickNote.enabled`). The Dock shows no tile for them, also when a
    /// workspace's `widgets` list names them.
    public var disabledWidgets: Set<String> {
        quickNote.enabled ? [] : [BuiltInWidget.quickNote.rawValue]
    }
}

/// Two thresholds: the first turns a value amber, the second red.
public struct ThresholdPair: Equatable, Sendable {
    public var amber: Int
    public var red: Int
    public init(_ amber: Int, _ red: Int) { self.amber = amber; self.red = red }
}

public struct SystemThresholds: Equatable, Sendable {
    /// CPU use in percent, averaged over 60 seconds: amber at or above the
    /// first value, red at or above the second.
    public var cpu: ThresholdPair
    /// Memory levels come from macOS's memory pressure; `macos-pressure` is
    /// the only source.
    public var memory: String
    /// Free storage in GB: amber below the first value, red below the second.
    public var storageFreeGB: ThresholdPair

    public static let memorySources = ["macos-pressure"]

    public init(cpu: ThresholdPair = .init(70, 90), memory: String = "macos-pressure",
                storageFreeGB: ThresholdPair = .init(100, 50)) {
        self.cpu = cpu
        self.memory = memory
        self.storageFreeGB = storageFreeGB
    }
}

public struct CityClock: Equatable, Sendable {
    public var city: String
    /// Up to 4 characters, shown on the tile.
    public var short: String
    /// IANA time zone id, for example `America/New_York`.
    public var timeZone: String
    public init(city: String, short: String, timeZone: String) {
        self.city = city
        self.short = short
        self.timeZone = timeZone
    }
}

public struct CalendarSettings: Equatable, Sendable {
    /// Path to a JSON object that maps calendar titles to colors (`#rrggbb`);
    /// `nil` uses each calendar's own color.
    public var colorsFile: String?
    /// Per-calendar settings by calendar title: a short name shown in place
    /// of the title, and a color that wins over the colors file. Calendars
    /// with the same short name share one legend entry.
    public var calendars: [CalendarOverride]

    public init(colorsFile: String? = nil, calendars: [CalendarOverride] = []) {
        self.colorsFile = colorsFile
        self.calendars = calendars
    }

    /// The titles of the hidden calendars (`hidden: true`): their events are
    /// not shown anywhere in FreeDesk.
    public var hiddenTitles: Set<String> { Set(calendars.filter(\.hidden).map(\.title)) }

    public func isHidden(_ title: String) -> Bool { calendars.contains { $0.title == title && $0.hidden } }

    /// Hides or shows every calendar with `title`. Hiding sets `hidden` on
    /// the title's entry, or adds an entry that holds only `hidden`. Showing
    /// removes only `hidden`, and removes the entry when it has no name and
    /// no color left and `keepEntry` is false. Use
    /// `FreeDeskConfig.setCalendarHidden`, which keeps an entry that holds
    /// keys this version does not know.
    public mutating func setHidden(_ title: String, _ hidden: Bool, keepEntry: Bool = false) {
        if hidden {
            if let i = calendars.firstIndex(where: { $0.title == title }) {
                calendars[i].hidden = true
            } else {
                calendars.append(CalendarOverride(title: title, hidden: true))
            }
        } else {
            for i in calendars.indices where calendars[i].title == title { calendars[i].hidden = false }
            if !keepEntry { calendars.removeAll { $0.title == title && $0.isEmpty } }
        }
    }

    /// The titles listed in more than one entry. The file is a JSON object
    /// keyed by title, so a title may appear only once.
    public var duplicateTitles: [String] {
        var seen = Set<String>(), out: [String] = []
        for c in calendars where !seen.insert(c.title).inserted && !out.contains(c.title) { out.append(c.title) }
        return out
    }

    /// Merges every entry whose title is already listed into the first entry
    /// with that title: a name or color the first entry lacks is taken from
    /// the later one, and the calendar is hidden when either is. Settings
    /// calls it when a title field is committed, so a title typed into a new
    /// row edits the existing entry.
    public mutating func mergeDuplicateTitles() {
        var out: [CalendarOverride] = []
        for c in calendars {
            if let i = out.firstIndex(where: { $0.title == c.title }) {
                if out[i].name == nil { out[i].name = c.name }
                if out[i].color == nil { out[i].color = c.color }
                out[i].hidden = out[i].hidden || c.hidden
            } else {
                out.append(c)
            }
        }
        calendars = out
    }

    /// One row of the "Calendars shown" list in Settings.
    public struct VisibilityRow: Equatable, Sendable {
        public var title: String
        /// The configured short name, if any.
        public var name: String?
        public var hidden: Bool
        /// False for a hidden title that macOS does not report now (kept in
        /// the list so it can be shown again).
        public var reported: Bool
    }

    /// The rows for the calendars macOS reports (`reported`), and for hidden
    /// titles it does not report, sorted by title.
    public func visibilityRows(reported: Set<String>) -> [VisibilityRow] {
        let titles = reported.union(hiddenTitles).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return titles.map { t in
            let entry = calendars.first { $0.title == t }
            let name = entry?.name?.trimmingCharacters(in: .whitespaces)
            return VisibilityRow(title: t, name: (name?.isEmpty ?? true) ? nil : name, hidden: isHidden(t),
                                 reported: reported.contains(t))
        }
    }
}

/// `widgets.calendar.calendars["<calendar title>"]`.
public struct CalendarOverride: Equatable, Sendable {
    public var title: String
    public var name: String?
    /// `#rrggbb`.
    public var color: String?
    /// The calendar's events are not shown anywhere in FreeDesk (the tile,
    /// the panel, the notch, the urgency and the flash). Settings › Widgets ›
    /// Calendar lists every calendar and shows it again.
    public var hidden: Bool

    public static let maxNameLength = 20

    public init(title: String, name: String? = nil, color: String? = nil, hidden: Bool = false) {
        self.title = title
        self.name = name
        self.color = color
        self.hidden = hidden
    }

    /// No name, no color and not hidden: the entry changes nothing.
    public var isEmpty: Bool { name == nil && color == nil && !hidden }
}

/// Removes the events of hidden calendars. The one place where FreeDesk
/// filters them (`CalendarService`), so the tile, the panel, the notch, the
/// next-meeting choice, the urgency and the flash never see them.
public enum CalendarVisibility {
    public static func visible(_ events: [CalendarEvent], hidden: Set<String>) -> [CalendarEvent] {
        hidden.isEmpty ? events : events.filter { !hidden.contains($0.calendar) }
    }

    /// Whether the next meeting must be searched for after the shared window:
    /// the window has no timed meeting of a shown calendar that has not
    /// ended at `now` (a hidden meeting does not count).
    public static func needsSearchAfterWindow(_ windowEvents: [CalendarEvent], hidden: Set<String>, now: Date) -> Bool {
        CalendarTileModel.nextMeeting(visible(windowEvents, hidden: hidden), now: now) == nil
    }

    /// The next timed meeting of a shown calendar that has not ended at
    /// `now`: the first one in the shared window (`windowEvents`, from `now`
    /// to the window's end), else the one found after the window. This
    /// reaches past the tile's 14-day slice, so a shown meeting 15 days
    /// away is found when every nearer meeting is hidden.
    public static func nextMeeting(windowEvents: [CalendarEvent], afterWindow: CalendarEvent?, hidden: Set<String>,
                                   now: Date) -> CalendarEvent? {
        if let e = CalendarTileModel.nextMeeting(visible(windowEvents, hidden: hidden), now: now) { return e }
        guard let a = afterWindow, !hidden.contains(a.calendar) else { return nil }
        return a
    }
}

extension FreeDeskConfig {
    /// Whether `config.json` holds keys this version does not know in the
    /// entry `widgets.calendar.calendars.<title>` (kept in `unknownKeys` and
    /// written back only while the entry exists).
    public func calendarEntryHasUnknownKeys(_ title: String) -> Bool {
        let container: [UnknownKeys.Step] = [.key("widgets"), .key("calendar"), .key("calendars"), .key(title)]
        return unknownKeys.entries.contains { $0.container == container }
    }

    /// Hides or shows the calendars with `title` (Settings' Show switch).
    /// Showing removes only `hidden`; the entry stays when it holds a name,
    /// a color or a key this version does not know.
    public mutating func setCalendarHidden(_ title: String, _ hidden: Bool) {
        widgets.calendar.setHidden(title, hidden, keepEntry: calendarEntryHasUnknownKeys(title))
    }
}

public struct ScreenshotSettings: Equatable, Sendable {
    /// The folder FreeDesk watches; made when missing.
    public var folder: String
    /// Each new screenshot in the folder is copied to the clipboard.
    public var copyToClipboard: Bool
    /// How many recent screenshots the panel shows.
    public var keep: Int
    /// macOS saves screenshots to `folder` and shows no floating preview
    /// (`com.apple.screencapture`, see `ScreenCaptureSettings`). Turning it
    /// off restores the macOS settings saved before FreeDesk changed them.
    public var changeMacOSSettings: Bool
    public init(folder: String = "~/Pictures/Screenshots", copyToClipboard: Bool = true, keep: Int = 9,
                changeMacOSSettings: Bool = true) {
        self.folder = folder
        self.copyToClipboard = copyToClipboard
        self.keep = keep
        self.changeMacOSSettings = changeMacOSSettings
    }
}

public struct QuickNoteSettings: Equatable, Sendable {
    public var enabled: Bool
    public init(enabled: Bool = true) { self.enabled = enabled }
}

public struct SpotifySettings: Equatable, Sendable {
    /// "Lyrics on the Dock tile": the Spotify tile shows the line sung now
    /// and the next line (`docs/spotify.md`). The panel shows lyrics
    /// whatever this says.
    public var showLyrics: Bool
    public init(showLyrics: Bool = false) { self.showLyrics = showLyrics }
}

/// Focus timer lengths in minutes; a long break follows every `longEvery`-th
/// focus phase.
public struct FocusSettings: Equatable, Sendable {
    public var focus: Int
    public var short: Int
    public var long: Int
    public var longEvery: Int
    public init(focus: Int = 25, short: Int = 5, long: Int = 15, longEvery: Int = 4) {
        self.focus = focus
        self.short = short
        self.long = long
        self.longEvery = longEvery
    }
}

/// A widget fed by a file that a local program writes in the FreeDesk widget
/// format (`<file>` in the `widgets` folder).
public struct CustomWidget: Equatable, Sendable, Identifiable {
    public enum Surface: String, CaseIterable, Sendable {
        case dock, notch
    }
    public var id: String
    public var file: String
    public var surfaces: [Surface]
    /// Hide a dismissed item until the producer reports a newer `changedAt`.
    public var dismissUntilChanged: Bool
    /// The color of each row tag (`tag` on a list item), in the order of
    /// `tagColors` in `config.json`. A tag without a color is drawn in the
    /// muted text color.
    public var tagColors: [TagColor]
    /// Who writes the widget file (`docs/needs-me.md`).
    public var source: Source
    /// The date groups of a task list (`docs/needs-me.md`). Used only for a
    /// file with `groupBy: "schedule"`.
    public var dateGroups: DateGroupSettings

    public enum Source: String, CaseIterable, Sendable {
        /// A program outside FreeDesk (a producer) writes the file; FreeDesk
        /// only reads it. The default.
        case file
        /// FreeDesk keeps the list itself in `<id>.list.json` in the support
        /// folder, writes the widget file from it, and answers the list's
        /// buttons (add, edit, done) itself.
        case localList = "local-list"
    }

    public init(id: String, file: String, surfaces: [Surface] = [.dock], dismissUntilChanged: Bool = false,
                tagColors: [TagColor] = [], source: Source = .file, dateGroups: DateGroupSettings = .init()) {
        self.id = id
        self.file = file
        self.surfaces = surfaces
        self.dismissUntilChanged = dismissUntilChanged
        self.tagColors = tagColors
        self.source = source
        self.dateGroups = dateGroups
    }

    /// The configured color of `tag`, or `nil` when it has none or the
    /// value is not a color.
    public func color(ofTag tag: String) -> HexColor? {
        tagColors.first { $0.tag == tag }.flatMap { HexColor(hex: $0.color) }
    }
}

/// One entry of a custom widget's `tagColors`: a row tag and its color.
public struct TagColor: Equatable, Sendable {
    public var tag: String
    /// `#rrggbb`.
    public var color: String
    public init(tag: String, color: String) {
        self.tag = tag
        self.color = color
    }

    /// Colors offered for a new tag, in order. They are readable on the
    /// dark panel and leave out amber and red, which mean warn and bad.
    public static let palette = ["#62dcff", "#73e9ac", "#c794ff", "#89aaff", "#ff91bf", "#7dd9cc"]

    /// The first palette color that `used` does not have; when every one is
    /// used, the palette starts again.
    public static func nextColor(used: [TagColor]) -> String {
        let taken = Set(used.compactMap { HexColor(hex: $0.color)?.hex })
        return palette.first { !taken.contains($0) } ?? palette[used.count % palette.count]
    }
}

// MARK: - Actions

/// A command that a widget item's button runs. `{itemId}` and `{itemVersion}`
/// in an argument are replaced by the item's values; `{field:<key>}` by the
/// value of that field of the button's inline editor (an empty string for an
/// empty field).
public struct ConfiguredAction: Equatable, Sendable, Identifiable {
    public var id: String
    public var command: [String]
    public init(id: String, command: [String]) { self.id = id; self.command = command }

    public static let placeholders = ["{itemId}", "{itemVersion}"]
    static let fieldPrefix = "{field:"

    /// True for `{itemId}`, `{itemVersion}` and `{field:<valid key>}`.
    public static func isPlaceholder(_ token: String) -> Bool {
        placeholders.contains(token) || fieldKey(token) != nil
    }

    /// The key of a `{field:<key>}` token; `nil` for any other token.
    public static func fieldKey(_ token: String) -> String? {
        guard token.hasPrefix(fieldPrefix), token.hasSuffix("}") else { return nil }
        let key = String(token.dropFirst(fieldPrefix.count).dropLast())
        return ItemEditor.isValidKey(key) ? key : nil
    }

    /// The `{…}` tokens in an argument.
    public static func tokens(in s: String) -> [String] {
        var out: [String] = []
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            out.append(String(rest[open...close]))
            rest = rest[rest.index(after: close)...]
        }
        return out
    }
}

public struct QuickAction: Hashable, Sendable {
    public enum Action: Hashable, Sendable {
        /// An action FreeDesk implements (`BuiltInQuickAction`).
        case builtIn(String)
        /// A program and its arguments.
        case command([String])
        /// One shell command line, run with `/bin/sh -c`.
        case shell(String)
        /// The name of an Apple Shortcuts shortcut.
        case shortcut(String)

        public var kind: Kind {
            switch self {
            case .builtIn: return .builtIn
            case .command: return .command
            case .shell: return .shell
            case .shortcut: return .shortcut
            }
        }

        public enum Kind: String, CaseIterable, Sendable {
            case builtIn, command, shell, shortcut
        }
    }

    public var label: String
    /// SF Symbols name, for example `mic`.
    public var icon: String
    public var action: Action
    /// The workspace id for the built-in action `switch-workspace`. `nil`:
    /// the button switches to the next workspace in the configured order.
    /// Not allowed with any other action.
    public var workspace: String?
    /// Time limit in seconds for a program, a shell command line or a
    /// shortcut (`QuickActionTiming.timeoutRange`). `nil`:
    /// `QuickActionTiming.defaultTimeout`. Not allowed with a built-in
    /// action.
    public var timeout: Int?

    public init(label: String, icon: String, action: Action, workspace: String? = nil, timeout: Int? = nil) {
        self.label = label
        self.icon = icon
        self.action = action
        self.workspace = workspace
        self.timeout = timeout
    }
}

public enum BuiltInQuickAction: String, CaseIterable, Sendable {
    /// Starts a Portuguese recording, or stops the recording that runs (the
    /// same as the Portuguese dictation key).
    case dictatePt = "dictate-pt"
    /// The same for English.
    case dictateEn = "dictate-en"
    /// Starts the focus timer's current phase (W4).
    case focusStart = "focus-start"
    /// Mutes every microphone, or unmutes them when they are muted (W8).
    case micMute = "mic-mute"
    /// Switches to `QuickAction.workspace`, or to the next workspace.
    case switchWorkspace = "switch-workspace"
    /// Saves the window layout of the active workspace (P5).
    case saveLayout = "save-layout"
    /// Opens Settings on the Dock tab.
    case dockSettings = "dock-settings"

    /// The name Settings shows for the action.
    public var name: String {
        switch self {
        case .dictatePt: return "Dictate in Portuguese"
        case .dictateEn: return "Dictate in English"
        case .focusStart: return "Start the focus timer"
        case .micMute: return "Mute microphones"
        case .switchWorkspace: return "Switch workspace"
        case .saveLayout: return "Save window layout"
        case .dockSettings: return "Dock settings"
        }
    }

    /// What the action does, in one line.
    public var summary: String {
        switch self {
        case .dictatePt: return "Starts a Portuguese recording, or stops the recording that runs, as the Portuguese dictation key does."
        case .dictateEn: return "Starts an English recording, or stops the recording that runs, as the English dictation key does."
        case .focusStart: return "Starts the focus timer's current phase."
        case .micMute: return "Mutes every microphone, or unmutes them when they are muted."
        case .switchWorkspace: return "Switches to the chosen workspace, or to the next one in the order of Settings › Workspaces."
        case .saveLayout: return "Saves the window layout of the active workspace."
        case .dockSettings: return "Opens Settings on the Dock tab."
        }
    }
}

/// Time limits of quick actions that run a program.
public enum QuickActionTiming {
    /// The time limit of the P2 `CommandRunner` for configured commands.
    public static let defaultTimeout = 30
    public static let timeoutRange = 1...600
}

// MARK: - Dictation and notch

public struct DictationSettings: Equatable, Sendable {
    /// Hotkey that starts and stops a Portuguese recording.
    public var pt: String
    /// Hotkey that starts and stops an English recording.
    public var en: String
    /// Program (and arguments) that records and transcribes. FreeDesk adds
    /// `start`, then `stop <lang>`. Empty: dictation is off.
    public var command: [String]

    public init(pt: String = "opt+space", en: String = "opt+shift+space", command: [String] = []) {
        self.pt = pt
        self.en = en
        self.command = command
    }
}

public struct NotchSettings: Equatable, Sendable {
    /// Pages that FreeDesk draws itself. Every other page is the id of a
    /// `widgets.custom` entry whose surfaces include `notch`.
    public static let builtInPages = ["meetings"]
    /// False: FreeDesk draws no notch bar and no notch panel. The pages
    /// stay in the file, so turning it on again restores them.
    public var enabled: Bool
    /// Pages of the expanded notch panel, in order.
    public var pages: [String]
    public init(enabled: Bool = true, pages: [String] = NotchSettings.builtInPages) {
        self.enabled = enabled
        self.pages = pages
    }

    /// The pages the configuration can list: the built-in pages and the
    /// custom widgets shown in the notch.
    public static func availablePages(_ widgets: WidgetSettings) -> [String] {
        builtInPages + widgets.custom.filter { $0.surfaces.contains(.notch) }.map(\.id)
    }
}
