import Foundation

/// A range of whole days, `start..<end`, both day starts.
public struct DayRange: Hashable, Sendable {
    public var start: Date
    public var end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public func contains(_ start: Date, _ end: Date) -> Bool { start >= self.start && end <= self.end }
}

/// Which ranges FreeDesk asks EventKit for. Every reader (the notch band,
/// the notch cards, the tile on each Dock, the open panel) takes its events
/// from one shared query, so a minute without changes costs one query, not
/// one per reader and range.
public struct CalendarQueryPlan: Sendable {
    public var days: CalendarDays

    /// Days after today that the shared window covers: the tile looks two
    /// weeks ahead.
    public static let daysAhead = 16

    public init(days: CalendarDays) { self.days = days }

    /// The shared window for the time `now`: from yesterday (a meeting that
    /// started before midnight and still runs) and from the first day of
    /// this month's grid, to 16 days ahead and to the end of this month's
    /// grid. It covers the tile, the notch (now − 1 h to now + 18 h), and the
    /// panel's first view (this week or this month). It changes only when
    /// the day changes, so every tick within a day reuses it.
    public func baseWindow(now: Date) -> DayRange {
        let today = days.startOfDay(now)
        let grid = days.monthGrid(of: today)
        let start = min(days.addDays(today, -1), grid[0], days.monday(today))
        let end = max(days.addDays(today, Self.daysAhead), days.addDays(grid[41], 1))
        return DayRange(start: start, end: end)
    }

    /// The day range to fetch for a request outside the shared window: the
    /// request widened to whole days.
    public func aligned(_ start: Date, _ end: Date) -> DayRange {
        let s = days.startOfDay(start)
        var e = days.startOfDay(end)
        if e < end { e = days.addDays(e, 1) }
        return DayRange(start: s, end: max(e, days.addDays(s, 1)))
    }
}

/// Events already read from EventKit, by day range. Cleared when the
/// calendar store changes or access changes.
public struct CalendarEventCache: Sendable {
    public private(set) var entries: [DayRange: [CalendarEvent]] = [:]
    /// Ranges in the order they were stored, oldest first (for eviction).
    private var order: [DayRange] = []
    /// The most ranges kept besides the shared window.
    public static let maxExtraRanges = 6

    public init() {}

    /// The events of a stored range that covers `start..<end`, cut to the
    /// events that take part of it; `nil` when no stored range covers it.
    public func events(from start: Date, to end: Date) -> [CalendarEvent]? {
        guard let hit = entries.first(where: { $0.key.contains(start, end) }) else { return nil }
        return hit.value.filter { $0.start < end && $0.end > start }
    }

    /// Stores the events of `range`. Extra ranges beyond the limit are
    /// dropped, oldest first; `keep` (the shared window) is never dropped.
    public mutating func store(_ events: [CalendarEvent], for range: DayRange, keep: DayRange?) {
        entries[range] = events
        order.removeAll { $0 == range }
        order.append(range)
        var extras = order.filter { $0 != keep }
        while extras.count > Self.maxExtraRanges {
            let old = extras.removeFirst()
            entries[old] = nil
            order.removeAll { $0 == old }
        }
    }

    /// Keeps only `range` (after the day changed, the old shared window is
    /// replaced).
    public mutating func drop(_ range: DayRange) {
        entries[range] = nil
        order.removeAll { $0 == range }
    }

    public mutating func removeAll() {
        entries.removeAll()
        order.removeAll()
    }
}

/// Places items on lines of a given width, left to right; an item wider
/// than a line gets a line of its own and is shortened by the caller to
/// `available`. Used by the calendar legend, so a long calendar name can
/// never push the following toggles out of reach.
public enum FlowLayout {
    /// The item indices of each line.
    public static func lines(widths: [Double], available: Double, gap: Double) -> [[Int]] {
        var out: [[Int]] = []
        var line: [Int] = []
        var x = 0.0
        for (i, w) in widths.enumerated() {
            let width = min(w, available)
            if !line.isEmpty && x + gap + width > available {
                out.append(line)
                line = []
                x = 0
            }
            x += (line.isEmpty ? 0 : gap) + width
            line.append(i)
        }
        if !line.isEmpty { out.append(line) }
        return out
    }
}
