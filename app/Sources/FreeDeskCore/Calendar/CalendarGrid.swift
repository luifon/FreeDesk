import Foundation

/// The three views of the calendar panel.
public enum CalendarViewMode: String, CaseIterable, Equatable, Sendable {
    case day, week, month

    public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// Date arithmetic of the calendar panel. Weeks start on Monday, as in the
/// approved mock. Every function takes the `Calendar` (time zone) to use, so
/// tests do not depend on the machine's settings.
public struct CalendarDays: Sendable {
    public var calendar: Calendar

    public init(calendar: Calendar = .current) { self.calendar = calendar }

    public func startOfDay(_ d: Date) -> Date { calendar.startOfDay(for: d) }

    /// `d`'s day moved by `n` days (calendar days, so a change to or from
    /// summer time keeps the day start).
    public func addDays(_ d: Date, _ n: Int) -> Date {
        calendar.date(byAdding: .day, value: n, to: startOfDay(d)) ?? d.addingTimeInterval(Double(n) * 86400)
    }

    /// The start of the day after `d`'s day.
    public func endOfDay(_ d: Date) -> Date { addDays(d, 1) }

    /// The Monday of `d`'s week.
    public func monday(_ d: Date) -> Date {
        let weekday = calendar.component(.weekday, from: d)   // Sunday = 1
        return addDays(d, -((weekday + 5) % 7))
    }

    /// The first day of `d`'s month.
    public func firstOfMonth(_ d: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: d)) ?? startOfDay(d)
    }

    public func addMonths(_ d: Date, _ n: Int) -> Date {
        calendar.date(byAdding: .month, value: n, to: firstOfMonth(d)) ?? d
    }

    public func isSameDay(_ a: Date, _ b: Date) -> Bool { calendar.isDate(a, inSameDayAs: b) }

    /// The wall-clock time of `date` in hours on the day that starts at
    /// `dayStart` (09:30 → 9.5): 0 before the day, 24 at or after its end.
    /// The time grid's labels are wall-clock hours, so positions use the
    /// clock reading, not the elapsed time: on a day with a summer-time
    /// change a 09:00 meeting still sits on the 09:00 row.
    public func wallHours(_ date: Date, dayStart: Date) -> Double {
        let d0 = startOfDay(dayStart)
        if date <= d0 { return 0 }
        if date >= endOfDay(d0) { return 24 }
        let c = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + (Double(c.second ?? 0) + Double(c.nanosecond ?? 0) / 1e9) / 3600
    }

    public func isSameMonth(_ a: Date, _ b: Date) -> Bool {
        calendar.isDate(a, equalTo: b, toGranularity: .month)
    }

    /// The seven days of the week that contains `d`.
    public func week(of d: Date) -> [Date] {
        let m = monday(d)
        return (0..<7).map { addDays(m, $0) }
    }

    /// The 42 days (6 rows of Monday to Sunday) of the month grid for the
    /// month that contains `d`.
    public func monthGrid(of d: Date) -> [Date] {
        let first = monday(firstOfMonth(d))
        return (0..<42).map { addDays(first, $0) }
    }
}

/// Which view the panel shows, the day or month it is on (`anchor`) and the
/// day whose meeting list is shown under the grid (`picked`).
public struct CalendarNavigation: Equatable, Sendable {
    public var mode: CalendarViewMode
    /// A day start. Day view: the day shown. Week view: a day of the week
    /// shown. Month view: a day of the month shown.
    public var anchor: Date
    /// The day start whose meetings are listed under the grid.
    public var picked: Date

    /// The approved panel opens on the week of today with today picked.
    public init(now: Date, days: CalendarDays, mode: CalendarViewMode = .week) {
        self.mode = mode
        anchor = days.startOfDay(now)
        picked = anchor
    }

    /// ‹ (`n` = -1) and › (`n` = 1). The picked day moves with the view, so
    /// the list under the grid always belongs to a day the grid shows:
    /// day view picks the new day; week view moves the picked day by a week;
    /// month view picks today when the new month contains it, else the
    /// first day of the month.
    public mutating func step(_ n: Int, now: Date, days: CalendarDays) {
        switch mode {
        case .day:
            anchor = days.addDays(anchor, n)
            picked = anchor
        case .week:
            anchor = days.addDays(anchor, 7 * n)
            picked = days.addDays(picked, 7 * n)
        case .month:
            anchor = days.addMonths(anchor, n)
            picked = days.isSameMonth(anchor, now) ? days.startOfDay(now) : anchor
        }
    }

