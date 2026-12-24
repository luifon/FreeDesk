import Foundation

/// One widget file in the FreeDesk widget format (`freedesk.widget/1`).
///
/// A local program (a "producer") writes the file to
/// `~/Library/Application Support/FreeDesk/widgets/<id>.widget.json` with a
/// temporary file and a rename. FreeDesk reads it, checks it with
/// `WidgetDecoder`, and shows its tile in the Dock and its panel above the
/// tile or in the notch. The format is documented in `docs/widgets.md`.
public struct WidgetDocument: Equatable, Sendable {
    /// The major and minor version of the format the file declares.
    public var version: WidgetFormatVersion
    /// The widget id; it must be the id of the `widgets.custom` entry that
    /// names the file.
    public var id: String
    /// Shown in the panel header (in capitals) and as the tile label when the
    /// tile has none.
    public var title: String
    /// When the producer made the data.
    public var asOf: Date?
    /// Seconds after `asOf` when the data counts as old; the tile then shows
    /// its age.
    public var staleAfter: Int?
    public var tile: WidgetTile?
    public var panel: WidgetPanel?

    public init(version: WidgetFormatVersion = .current, id: String, title: String, asOf: Date? = nil,
                staleAfter: Int? = nil, tile: WidgetTile? = nil, panel: WidgetPanel? = nil) {
        self.version = version
        self.id = id
        self.title = title
        self.asOf = asOf
        self.staleAfter = staleAfter
        self.tile = tile
        self.panel = panel
    }
}

/// `freedesk.widget/<major>` or `freedesk.widget/<major>.<minor>`. A new minor
/// version only adds optional keys, so FreeDesk reads every minor version of
/// the major versions it knows. A new major version can change the meaning of
/// existing keys, so FreeDesk rejects it.
public struct WidgetFormatVersion: Equatable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int

    public static let prefix = "freedesk.widget/"
    public static let current = WidgetFormatVersion(major: 1, minor: 2)
    /// The major versions this FreeDesk reads.
    public static let supportedMajors = [1]

    public init(major: Int, minor: Int) {
        self.major = major
        self.minor = minor
    }

    /// Parses the `format` value; `nil` when it does not have the shape above.
    public init?(formatString s: String) {
        guard s.hasPrefix(Self.prefix) else { return nil }
        let parts = s.dropFirst(Self.prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              let major = Int(parts[0]), major >= 1, String(major) == parts[0] else { return nil }
        var minor = 0
        if parts.count == 2 {
            guard let m = Int(parts[1]), m >= 0, String(m) == parts[1] else { return nil }
            minor = m
        }
        self.init(major: major, minor: minor)
    }

    public var description: String {
        minor == 0 ? "\(Self.prefix)\(major)" : "\(Self.prefix)\(major).\(minor)"
    }
}

/// The state a value shows. FreeDesk draws `ok` in blue, `warn` in amber and
/// `bad` in red; a value without a level is drawn in the normal text color.
public enum WidgetLevel: String, CaseIterable, Equatable, Sendable {
    case ok, warn, bad
}

// MARK: - Tile

/// What a widget shows in the Dock.
public enum WidgetTile: Equatable, Sendable {
    /// A small label above one line of text.
    case text(label: String?, value: String, level: WidgetLevel?)
    /// Up to three small cells, each with a value and a level.
    case metrics([WidgetMetric])
    /// A glyph (an SF Symbols name or up to 4 characters) above a short label.
    case icon(glyph: String, label: String?, level: WidgetLevel?)
    /// The most pressing item of a list: a small label (for example the
    /// widget name and a count) above the item's title and a short detail
    /// (for example when it is due). The title is shortened first, so the
    /// detail stays readable. The level tints the whole tile.
    case item(label: String?, title: String, detail: String?, level: WidgetLevel?)
    /// A kind this FreeDesk does not know (from a newer minor version). The
    /// tile then shows the widget title.
    case unsupported(kind: String)

    public static let kinds = ["text", "metrics", "icon", "item"]
    public static let maxMetrics = 3
}

