import Foundation

/// The dates and the state of one task (`schedule` of a list item, widget
/// format 1.5). FreeDesk groups and orders a list from these facts.
public struct ItemSchedule: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable { case open, waiting, done }

    /// The task's day, `YYYY-MM-DD`: the earlier of its do-on day and its
    /// deadline. `nil`: no date.
    public var day: String?
    /// The exact time on that day, when the task has one; for the order.
    public var at: Date?
    /// The day of the deadline. Before today, the task is overdue.
    public var due: String?
    /// The producer says that the task is overdue, whatever `due` is.
    public var overdue: Bool
    /// Urgent tasks come first in their group and stay in their date group
    /// while they wait or are deferred.
    public var urgent: Bool
    public var state: State
    /// The end of a deferral: a day (from its local midnight) or a time.
    public var deferredUntil: Deferral?

    public enum Deferral: Equatable, Sendable {
        case day(String), time(Date)

        /// `YYYY-MM-DD` or an ISO 8601 time.
        public init?(_ s: String) {
            if ItemEditDay.parse(s) != nil {
                self = .day(s)
            } else if let t = WidgetDate.parse(s) {
                self = .time(t)
            } else {
                return nil
            }
        }

        func date(_ calendar: Calendar) -> Date? {
            switch self {
            case .day(let d): return ItemEditDay.date(d, calendar: calendar).map { calendar.startOfDay(for: $0) }
            case .time(let t): return t
            }
        }
    }

    public init(day: String? = nil, at: Date? = nil, due: String? = nil, overdue: Bool = false, urgent: Bool = false,
                state: State = .open, deferredUntil: Deferral? = nil) {
        self.day = day ?? due
        self.at = at
        self.due = due
        self.overdue = overdue
        self.urgent = urgent
        self.state = state
        self.deferredUntil = deferredUntil
    }
}

/// The groups of a task list on one day: which days each visible group
/// holds, its title, and the group of a task. The only grouping of the
/// panel; the built-in list and every producer's list use it.
///
/// Every day belongs to exactly one visible day group. A day group that is
/// turned off gives its days to the next visible one, and the last visible
/// one has no end. Overdue turned off: its tasks go to the first visible day
/// group. No date turned off: to the last one. Waiting and Deferred turned
/// off: their tasks are grouped by date.
public struct DateGroupPlan: Sendable {
    public typealias Group = DateGroupSettings.Group

    public struct Section: Equatable, Sendable {
        public var group: Group
        /// "Next 14 days".
        public var title: String
        /// The days it holds, and the tasks of other groups it takes:
        /// "1–7 Jan", "from 25 Mar, with no date".
        public var detail: String?
        /// The first and last day of a day group, in days from today;
        /// `Int.min` and `Int.max`: no limit. `nil` for the other groups.
        public var first: Int?
        public var last: Int?
    }

    public let settings: DateGroupSettings
    public let now: Date
    public let calendar: Calendar
    /// The visible groups in the order the panel shows them.
    public let sections: [Section]

    /// The visible day groups; never empty.
    private let days: [Section]

    public init(_ settings: DateGroupSettings = .init(), now: Date, calendar: Calendar = .current) {
        self.settings = settings
        self.now = now
        self.calendar = calendar
        days = Self.daySections(settings, now: now, calendar: calendar)
        var all = days
        if !settings.hidden.contains(.overdue) { all.insert(Section(group: .overdue, title: "Overdue"), at: 0) }
        for (g, title) in [(Group.noDate, "No date"), (.waiting, "Waiting"), (.deferred, "Deferred")] where !settings.hidden.contains(g) {
            all.append(Section(group: g, title: title))
        }
        sections = all
    }

    // MARK: Day groups