    /// "Today": the view moves to today and picks it.
    public mutating func goToday(now: Date, days: CalendarDays) {
        anchor = days.startOfDay(now)
        picked = anchor
    }

    /// Day / Week / Month. The day view opens on the picked day; the week and
    /// month views open on the week or month of the picked day.
    public mutating func setMode(_ m: CalendarViewMode) {
        mode = m
        anchor = picked
    }

    /// A click on a day header or a month cell.
    public mutating func pick(_ day: Date, days: CalendarDays) {
        picked = days.startOfDay(day)
        if mode == .day { anchor = picked }
    }

    /// The day columns of the time grid (day and week views); empty for the
    /// month view.
    public func columns(days: CalendarDays) -> [Date] {
        switch mode {
        case .day: return [anchor]
        case .week: return days.week(of: anchor)
        case .month: return []
        }
    }

    /// The first day and the day after the last day the view shows.
    public func range(days: CalendarDays) -> (start: Date, end: Date) {
        switch mode {
        case .day: return (anchor, days.endOfDay(anchor))
        case .week:
            let m = days.monday(anchor)
            return (m, days.addDays(m, 7))
        case .month:
            let g = days.monthGrid(of: anchor)
            return (g[0], days.addDays(g[41], 1))
        }
    }

    /// The header text: "Friday 4 December", "30 Nov – 6 Dec 2026",
    /// "December 2026".
    public func title(days: CalendarDays) -> String {
        switch mode {
        case .day:
            return CalendarText.format(anchor, "EEEE d MMMM", days.calendar)
        case .week:
            let w = days.week(of: anchor)
            return CalendarText.format(w[0], "d MMM", days.calendar) + " – " + CalendarText.format(w[6], "d MMM yyyy", days.calendar)
        case .month:
            return CalendarText.format(anchor, "MMMM yyyy", days.calendar)
        }
    }
}

/// Text formats shared by the panel, the tile and the notch. English names,
/// 24-hour times.
public enum CalendarText {
    public static func format(_ d: Date, _ pattern: String, _ calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = pattern
        return f.string(from: d)
    }

    /// "09:30".
    public static func time(_ d: Date, _ calendar: Calendar) -> String { format(d, "HH:mm", calendar) }

    /// "09:30 - 10:00" in the list, "09:30–10:00" in a grid block.
    public static func span(_ e: CalendarEvent, _ calendar: Calendar, separator: String = " - ") -> String {
        e.isAllDay ? "All day" : time(e.start, calendar) + separator + time(e.end, calendar)
    }

    /// The details line: "Fri 4 Dec · 09:30 – 10:00", or "All day" with the
    /// date.
    public static func detailWhen(_ e: CalendarEvent, _ calendar: Calendar) -> String {
        let day = format(e.start, "EEE d MMM", calendar)
        if e.isAllDay { return "\(day) · All day" }
        return "\(day) · \(time(e.start, calendar)) – \(time(e.end, calendar))"
    }

    /// The list title: "Friday 4 Dec".
    public static func listTitle(_ day: Date, _ calendar: Calendar) -> String {
        format(day, "EEEE d MMM", calendar)
    }
}

/// The state of one event at a time `now`, which sets its look in the grid
/// and the list. Thresholds come from `MeetingUrgencyRules` (amber at 15
/// minutes or less, red at 5 minutes or less and while live).
public enum EventTimeState: Equatable, Sendable {
    /// More than 15 minutes ahead, or an all-day event.
    case later
    /// Ended: dimmed.
    case past
    /// Amber.
    case soon
    /// Red, flashing: 5 minutes or less ahead, or live.
    case now

    public static func of(_ e: CalendarEvent, now: Date, rules: MeetingUrgencyRules = .init()) -> EventTimeState {
        if e.isAllDay { return .later }
        if e.end <= now { return .past }
        switch rules.urgency(start: e.start, end: e.end, now: now) {
        case .calm: return .later
        case .soon: return .soon
        case .now: return .now
        }
    }

    public var urgency: MeetingUrgency? {
        switch self {
        case .soon: return .soon
        case .now: return .now
        case .later, .past: return nil
        }
    }
}