public struct WidgetMetric: Equatable, Sendable {
    public var label: String?
    public var value: String
    public var level: WidgetLevel?
    public init(label: String? = nil, value: String, level: WidgetLevel? = nil) {
        self.label = label
        self.value = value
        self.level = level
    }
}

// MARK: - Panel

/// What a widget shows when its tile is clicked (above the Dock) or as a page
/// of the notch.
public enum WidgetPanel: Equatable, Sendable {
    case list(ListPanel)
    case rankedList(RankedListPanel)
    case summary(SummaryPanel)
    case forecast(ForecastPanel)
    /// A kind this FreeDesk does not know (from a newer minor version).
    case unsupported(kind: String)

    public static let kinds = ["list", "ranked-list", "summary", "forecast"]

    public var kindName: String {
        switch self {
        case .list: return "list"
        case .rankedList: return "ranked-list"
        case .summary: return "summary"
        case .forecast: return "forecast"
        case .unsupported(let kind): return kind
        }
    }

    /// Text on the right side of the panel header.
    public var header: String? {
        switch self {
        case .list(let p): return p.header
        case .rankedList(let p): return p.header
        case .summary(let p): return p.header
        case .forecast(let p): return p.header
        case .unsupported: return nil
        }
    }
}

/// A button on an item. `id` is `outbox`, `dismiss`, or the id of an entry in
/// the `actions` section of `config.json`. A widget file can only name an
/// action; it can never give a command.
public struct WidgetItemAction: Equatable, Sendable {
    public var id: String
    public var label: String
    /// Hide the item until it changes (only for widgets with
    /// `dismissUntilChanged` in their configuration) before the action runs.
    public var dismiss: Bool
    /// An inline editor (version 1.3). A click on the button opens it inside
    /// the item's card; Save runs the action with the edited values.
    public var edit: ItemEditor?
    public init(id: String, label: String, dismiss: Bool = false, edit: ItemEditor? = nil) {
        self.id = id
        self.label = label
        self.dismiss = dismiss
        self.edit = edit
    }

    /// Appends a record to the widget's outbox file.
    public static let outboxId = "outbox"
    /// Only hides the item until it changes.
    public static let dismissId = "dismiss"
    public static let reservedIds = [outboxId, dismissId]
    public static let maxPerItem = 4
}

public struct WidgetBadge: Equatable, Sendable {
    public var text: String
    public var level: WidgetLevel?
    public init(text: String, level: WidgetLevel? = nil) {
        self.text = text
        self.level = level
    }
}

/// `list`: groups of items; each item can have a badge, a click target (a
/// URL or a configured action), and buttons.
public struct ListPanel: Equatable, Sendable {
    public var header: String?
    /// Shown when no item is listed (after dismissed items are hidden).
    public var empty: String?
    public var groups: [Group]
    /// A short text below the list.
    public var note: String?
    /// Show a row of filter tags above the list: one per distinct item
    /// `tag`. A click on a tag shows only its items; a second click shows
    /// every item again.
    public var tagFilter: Bool
    /// How the items are drawn (version 1.2).
    public var style: Style
    /// The text an expanded card shows when its item has no `body`
    /// (cards style).
    public var bodyEmpty: String?

    /// The text an expanded card shows for an item without a body when the
    /// file sets no `bodyEmpty`.
    public static let defaultBodyEmpty = "No description"

    public enum Style: String, Equatable, Sendable, CaseIterable {
        /// Compact rows: tag column, title (at most two lines), meta line,
        /// badge and buttons at the right. A click on a row opens it.
        case rows
        /// One full-width card per item: the whole title wrapped, then a
        /// line with the tag, the meta text, the badge and the buttons. A
        /// click on a card shows or hides its `body` below that line.
        case cards
    }

