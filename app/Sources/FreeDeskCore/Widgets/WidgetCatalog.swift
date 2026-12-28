import Foundation

/// The widgets that Settings › Widget gallery offers: each one's name, what
/// it does, what it needs, a sample of its tile, and the entries a file-fed
/// widget needs in `config.json`. Adding a widget to a workspace through the
/// gallery (`adding`) also adds those entries when they are missing; it never
/// changes an entry that exists, so a widget set up by hand (for example a
/// needs-me list fed by its own producer) stays as it is.
public struct WidgetCatalogEntry: Equatable, Sendable, Identifiable {
    public enum Sample: Equatable, Sendable {
        case aiUsage
        /// A small label above a value, as most tiles.
        case text(label: String, value: String)
        /// An SF Symbols icon above a short label (a square tile).
        case icon(symbol: String, label: String)
    }

    public var id: String
    public var name: String
    public var summary: String
    /// What the widget needs, in plain words; `nil`: nothing.
    public var needs: String?
    /// True when the widget needs a program to be installed first (it
    /// shows a setup message until then).
    public var needsSetup: Bool
    public var sample: Sample
    /// For a file-fed widget: its `widgets.custom` entry and the actions
    /// its buttons name.
    public var customWidget: CustomWidget?
    public var actions: [ConfiguredAction]
    /// What the tile and the panel say while the widget file does not
    /// exist (a producer that is not installed yet).
    public var whenMissing: (tile: String, title: String, detail: String)? = nil

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

public enum WidgetCatalog {
    public static let agentsSetup = """
        This widget lists the coding-agent sessions in Orca (orca.dev) that wait for you. It needs Orca and the \
        agents producer. 1. Install Orca from orca.dev and open it once. 2. In the FreeDesk folder, run \
        producers/agents/install.sh (it needs Node.js 18 or later). The list appears within 10 seconds. \
        Details: producers/agents/README.md.
        """