    private static func daySections(_ s: DateGroupSettings, now: Date, calendar: Calendar) -> [Section] {
        // The last day of each group with every group visible.
        var ends: [Group: Int] = [.today: 0, .tomorrow: 1]
        var end = 1
        for (i, g) in Group.ranges.enumerated() {
            // Never before the end of the group before it (1 month can be
            // longer than 31 days in the settings order); such a range holds
            // no day.
            end = max(end, s.span(i).lastOffset(from: now, calendar: calendar))
            ends[g] = end
        }
        // A file with every day group turned off is not valid; the tasks
        // still need a group.
        let visible = s.visibleDays.isEmpty ? [.beyond] : s.visibleDays
        var out: [Section] = []
        var first = Int.min
        for (n, g) in visible.enumerated() {
            let isLast = n == visible.count - 1
            let last = isLast ? Int.max : ends[g] ?? Int.max
            var parts: [String] = []
            if let text = dates(first: first, last: last, group: g, now: now, calendar: calendar) { parts.append(text) }
            var extra: [String] = []
            if n == 0, s.hidden.contains(.overdue) { extra.append("overdue") }
            if isLast, s.hidden.contains(.noDate) { extra.append("no date") }
            if !extra.isEmpty { parts.append("with " + extra.joined(separator: " and ")) }
            out.append(Section(group: g, title: title(g, s, previous: n > 0 ? visible[n - 1] : nil, isLast: isLast),
                               detail: parts.isEmpty ? nil : parts.joined(separator: ", "), first: first, last: last))
            if !isLast { first = last + 1 }
        }
        return out
    }