    public struct Group: Equatable, Sendable {
        /// The stable name of a group that FreeDesk made (`DateGroupPlan`);
        /// `nil` for a group of the file.
        public var id: String?
        public var title: String?
        /// Shown after the title: the days the group holds.
        public var detail: String?
        public var items: [Item]
        public init(id: String? = nil, title: String? = nil, detail: String? = nil, items: [Item]) {
            self.id = id
            self.title = title
            self.detail = detail
            self.items = items
        }

        /// The name under which a folded group is remembered; `nil` without
        /// a heading. The title of a date group changes with its settings,
        /// its id does not.
        public var key: String? { id ?? title.map(Self.fileKey) }
        static func fileKey(_ title: String) -> String { "file:\(title)" }
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public var id: String
        /// Passed to a configured action as `{itemVersion}`.
        public var version: String?
        /// When the item last changed; a dismissal hides the item until this
        /// time is later than the dismissal.
        public var changedAt: Date?
        public var title: String
        public var meta: String?
        public var badge: WidgetBadge?
        /// A click on the row opens this URL.
        public var openURL: URL?
        /// A click on the row runs this action id from `config.json` (the
        /// same lookup as a button). Set only when `openURL` is nil.
        public var openAction: String?
        public var actions: [WidgetItemAction]
        /// A short category name shown at the start of the row, in the color
        /// that `tagColors` of the widget's `config.json` entry gives it.
        /// The panel's tag filter selects items by this value.
        public var tag: String?
        /// A longer text (version 1.2), for example a description. The cards
        /// style shows it when the card is expanded; line breaks are kept.
        public var body: String?
        /// The task's dates and state (version 1.5), for a panel that
        /// FreeDesk groups by date.
        public var schedule: ItemSchedule?

        public init(id: String, version: String? = nil, changedAt: Date? = nil, title: String, meta: String? = nil,
                    badge: WidgetBadge? = nil, openURL: URL? = nil, openAction: String? = nil,
                    actions: [WidgetItemAction] = [], tag: String? = nil, body: String? = nil,
                    schedule: ItemSchedule? = nil) {
            self.id = id
            self.version = version
            self.changedAt = changedAt
            self.title = title
            self.meta = meta
            self.badge = badge
            self.openURL = openURL
            self.openAction = openURL == nil ? openAction : nil
            self.actions = actions
            self.tag = tag
            self.body = body
            self.schedule = schedule
        }

        /// True when a click on the row or card opens something.
        public var hasOpenTarget: Bool { openURL != nil || openAction != nil }

        /// The button-like action a row click runs, when the item has an
        /// open action. Its label is shown while the command runs.
        public var openActionButton: WidgetItemAction? {
            openAction.map { WidgetItemAction(id: $0, label: "Open", dismiss: false) }
        }
    }

    /// Buttons above the list that belong to no item (version 1.4), for
    /// example "+ Add". They run with an empty `{itemId}`.
    public var actions: [WidgetItemAction]
    public static let maxPanelActions = 3
    /// `groupBy: "schedule"` (version 1.5): FreeDesk groups the items by
    /// their `schedule` with the person's date groups (`grouped(by:)`), in
    /// place of the file's groups.
    public var groupsBySchedule: Bool

    public init(header: String? = nil, empty: String? = nil, groups: [Group], note: String? = nil,
                tagFilter: Bool = false, style: Style = .rows, bodyEmpty: String? = nil,
                actions: [WidgetItemAction] = [], groupsBySchedule: Bool = false) {
        self.header = header
        self.empty = empty
        self.groups = groups
        self.note = note
        self.tagFilter = tagFilter
        self.style = style
        self.bodyEmpty = bodyEmpty
        self.actions = actions
        self.groupsBySchedule = groupsBySchedule
    }

    /// The item a panel button runs for: no id, no version.
    public static let panelItem = Item(id: "", title: "")

    public var allItems: [Item] { groups.flatMap(\.items) }

    /// The distinct item tags in the order of their first item.
    public var tags: [String] {
        var seen = Set<String>()
        return allItems.compactMap(\.tag).filter { seen.insert($0).inserted }
    }