/// Events for the panel.
public struct CalendarSelection: Sendable {
    public var events: [CalendarEvent]
    /// Calendar titles hidden through the legend.
    public var hidden: Set<String>

    /// `events` sorted by start, then calendar, then title, so copies of one
    /// meeting keep the same order on every read.
    public init(events: [CalendarEvent], hidden: Set<String> = []) {
        self.events = events.sorted(by: CalendarSelection.order)
        self.hidden = hidden
    }

    public static func order(_ a: CalendarEvent, _ b: CalendarEvent) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.calendar != b.calendar { return a.calendar < b.calendar }
        if a.title != b.title { return a.title < b.title }
        return a.id < b.id
    }

    /// The visible events that take part of `day`.
    public func on(_ day: Date, days: CalendarDays) -> [CalendarEvent] {
        let s = days.startOfDay(day), e = days.endOfDay(day)
        return events.filter { !hidden.contains($0.calendar) && $0.overlaps(dayStart: s, dayEnd: e) }
    }

    /// The list under the grid: timed events by start, then all-day events
    /// (the mock's order, so holidays do not push the meetings down).
    public func list(_ day: Date, days: CalendarDays) -> [CalendarEvent] {
        let on = on(day, days: days)
        return on.filter { !$0.isAllDay } + on.filter(\.isAllDay)
    }
}

/// A timed event placed in a day column of the time grid.
public struct PlacedBlock: Equatable, Sendable {
    public var event: CalendarEvent
    /// Side-by-side position among overlapping events: column `column` of
    /// `columns`.
    public var column: Int
    public var columns: Int
    /// Points from the top of the day column (midnight) and height.
    public var top: Double
    public var height: Double
    /// 45 minutes or shorter on this day: the block shows only the title.
    public var isShort: Bool
}

public enum TimeGridLayout {
    /// The approved hour row height, in points.
    public static let hourHeight: Double = 34
    public static let minimumBlockHeight: Double = 18
    public static let shortBlockSeconds: TimeInterval = 45 * 60

    /// Side-by-side columns for overlapping events (the mock's algorithm):
    /// events that overlap, directly or through others, form a group; each
    /// takes the first column whose last event has ended, and every event of
    /// the group divides the width by the group's column count.
    public static func columns(_ events: [CalendarEvent]) -> [(event: CalendarEvent, column: Int, columns: Int)] {
        let sorted = events.sorted(by: CalendarSelection.order)
        var out: [(CalendarEvent, Int, Int)] = []
        var group: [(CalendarEvent, Int)] = []
        var columnEnds: [Date] = []
        var groupEnd = Date.distantPast
        func flush() {
            for (e, c) in group { out.append((e, c, columnEnds.count)) }
            group.removeAll()
            columnEnds.removeAll()
        }
        for e in sorted {
            if !group.isEmpty && e.start >= groupEnd { flush() }
            var c = columnEnds.firstIndex { $0 <= e.start } ?? -1
            if c < 0 { c = columnEnds.count; columnEnds.append(e.end) } else { columnEnds[c] = e.end }
            group.append((e, c))
            groupEnd = group.count == 1 ? e.end : max(groupEnd, e.end)
        }
        flush()
        return out
    }

    /// The blocks of the timed events of `day`. An event that starts the day
    /// before or ends the day after is cut at the day's edges.
    public static func blocks(day: Date, events: [CalendarEvent], days: CalendarDays,
                              hourHeight: Double = hourHeight) -> [PlacedBlock] {
        let d0 = days.startOfDay(day), d1 = days.endOfDay(day)
        let timed = events.filter { !$0.isAllDay && $0.overlaps(dayStart: d0, dayEnd: d1) }
        return columns(timed).map { e, c, n in
            let s = max(e.start, d0), en = min(e.end, d1)
            let startH = days.wallHours(s, dayStart: d0), endH = days.wallHours(en, dayStart: d0)
            let top = startH * hourHeight
            let h = max(minimumBlockHeight, max(0, endH - startH) * hourHeight - 2)
            return PlacedBlock(event: e, column: c, columns: n, top: top, height: h,
                               isShort: en.timeIntervalSince(s) <= shortBlockSeconds)
        }
    }

