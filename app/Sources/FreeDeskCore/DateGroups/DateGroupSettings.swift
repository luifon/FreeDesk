import Foundation

/// How a task list is grouped by date (`dateGroups` of a `widgets.custom`
/// entry, edited in Settings › Widgets › Date groups).
///
/// The day groups are Today, Tomorrow, four ranges and Beyond. Each range
/// has only an end; it starts on the day after the group before it, so the
/// ranges can neither overlap nor leave a day out (`DateGroupPlan`).
public struct DateGroupSettings: Equatable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case overdue, today, tomorrow
        case range1 = "range-1", range2 = "range-2", range3 = "range-3", range4 = "range-4"
        case beyond
        case noDate = "no-date"
        case waiting, deferred

        /// The groups that hold days, in order.
        public static let days: [Group] = [.today, .tomorrow] + ranges + [.beyond]
        public static let ranges: [Group] = [.range1, .range2, .range3, .range4]

        /// The position in `ranges` for a range.
        public var rangeIndex: Int? { Self.ranges.firstIndex(of: self) }
    }

    /// The end of a range, counted from today: "7 days", "3 months".
    public struct Span: Equatable, Sendable {
        public enum Unit: String, CaseIterable, Sendable { case days, months }
        public var count: Int
        public var unit: Unit
        public init(_ count: Int, _ unit: Unit) { self.count = count; self.unit = unit }

        /// The highest count of each unit (10 years).
        public static func maxCount(_ unit: Unit) -> Int { unit == .days ? 3650 : 120 }

        /// "7 days", "1 month".
        public var label: String { "\(count) \(count == 1 ? String(unit.rawValue.dropLast()) : unit.rawValue)" }

        public var isInLimits: Bool { (1...Self.maxCount(unit)).contains(count) }

        /// The shortest and the longest the span can be, whatever day it
        /// starts on: 1 month has 28 to 31 days. Only within the limits.
        var possibleDays: ClosedRange<Int> {
            guard unit == .months else { return count...count }
            // Four years, one of them a leap year.
            let year = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            let lengths = [31, 29] + year.dropFirst(2) + year + year + year
            let sums = lengths.indices.map { start in
                (0..<count).reduce(0) { $0 + lengths[(start + $1) % lengths.count] }
            }
            return sums.min()!...sums.max()!
        }

        /// Days from `today` to the last day of the range. A month is a
        /// calendar month: 3 months from 24 December end on 24 March. A
        /// count outside the limits (while it is typed) counts as the limit.
        func lastOffset(from today: CivilDay) -> Int {
            let n = min(max(count, 1), Self.maxCount(unit))
            return unit == .days ? n : today.days(to: today.adding(months: n))
        }
    }

    /// The ends of the four ranges, in rising order.
    public var ranges: [Span]
    /// Groups that are turned off. Their tasks show in another group.
    public var hidden: Set<Group>
    /// Groups that are folded until the person opens them.
    public var collapsed: Set<Group>

    public static let defaultRanges = [Span(7, .days), Span(14, .days), Span(30, .days), Span(3, .months)]

    public init(ranges: [Span] = DateGroupSettings.defaultRanges, hidden: Set<Group> = [], collapsed: Set<Group> = []) {
        self.ranges = ranges
        self.hidden = hidden
        self.collapsed = collapsed
    }

    /// The end of a range group; the default when the list is too short.
    public func span(_ index: Int) -> Span {
        ranges.indices.contains(index) ? ranges[index] : Self.defaultRanges[index]
    }

    /// The day groups that are shown. Every task with a day needs one.
    public var visibleDays: [Group] { Group.days.filter { !hidden.contains($0) } }

    /// True when `group` may be turned off: one day group always stays.
    public func canHide(_ group: Group) -> Bool {
        hidden.contains(group) || !Group.days.contains(group) || visibleDays.count > 1
    }

    public mutating func setHidden(_ group: Group, _ hide: Bool) {
        if !hide { hidden.remove(group) } else if canHide(group) { hidden.insert(group) }
    }

    public struct Issue: Equatable, Sendable {
        /// The key below `dateGroups`, and the position in its list.
        public var key: String
        public var index: Int?
        public var message: String
    }

    /// Problems with the values (`ConfigValidator`).
    public func issues() -> [Issue] {
        var out: [Issue] = []
        if ranges.count != Self.defaultRanges.count {
            out.append(Issue(key: "ranges", message: "needs exactly \(Self.defaultRanges.count) ranges, found \(ranges.count)"))
        }
        // The first range starts after tomorrow.
        var before = (longest: 1, label: "tomorrow", unit: Span.Unit.days)
        for (i, r) in ranges.enumerated() {
            guard r.isInLimits else {
                out.append(Issue(key: "ranges", index: i, message: "must be from 1 to \(Span.maxCount(r.unit)) \(r.unit.rawValue)"))
                continue
            }
            // Later on every day of the year, so no range is ever empty.
            let days = r.possibleDays
            if days.lowerBound <= before.longest {
                let months = r.unit != before.unit ? " (a month has 28 to 31 days)" : ""
                out.append(Issue(key: "ranges", index: i,
                                 message: "\(r.label) must always be later than \(before.label), the end of the group before it\(months)"))
            }
            before = (days.upperBound, r.label, r.unit)
        }
        if visibleDays.isEmpty {
            out.append(Issue(key: "hidden",
                             message: "at least one of \(Group.days.map(\.rawValue).joined(separator: ", ")) must stay visible"))
        }
        return out
    }
}

// MARK: - config.json

extension DateGroupSettings {
    static func read(_ r: ObjectReader) -> DateGroupSettings {
        var s = DateGroupSettings()
        if let list = r.list("ranges") {
            s.ranges = list.compactMap { p, v in
                guard let o = ObjectReader.make(v, path: p, sink: r.sink) else { return nil }
                defer { o.finish() }
                let hasDays = o.has("days"), hasMonths = o.has("months")
                o.accept("days", "months")
                guard hasDays != hasMonths else {
                    r.sink.add(p, "expected { \"days\": <number> } or { \"months\": <number> }")
                    return nil
                }
                return hasDays ? Span(o.int("days", default: 1), .days) : Span(o.int("months", default: 1), .months)
            }
        }
        s.hidden = groups(r, "hidden")
        s.collapsed = groups(r, "collapsed")
        r.finish()
        return s
    }

    private static func groups(_ r: ObjectReader, _ key: String) -> Set<Group> {
        var out = Set<Group>()
        for (n, name) in r.stringList(key, default: []).enumerated() {
            if let g = Group(rawValue: name) { out.insert(g); continue }
            r.sink.add(r.path.appending(key).appending(n), "unknown group \"\(name)\"; expected one of "
                       + Group.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return out
    }

    func json() -> JSONValue {
        func names(_ set: Set<Group>) -> JSONValue { .strings(Group.allCases.filter(set.contains).map(\.rawValue)) }
        return .object(JSONObject([
            ("ranges", .array(ranges.map { .object(JSONObject([($0.unit.rawValue, .int($0.count))])) })),
            ("hidden", names(hidden)), ("collapsed", names(collapsed)),
        ]))
    }
}