    /// The filter that applies: `selected` when the panel has the tag
    /// filter and an item with that tag; otherwise `nil` (every item). A
    /// remembered filter whose tag left the list therefore shows every item
    /// until the tag returns.
    public func activeFilter(_ selected: String?) -> String? {
        guard tagFilter, let selected, tags.contains(selected) else { return nil }
        return selected
    }

    /// The panel with only the items tagged `tag`; groups without such an
    /// item are left out. `nil` returns the panel unchanged.
    public func filtered(byTag tag: String?) -> ListPanel {
        guard let tag else { return self }
        var p = self
        p.groups = groups.compactMap { g in
            let items = g.items.filter { $0.tag == tag }
            return items.isEmpty ? nil : Group(id: g.id, title: g.title, detail: g.detail, items: items)
        }
        return p
    }

    /// The filter after a click on `clicked`: the same tag again clears it.
    public static func toggledFilter(current: String?, clicked: String) -> String? {
        current == clicked ? nil : clicked
    }

    /// The expanded cards after a click on the card of item `id`: an
    /// expanded card collapses, a collapsed card expands. The ids of items
    /// that left the list stay in the set, so a card that comes back after
    /// a refresh is still expanded while the panel is open.
    public static func toggledExpansion(_ expanded: Set<String>, clicked id: String) -> Set<String> {
        var next = expanded
        if next.remove(id) == nil { next.insert(id) }
        return next
    }
}

/// `ranked-list`: items in the producer's order, with up and down votes, an
/// optional reason for a down vote, and opens. FreeDesk records each vote and
/// open in the widget's outbox file; the producer reads it.
public struct RankedListPanel: Equatable, Sendable {
    /// Header text; when absent FreeDesk shows the item count and the time of
    /// `asOf`.
    public var header: String?
    /// A text above the list (for example a summary of the items).
    public var brief: String?
    /// A small caption above the list.
    public var caption: String?
    /// The reasons a down vote can carry, in the order the chips show.
    public var reasons: [Reason]
    public var items: [Item]

    public struct Reason: Equatable, Sendable {
        /// Recorded in the outbox.
        public var key: String
        public var label: String
        /// The reason asks for a free text (recorded as `note`).
        public var freeText: Bool
        public init(key: String, label: String, freeText: Bool = false) {
            self.key = key
            self.label = label
            self.freeText = freeText
        }
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var source: String?
        public var openURL: URL?
        public var publishedAt: Date?
        /// Why the producer ranked the item here.
        public var why: String?
        /// The vote the producer knows: 1, -1 or 0.
        public var vote: Int
        public var voteReason: String?
        public var voteNote: String?
        /// The producer knows the item was opened.
        public var opened: Bool

        public init(id: String, title: String, source: String? = nil, openURL: URL? = nil, publishedAt: Date? = nil,
                    why: String? = nil, vote: Int = 0, voteReason: String? = nil, voteNote: String? = nil,
                    opened: Bool = false) {
            self.id = id
            self.title = title
            self.source = source
            self.openURL = openURL
            self.publishedAt = publishedAt
            self.why = why
            self.vote = vote
            self.voteReason = voteReason
            self.voteNote = voteNote
            self.opened = opened
        }
    }

    public init(header: String? = nil, brief: String? = nil, caption: String? = nil,
                reasons: [Reason] = [], items: [Item]) {
        self.header = header
        self.brief = brief
        self.caption = caption
        self.reasons = reasons
        self.items = items
    }

    public func reasonLabel(_ key: String) -> String {
        reasons.first { $0.key == key }?.label ?? key
    }
}

/// How `summary` numbers are written.
public struct NumberStyle: Equatable, Sendable {
    /// ISO 4217 code (for example `EUR`); `nil` writes plain numbers.
    public var currency: String?
    /// Locale identifier for separators and the currency symbol (for example
    /// `de-DE`); `nil` uses the Mac's locale.
    public var locale: String?
    public var fractionDigits: Int

    public init(currency: String? = nil, locale: String? = nil, fractionDigits: Int = 0) {
        self.currency = currency
        self.locale = locale
        self.fractionDigits = fractionDigits
    }

