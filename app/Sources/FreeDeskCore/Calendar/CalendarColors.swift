import Foundation

/// A color with 8-bit red, green and blue parts.
public struct HexColor: Equatable, Hashable, Sendable, CustomStringConvertible {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Reads `#rrggbb` or `#rgb` (the `#` is optional); `nil` for any other
    /// text.
    public init?(hex text: String) {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 3 || s.count == 6, s.allSatisfy(\.isHexDigit) else { return nil }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: UInt8((v >> 16) & 0xff), green: UInt8((v >> 8) & 0xff), blue: UInt8(v & 0xff))
    }

    /// The parts as numbers from 0 to 1.
    public init(unitRed r: Double, green g: Double, blue b: Double) {
        func byte(_ x: Double) -> UInt8 { UInt8(max(0, min(255, (x * 255).rounded()))) }
        self.init(red: byte(r), green: byte(g), blue: byte(b))
    }

    /// `#rrggbb`.
    public var hex: String { String(format: "#%02x%02x%02x", red, green, blue) }
    public var description: String { hex }

    /// The color the panel uses when neither the colors file nor the
    /// calendar gives one (the mock's blue).
    public static let fallback = HexColor(red: 0x4d, green: 0x9f, blue: 0xff)
}

/// The calendar colors file named by `widgets.calendar.colorsFile`: a JSON
/// object that maps a calendar title to a color, for example
/// `{ "Work": "#4d9fff" }`. The operator's file is Home's
/// `calendar-colors.local.json`; its path stays in his `config.json`.
public struct CalendarColors: Equatable, Sendable {
    /// Calendar titles and their colors, in the order of the file.
    public private(set) var entries: [(title: String, color: HexColor)]

    /// Limits, so a wrong path (a large file) cannot slow FreeDesk.
    public static let maxFileBytes = 64 * 1024
    public static let maxEntries = 500

    public init(entries: [(title: String, color: HexColor)] = []) { self.entries = entries }

    public static func == (a: CalendarColors, b: CalendarColors) -> Bool {
        a.entries.map(\.title) == b.entries.map(\.title) && a.entries.map(\.color) == b.entries.map(\.color)
    }

    /// The color for a calendar title (exact title), if the file names it.
    public func color(for calendar: String) -> HexColor? {
        entries.first { $0.title == calendar }?.color
    }

    /// Reads the file's text. Entries whose value is not a color are left
    /// out and reported in `problems`; a text that is not a JSON object gives
    /// no entries and one problem.
    public static func parse(_ data: Data) -> (colors: CalendarColors, problems: [String]) {
        guard data.count <= maxFileBytes else {
            return (CalendarColors(), ["the colors file is larger than \(maxFileBytes / 1024) KB"])
        }
        let value: JSONValue
        do {
            (value, _) = try JSONParser.parse(data)
        } catch {
            return (CalendarColors(), ["the colors file is not valid JSON: \(error.description)"])
        }
        guard case .object(let object) = value else {
            return (CalendarColors(), ["the colors file must be a JSON object of calendar title to color"])
        }
        var entries: [(String, HexColor)] = []
        var problems: [String] = []
        // Messages name an entry by its position, never by its key: keys
        // are calendar titles, often account addresses, and the messages go
        // to the log.
        for (n, (key, v)) in object.members.enumerated() {
            guard entries.count < maxEntries else {
                problems.append("the colors file has more than \(maxEntries) entries; the rest are ignored")
                break
            }
            if case .string(let s) = v, let c = HexColor(hex: s) {
                entries.append((key, c))
            } else {
                problems.append("entry \(n + 1): the value must be a color such as \"#4d9fff\"")
            }
        }
        return (CalendarColors(entries: entries), problems)
    }
}

/// One legend entry: the calendars shown under one name. A click hides or
/// shows all of them.
public struct CalendarLegendEntry: Equatable, Sendable {
    public var name: String
    public var color: HexColor
    public var titles: [String]

    public init(name: String, color: HexColor, titles: [String]) {
        self.name = name
        self.color = color
        self.titles = titles
    }

    /// Hidden when every calendar of the entry is hidden.
    public func isHidden(_ hidden: Set<String>) -> Bool { titles.allSatisfy(hidden.contains) }

    /// The hidden set after a click on the entry.
    public func toggled(_ hidden: Set<String>) -> Set<String> {
        isHidden(hidden) ? hidden.subtracting(titles) : hidden.union(titles)
    }
}

/// The name and color FreeDesk shows for each calendar. The color comes
/// from `widgets.calendar.calendars` in the configuration, else the colors
/// file, else the calendar's own color, else the fallback blue. The name
/// comes from the configuration, else it is the calendar title.
public struct CalendarAppearance: Equatable, Sendable {
    public var file: CalendarColors
    public var overrides: [CalendarOverride]
    public var own: [String: HexColor]

    public init(file: CalendarColors = CalendarColors(), overrides: [CalendarOverride] = [], own: [String: HexColor] = [:]) {
        self.file = file
        self.overrides = overrides
        self.own = own
    }

    private func override(_ title: String) -> CalendarOverride? { overrides.first { $0.title == title } }

    public func name(_ title: String) -> String {
        guard let n = override(title)?.name?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return title }
        return n
    }

    public func color(_ title: String) -> HexColor {
        override(title)?.color.flatMap(HexColor.init(hex:)) ?? file.color(for: title) ?? own[title] ?? .fallback
    }

    /// The titles the configuration or the colors file names, in that
    /// order.
    public var namedTitles: [String] {
        var seen = Set<String>()
        return (overrides.map(\.title) + file.entries.map(\.title)).filter { seen.insert($0).inserted }
    }

    /// The legend for the calendars in `present`: first the calendars named
    /// in the configuration and the colors file (in that order), then the
    /// others by name. Calendars with the same shown name form one entry,
    /// with the color of its first calendar.
    public func legend(present: [String]) -> [CalendarLegendEntry] {
        let presentSet = Set(present)
        let named = namedTitles.filter(presentSet.contains)
        let others = presentSet.subtracting(named).sorted {
            name($0).localizedStandardCompare(name($1)) == .orderedAscending
        }
        var out: [CalendarLegendEntry] = []
        for title in named + others {
            let n = name(title)
            if let i = out.firstIndex(where: { $0.name == n }) {
                out[i].titles.append(title)
            } else {
                out.append(CalendarLegendEntry(name: n, color: color(title), titles: [title]))
            }
        }
        return out
    }
}