    /// Where the red current-time line is in the column of `now`'s day.
    public static func nowOffset(now: Date, days: CalendarDays, hourHeight: Double = hourHeight) -> Double {
        days.wallHours(now, dayStart: now) * hourHeight
    }

    /// The scroll position that shows the time `now` with 1.5 hours above
    /// it, as in the mock.
    public static func initialScroll(now: Date, days: CalendarDays, hourHeight: Double = hourHeight) -> Double {
        max(0, nowOffset(now: now, days: days, hourHeight: hourHeight) - 1.5 * hourHeight)
    }
}

/// One cell of the month view.
public struct MonthCell: Equatable, Sendable {
    public var day: Date
    /// The day belongs to the month shown (other days are dimmed).
    public var inMonth: Bool
    public var isToday: Bool
    /// One dot per calendar with an event that day, in order of the first
    /// event of each calendar. Calendars with the same `group` key (the
    /// shown name) give one dot: the title of the first of them.
    public var calendars: [String]
    /// The number of visible events that day.
    public var count: Int

    public static func grid(month anchor: Date, selection: CalendarSelection, now: Date, days: CalendarDays,
                            group: (String) -> String = { $0 }) -> [MonthCell] {
        days.monthGrid(of: anchor).map { d in
            let on = selection.on(d, days: days)
            var seen = Set<String>()
            let cals = on.map(\.calendar).filter { seen.insert(group($0)).inserted }
            return MonthCell(day: d, inMonth: days.isSameMonth(d, anchor), isToday: days.isSameDay(d, now),
                             calendars: cals, count: on.count)
        }
    }
}

/// What the Dock tile shows: the next meeting (a timed event that has not
/// ended), its calendar, start time, countdown and urgency.
public struct CalendarTileModel: Equatable, Sendable {
    public var event: CalendarEvent?
    /// "Work · 10:00 · in 12m": `calendarName` and `timing`; the tile shows
    /// it in capitals and shortens only the name when space is short.
    public var label: String { calendarName.isEmpty ? timing : "\(calendarName) · \(timing)" }
    public var calendarName: String
    /// "10:00 · in 12m".
    public var timing: String
    public var title: String
    public var urgency: MeetingUrgency?

    public static let emptyTitle = "no more meetings"

    public init(event: CalendarEvent?, calendarName: String, timing: String, title: String, urgency: MeetingUrgency?) {
        self.event = event
        self.calendarName = calendarName
        self.timing = timing
        self.title = title
        self.urgency = urgency
    }

    /// `name` gives the shown name of a calendar title
    /// (`CalendarAppearance.name`).
    public static func make(events: [CalendarEvent], now: Date, days: CalendarDays,
                            rules: MeetingUrgencyRules = .init(),
                            name: (String) -> String = { $0 }) -> CalendarTileModel {
        guard let e = nextMeeting(events, now: now) else {
            return CalendarTileModel(event: nil, calendarName: "", timing: "Calendar", title: emptyTitle, urgency: nil)
        }
        let timing = "\(CalendarText.time(e.start, days.calendar)) · \(when(e, now: now, days: days))"
        return CalendarTileModel(event: e, calendarName: name(e.calendar), timing: timing, title: e.displayTitle,
                                 urgency: EventTimeState.of(e, now: now, rules: rules).urgency)
    }

    /// The first timed event, by start, that has not ended.
    public static func nextMeeting(_ events: [CalendarEvent], now: Date) -> CalendarEvent? {
        events.filter { !$0.isAllDay && $0.end > now }.sorted(by: CalendarSelection.order).first
    }

    /// "live" from the start, "in 12m", "in 2h05m"; a start a day or more
    /// away gives the weekday ("Mon"), a week or more the date ("12 Jan").
    /// Minutes are rounded up, so the text never says "live" or "in 0m"
    /// before the start.
    public static func when(_ e: CalendarEvent, now: Date, days: CalendarDays) -> String {
        let seconds = e.start.timeIntervalSince(now)
        if seconds <= 0 { return "live" }
        let m = Int((seconds / 60).rounded(.up))
        if m < 60 { return "in \(m)m" }
        if m < 1440 { return "in \(m / 60)h" + String(format: "%02dm", m % 60) }
        if m < 7 * 1440 { return CalendarText.format(e.start, "EEE", days.calendar) }
        return CalendarText.format(e.start, "d MMM", days.calendar)
    }
}