    public static let plain = NumberStyle()
}

/// `summary`: one large number with its change, secondary lines, a line chart
/// of recent values, and the values that changed most.
public struct SummaryPanel: Equatable, Sendable {
    public var header: String?
    public var number: NumberStyle
    public var value: Double
    public var delta: Delta?
    public var lines: [Line]
    public var series: [Double]
    public var movers: [Mover]

    public struct Delta: Equatable, Sendable {
        public var abs: Double
        public var pct: Double?
        public init(abs: Double, pct: Double? = nil) { self.abs = abs; self.pct = pct }
    }

    public struct Line: Equatable, Sendable {
        public var label: String
        public var value: Double
        public init(label: String, value: Double) { self.label = label; self.value = value }
    }

    public struct Mover: Equatable, Sendable {
        public var name: String
        public var deltaAbs: Double
        public var deltaPct: Double
        public init(name: String, deltaAbs: Double, deltaPct: Double) {
            self.name = name
            self.deltaAbs = deltaAbs
            self.deltaPct = deltaPct
        }
    }

    public init(header: String? = nil, number: NumberStyle = .plain, value: Double, delta: Delta? = nil,
                lines: [Line] = [], series: [Double] = [], movers: [Mover] = []) {
        self.header = header
        self.number = number
        self.value = value
        self.delta = delta
        self.lines = lines
        self.series = series
        self.movers = movers
    }
}

/// `forecast`: the current weather and an hourly strip.
public struct ForecastPanel: Equatable, Sendable {
    /// Header text, usually the place name.
    public var header: String?
    public var unit: TemperatureUnit
    public var current: Current
    public var high: Double?
    public var low: Double?
    public var hourly: [Hour]

    public enum TemperatureUnit: String, CaseIterable, Equatable, Sendable {
        case c = "C"
        case f = "F"
    }

    public struct Current: Equatable, Sendable {
        public var temperature: Double
        public var feelsLike: Double?
        public var condition: WeatherCondition
        /// Text for the condition; `nil` uses the condition's default label.
        public var label: String?
        public init(temperature: Double, feelsLike: Double? = nil, condition: WeatherCondition, label: String? = nil) {
            self.temperature = temperature
            self.feelsLike = feelsLike
            self.condition = condition
            self.label = label
        }
        public var text: String { label ?? condition.defaultLabel }
    }

    public struct Hour: Equatable, Sendable {
        public var label: String
        public var temperature: Double
        public var condition: WeatherCondition
        public init(label: String, temperature: Double, condition: WeatherCondition) {
            self.label = label
            self.temperature = temperature
            self.condition = condition
        }
    }

    public init(header: String? = nil, unit: TemperatureUnit = .c, current: Current, high: Double? = nil,
                low: Double? = nil, hourly: [Hour] = []) {
        self.header = header
        self.unit = unit
        self.current = current
        self.high = high
        self.low = low
        self.hourly = hourly
    }
}

/// The weather conditions the forecast panel draws.
public enum WeatherCondition: String, CaseIterable, Equatable, Sendable {
    case clear
    case mostlyClear = "mostly-clear"
    case partlyCloudy = "partly-cloudy"
    case cloudy, fog, drizzle, rain, showers, snow, thunderstorm

    public var defaultLabel: String {
        switch self {
        case .clear: return "Clear"
        case .mostlyClear: return "Mainly clear"
        case .partlyCloudy: return "Partly cloudy"
        case .cloudy: return "Overcast"
        case .fog: return "Fog"
        case .drizzle: return "Drizzle"
        case .rain: return "Rain"
        case .showers: return "Showers"
        case .snow: return "Snow"
        case .thunderstorm: return "Thunderstorm"
        }
    }

    /// The sun is drawn without a cloud.
    public var isClear: Bool { self == .clear || self == .mostlyClear }
    /// Water falls (drawn in blue).
    public var isWet: Bool { [.drizzle, .rain, .showers, .thunderstorm].contains(self) }
}