    private static func title(_ g: Group, _ s: DateGroupSettings, previous: Group?, isLast: Bool) -> String {
        if previous == nil, isLast { return "All dates" }
        let title: String
        switch g {
        case .today: title = "Today"
        case .tomorrow: title = previous == nil ? "Today and tomorrow" : "Tomorrow"
        case .beyond:
            switch previous {
            case .today?: return "After today"
            case .tomorrow?: return "After tomorrow"
            default: return "Beyond \(s.span(previous?.rangeIndex ?? 0).label)"
            }
        default: title = "Next \(s.span(g.rangeIndex ?? 0).label)"
        }
        return isLast ? title + " and later" : title
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "26–31 Dec", "31 Dec – 2 Jan", "from 25 Mar". `nil` for Today and
    /// Tomorrow (their title says it), for every date, and for a range that
    /// holds no day. A date a year or more ahead has its year.
    private static func dates(first: Int, last: Int, group: Group, now: Date, calendar: Calendar) -> String? {
        if last != Int.max, group == .today || group == .tomorrow { return nil }
        let start = max(0, first)
        guard start <= last else { return nil }
        func text(_ offset: Int) -> (day: Int, month: String) {
            let date = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? now
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return (c.day ?? 1, months[(c.month ?? 1) - 1] + (offset >= 365 ? " \(c.year ?? 0)" : ""))
        }
        let from = text(start)
        if last == Int.max { return start == 0 ? nil : "from \(from.day) \(from.month)" }
        if start == last { return "\(from.day) \(from.month)" }
        let to = text(last)
        return from.month == to.month && last - start < 31
            ? "\(from.day)–\(to.day) \(to.month)"
            : "\(from.day) \(from.month) – \(to.day) \(to.month)"
    }

    // MARK: The group of a task

    /// Days from today to `day`; `nil` without a readable day.
    public func offset(_ day: String?) -> Int? {
        guard let day, let d = ItemEditDay.date(day, calendar: calendar) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day
    }

    public func isOverdue(_ s: ItemSchedule) -> Bool { s.overdue || (offset(s.due) ?? 0) < 0 }

    /// The end of a deferral that has not ended yet.
    private func deferral(_ s: ItemSchedule) -> Date? {
        guard let end = s.deferredUntil?.date(calendar), end > now else { return nil }
        return end
    }

    private func isHidden(_ g: Group) -> Bool { settings.hidden.contains(g) }

    /// The visible group of an open or waiting task. An overdue or urgent
    /// task stays in its date group while it waits or is deferred. A do-on
    /// day that has passed counts as today.
    public func group(_ s: ItemSchedule) -> Group {
        let overdue = isOverdue(s)
        if !overdue, !s.urgent {
            if !isHidden(.deferred), deferral(s) != nil { return .deferred }
            if !isHidden(.waiting), s.state == .waiting { return .waiting }
        }
        if overdue { return isHidden(.overdue) ? days[0].group : .overdue }
        guard let d = offset(s.day) else { return isHidden(.noDate) ? days[days.count - 1].group : .noDate }
        return (days.first { d <= $0.last ?? Int.max } ?? days[days.count - 1]).group
    }

    /// Where the tasks of a group that is turned off show, for Settings;
    /// `nil` for a visible group.
    public func destination(of group: Group) -> String? {
        guard !sections.contains(where: { $0.group == group }) else { return nil }
        switch group {
        case .waiting, .deferred: return "their date group"
        case .overdue: return days[0].title
        case .noDate: return days[days.count - 1].title
        default:
            let order = Group.days
            let own = order.firstIndex(of: group) ?? 0
            return (days.first { (order.firstIndex(of: $0.group) ?? 0) > own } ?? days[days.count - 1]).title
        }
    }

    private struct OrderKey { var end: Date; var overdue: Bool; var urgent: Bool; var time: Date; var n: Int }

    /// The order inside a group: overdue first (a day group has overdue
    /// tasks when Overdue is turned off), then urgent, then the earliest time (a
    /// task without a time of day counts from the start of its day), tasks
    /// without a day last; equal tasks keep their order. Deferred: the
    /// earliest end of the deferral first.
    func ordered<T>(_ items: [(value: T, schedule: ItemSchedule)], in group: Group) -> [T] {
        let keyed = items.enumerated().map { n, i -> (value: T, key: OrderKey) in
            let s = i.schedule
            let dayStart = s.day.flatMap { ItemEditDay.date($0, calendar: calendar) }.map { calendar.startOfDay(for: $0) }
            return (i.value, OrderKey(end: group == .deferred ? deferral(s) ?? .distantFuture : .distantPast,
                                      overdue: isOverdue(s), urgent: s.urgent, time: s.at ?? dayStart ?? .distantFuture, n: n))
        }
        return keyed.sorted { x, y in
            let a = x.key, b = y.key
            if a.end != b.end { return a.end < b.end }
            if a.overdue != b.overdue { return a.overdue }
            if a.urgent != b.urgent { return a.urgent }
            if a.time != b.time { return a.time < b.time }
            return a.n < b.n
        }.map(\.value)
    }
}

extension ListPanel {
    /// The panel with its tasks in the groups of `plan`; unchanged unless
    /// the file asks for it (`groupBy: "schedule"`). Every item is in the
    /// result exactly once: done tasks are in Done, in the file's order, and
    /// items without a `schedule` stay in the file's group, after the
    /// others. A group without an item is left out.
    public func grouped(by plan: DateGroupPlan) -> ListPanel {
        guard groupsBySchedule else { return self }
        var tasks: [DateGroupPlan.Group: [(value: Item, schedule: ItemSchedule)]] = [:]
        var done: [Item] = []
        var rest: [Group] = []
        for g in groups {
            var others: [Item] = []
            for item in g.items {
                guard let s = item.schedule else { others.append(item); continue }
                if s.state == .done { done.append(item) } else { tasks[plan.group(s), default: []].append((item, s)) }
            }
            if !others.isEmpty { rest.append(Group(title: g.title, items: others)) }
        }
        var out: [Group] = plan.sections.compactMap { section in
            guard let list = tasks[section.group] else { return nil }
            return Group(id: section.group.rawValue, title: section.title, detail: section.detail,
                         items: plan.ordered(list, in: section.group))
        }
        if !done.isEmpty { out.append(Group(id: "done", title: "Done", items: done)) }
        var p = self
        p.groups = out + rest
        return p
    }
}