    public static let entries: [WidgetCatalogEntry] = [
        WidgetCatalogEntry(id: BuiltInWidget.aiUsage.rawValue, name: "AI usage",
                           summary: "Weekly percentage remaining for Claude Code and Codex. Click for reset times.",
                           needs: "Local quota producers (see docs/ai-usage.md)", needsSetup: true,
                           sample: .aiUsage, customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.calendar.rawValue, name: "Calendar",
                           summary: "The next meeting on the tile; a month and the day's meetings in the panel. Reads every calendar of the Calendar app.",
                           needs: "Calendars permission (macOS asks at the first use)", needsSetup: false,
                           sample: .text(label: "TEAM · 13:00 · IN 57M", value: "Weekly planning"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.screenshots.rawValue, name: "Screenshots",
                           summary: "The last screenshots: drag one into any app, copy it, or open it. Can set the folder where macOS saves screenshots.",
                           needs: nil, needsSetup: false,
                           sample: .icon(symbol: "photo.on.rectangle", label: "2 today"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.quickNote.rawValue, name: "Quick note",
                           summary: "Type a note and add it to a queue; another program can sort the queue later. A note can be removed from the panel.",
                           needs: nil, needsSetup: false,
                           sample: .icon(symbol: "note.text", label: "1 queued"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: "needs-me", name: "Needs me",
                           summary: "Your list of things to do, with a do-on day, a deadline, a tag and a description. Add, edit and mark done in the panel.",
                           needs: nil, needsSetup: false,
                           sample: .text(label: "NEEDS ME · 4", value: "Renew passport · tomorrow"),
                           customWidget: CustomWidget(id: "needs-me", file: "needs-me.widget.json", surfaces: [.dock], source: .localList),
                           actions: []),
        WidgetCatalogEntry(id: "agents", name: "Agents",
                           summary: "Coding-agent sessions in Orca that wait for you: finished, unread, or asking for approval. A click opens the session; Clear marks it read.",
                           needs: "Orca (orca.dev) and the agents producer (producers/agents/install.sh)", needsSetup: true,
                           sample: .text(label: "AGENTS", value: "2 waiting"),
                           customWidget: CustomWidget(id: "agents", file: "agents.widget.json", surfaces: [.dock], dismissUntilChanged: true),
                           actions: [
                               ConfiguredAction(id: "agents.clear", command: ["freedesk-agents", "clear", "{itemId}", "{itemVersion}"]),
                               ConfiguredAction(id: "agents.open", command: ["freedesk-agents", "open", "{itemId}"]),
                           ],
                           whenMissing: (tile: "set up", title: "Agents needs Orca and its producer", detail: agentsSetup)),
        WidgetCatalogEntry(id: BuiltInWidget.actions.rawValue, name: "Quick actions",
                           summary: "Buttons for things you do often: microphone mute, the focus timer, Dock settings, a program, a shell command or a Shortcuts shortcut.",
                           needs: nil, needsSetup: false,
                           sample: .icon(symbol: "bolt", label: "actions"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.clocks.rawValue, name: "Clocks",
                           summary: "The time in other cities. The cities are set in Settings › Widgets › Clocks.",
                           needs: nil, needsSetup: false,
                           sample: .text(label: "NY 10:02", value: "CA 07:02"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.focus.rawValue, name: "Focus timer",
                           summary: "A 25 / 5 / 15 minute focus cycle with a notice at the end of each phase.",
                           needs: "Notifications permission for the notice (macOS asks at the first use)", needsSetup: false,
                           sample: .text(label: "FOCUS", value: "25:00"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.system.rawValue, name: "System status",
                           summary: "CPU, memory pressure and free storage, amber and red at the limits in Settings › Widgets.",
                           needs: nil, needsSetup: false,
                           sample: .text(label: "CPU", value: "36%"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.controls.rawValue, name: "Controls",
                           summary: "Mute microphones and choose the sound output device.",
                           needs: nil, needsSetup: false,
                           sample: .text(label: "MIC · OUTPUT", value: "On · Speakers"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.workspace.rawValue, name: "Workspaces",
                           summary: "The active workspace; a click switches to another one.",
                           needs: nil, needsSetup: false,
                           sample: .text(label: "SPACE", value: "Work"), customWidget: nil, actions: []),
        WidgetCatalogEntry(id: BuiltInWidget.spotify.rawValue, name: "Spotify",
                           summary: "The track that plays, the player buttons and the lyrics. It can also replace Spotify's app icon.",
                           needs: "The Spotify app and the Automation permission (macOS asks at the first use)", needsSetup: false,
                           sample: .text(label: "SPOTIFY", value: "▶ Track · Artist"), customWidget: nil, actions: []),
    ]

    public static func entry(_ id: String) -> WidgetCatalogEntry? { entries.first { $0.id == id } }

    /// The same ordered, unique catalog backs every Dock picker. Custom
    /// file widgets only belong here if their author enabled the Dock.
    public static func dockEntries(in config: FreeDeskConfig) -> [WidgetCatalogEntry] {
        var result = entries
        var seen = Set(entries.map(\.id))
        for widget in config.widgets.custom where widget.surfaces.contains(.dock) && seen.insert(widget.id).inserted {
            result.append(WidgetCatalogEntry(id: widget.id, name: widget.id,
                summary: "Custom Dock widget", needs: widget.file, needsSetup: false,
                sample: .icon(symbol: "square.grid.2x2", label: widget.id),
                customWidget: widget, actions: []))
        }
        return result
    }

    public static func settingShown(_ shown: Bool, id: String, in workspace: String,
                                    config: FreeDeskConfig) -> FreeDeskConfig {
        shown ? adding(id, to: workspace, in: config) : removing(id, from: workspace, in: config)
    }

    // MARK: Notch pages

    public static let weatherSetup = """
        1. Write ~/Library/Application Support/FreeDesk/weather-config.json with your place, for example \
        { "latitude": 52.52, "longitude": 13.41, "place": "Berlin" }. 2. In the FreeDesk folder, run \
        producers/weather/install.sh (it builds the producer with Swift and starts it; it reads Open-Meteo every \
        20 minutes, no account needed). The page appears in the notch when the first forecast is written.
        """

    /// The pages the gallery offers for the notch panel. Each one is a
    /// file-fed widget with the `notch` surface; the page shows once its
    /// producer has written the file.
    public static let notchPages: [WidgetCatalogEntry] = [
        WidgetCatalogEntry(id: "weather", name: "Weather",
                           summary: "The weather now, today's high and low, and the next hours, as a page of the notch panel.",
                           needs: "the weather producer in producers/weather and your place", needsSetup: true,
                           sample: .text(label: "BERLIN · 14°", value: "partly cloudy · 9° / 16°"),
                           customWidget: CustomWidget(id: "weather", file: "weather.widget.json", surfaces: [.notch]),
                           actions: [],
                           whenMissing: (tile: "set up", title: "Weather needs its producer", detail: weatherSetup)),
    ]

    public static func notchPage(_ id: String) -> WidgetCatalogEntry? { notchPages.first { $0.id == id } }

    public enum NotchPageState: Equatable, Sendable {
        /// Not in `notch.pages`.
        case notListed
        /// In `notch.pages`, but the notch is off (`notch.enabled` false).
        case listedNotchOff
        /// In `notch.pages` and the notch is on.
        case shown
    }

    public static func notchPageState(_ id: String, config c: FreeDeskConfig) -> NotchPageState {
        guard c.notch.pages.contains(id) else { return .notListed }
        return c.notch.enabled ? .shown : .listedNotchOff
    }

    /// True only when the page is listed and the notch is on.
    public static func isNotchPage(_ id: String, config c: FreeDeskConfig) -> Bool {
        notchPageState(id, config: c) == .shown
    }

    /// The configuration with page `id` at the end of `notch.pages`; its
    /// `widgets.custom` entry is added when missing, and an existing entry
    /// gets the `notch` surface. Nothing else of an existing entry changes.
    /// `turningNotchOn` also sets `notch.enabled`.
    public static func addingNotchPage(_ id: String, in config: FreeDeskConfig, turningNotchOn: Bool = false) -> FreeDeskConfig {
        var c = config
        if turningNotchOn { c.notch.enabled = true }
        guard let e = notchPage(id), let cw = e.customWidget else { return c }
        if let i = c.widgets.custom.firstIndex(where: { $0.id == cw.id }) {
            if !c.widgets.custom[i].surfaces.contains(.notch) { c.widgets.custom[i].surfaces.append(.notch) }
        } else {
            c.widgets.custom.append(cw)
        }
        if !c.notch.pages.contains(id) { c.notch.pages.append(id) }
        return c
    }

    /// The configuration without page `id` in `notch.pages`; the
    /// `widgets.custom` entry stays.
    public static func removingNotchPage(_ id: String, in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        c.notch.pages.removeAll { $0 == id }
        return c
    }

    /// True when workspace `workspaceId` shows widget `id`.
    /// Listed in the workspace and shown in the Dock: a quick note turned
    /// off (`widgets.quickNote.enabled`) and a file-fed widget whose entry
    /// has no `dock` surface are listed but not shown.
    public static func isShown(_ id: String, in workspaceId: String, config c: FreeDeskConfig) -> Bool {
        guard c.workspaces.first(where: { $0.id == workspaceId })?.widgetIds.contains(id) == true else { return false }
        if id == BuiltInWidget.quickNote.rawValue { return c.widgets.quickNote.enabled }
        if let cw = c.widgets.custom.first(where: { $0.id == id }) { return cw.surfaces.contains(.dock) }
        return true
    }

    /// The configuration with widget `id` at the end of workspace
    /// `workspaceId`, and the widget's `widgets.custom` entry and actions
    /// added when they are missing.
    public static func adding(_ id: String, to workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        guard let w = c.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return c }
        if let e = entry(id) {
            if let cw = e.customWidget {
                if let i = c.widgets.custom.firstIndex(where: { $0.id == cw.id }) {
                    // An existing entry keeps its file and settings; it only
                    // gets the dock surface it needs to show in a Dock.
                    if !c.widgets.custom[i].surfaces.contains(.dock) { c.widgets.custom[i].surfaces.append(.dock) }
                } else {
                    c.widgets.custom.append(cw)
                }
            }
            for a in e.actions where !c.actions.contains(where: { $0.id == a.id }) { c.actions.append(a) }
        }
        if id == BuiltInWidget.quickNote.rawValue { c.widgets.quickNote.enabled = true }
        if !c.workspaces[w].widgetIds.contains(id) { c.workspaces[w].items.append(.widget(id)) }
        return c
    }

    /// The configuration without widget `id` in workspace `workspaceId`.
    /// The widget's `widgets.custom` entry and actions stay, so adding it
    /// again shows the same data.
    public static func removing(_ id: String, from workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        guard let w = c.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return c }
        c.workspaces[w].removeWidget(id)
        return c
    }
}
