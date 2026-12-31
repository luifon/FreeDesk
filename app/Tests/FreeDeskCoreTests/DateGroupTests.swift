import Foundation
import Testing
@testable import FreeDeskCore

private func calendar(_ zone: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    return c
}

private let utc = calendar("UTC")
/// Thursday 24 December 2026, noon UTC.
private let now = WidgetDate.parse("2026-12-24T12:00:00Z")!

private func day(_ offset: Int) -> String {
    ItemEditDay.string(from: utc.date(byAdding: .day, value: offset, to: now)!, calendar: utc)
}

private func plan(_ s: DateGroupSettings = .init(), at date: Date = now, _ c: Calendar = utc) -> DateGroupPlan {
    DateGroupPlan(s, now: date, calendar: c)
}

private typealias G = DateGroupSettings.Group
private typealias Span = DateGroupSettings.Span

private func item(_ id: String, _ s: ItemSchedule?) -> ListPanel.Item { ListPanel.Item(id: id, title: id, schedule: s) }

private func panel(_ items: [ListPanel.Item]) -> ListPanel {
    ListPanel(groups: [.init(title: "From the file", items: items)], style: .cards, groupsBySchedule: true)
}

@Suite("Date groups: plan")
struct DateGroupPlanTests {
    @Test("The default groups, their titles and their dates")
    func defaults() {
        let p = plan()
        #expect(p.sections.map(\.title) == ["Overdue", "Today", "Tomorrow", "Next 7 days", "Next 14 days", "Next 30 days",
                                            "Next 3 months", "Beyond 3 months", "No date", "Waiting", "Deferred"])
        #expect(p.sections.map(\.detail) == [nil, nil, nil, "26–31 Dec", "1–7 Jan", "8–23 Jan", "24 Jan – 24 Mar", "from 25 Mar",
                                             nil, nil, nil])
    }

    @Test("The first and the last day of every default group")
    func boundaries() {
        let expected: [(Int, G)] = [
            (0, .today), (1, .tomorrow), (2, .range1), (7, .range1), (8, .range2), (14, .range2), (15, .range3), (30, .range3),
            (31, .range4), (90, .range4), (91, .beyond), (4000, .beyond),
        ]
        for (offset, group) in expected {
            #expect(plan().group(ItemSchedule(day: day(offset))) == group, "day \(offset)")
            #expect(plan().group(ItemSchedule(due: day(offset))) == group, "due \(offset)")
        }
    }

    @Test("Overdue, a passed do-on day, no date, waiting, deferred, urgent")
    func states() {
        let p = plan()
        #expect(p.group(ItemSchedule(due: day(-1))) == .overdue)
        #expect(p.group(ItemSchedule(day: day(-3))) == .today)
        #expect(p.group(ItemSchedule(day: day(5), due: day(5), overdue: true)) == .overdue)
        #expect(p.group(ItemSchedule()) == .noDate)
        #expect(p.group(ItemSchedule(day: day(3), state: .waiting)) == .waiting)
        #expect(p.group(ItemSchedule(day: day(3), urgent: true, state: .waiting)) == .range1)
        #expect(p.group(ItemSchedule(due: day(-1), state: .waiting)) == .overdue)
        #expect(p.group(ItemSchedule(day: day(3), deferredUntil: .day(day(1)))) == .deferred)
        #expect(p.group(ItemSchedule(day: day(3), urgent: true, deferredUntil: .day(day(1)))) == .range1)
        // The deferral has ended: today's day, or a time that has passed.
        #expect(p.group(ItemSchedule(day: day(3), deferredUntil: .day(day(0)))) == .range1)
        #expect(p.group(ItemSchedule(day: day(3), deferredUntil: .time(now.addingTimeInterval(-60)))) == .range1)
        #expect(p.group(ItemSchedule(day: day(3), deferredUntil: .time(now.addingTimeInterval(60)))) == .deferred)
    }

    /// Every combination of day groups that are off, with several range ends.
    @Test("The day groups have no gap and no overlap, whatever is turned off")
    func partition() {
        let ends = [DateGroupSettings.defaultRanges, [Span(2, .days), Span(3, .days), Span(1, .months), Span(31, .days)],
                    [Span(1, .months), Span(2, .months), Span(6, .months), Span(24, .months)]]
        for ranges in ends {
            for mask in 0..<(1 << G.days.count) {
                let hidden = Set(G.days.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
                let p = plan(DateGroupSettings(ranges: ranges, hidden: hidden))
                let days = p.sections.filter { $0.first != nil }
                #expect(days.first?.first == Int.min && days.last?.last == Int.max)
                for (a, b) in zip(days, days.dropFirst()) { #expect(b.first == a.last! + 1) }
                for offset in [-5, 0, 1, 2, 7, 8, 14, 15, 28, 30, 31, 32, 90, 91, 800] {
                    let holding = days.filter { $0.first! <= offset && offset <= $0.last! }
                    #expect(holding.count == 1)
                    #expect(p.group(ItemSchedule(day: day(offset))) == holding.first?.group)
                }
            }
        }
    }

    @Test("A group that is off gives its tasks to a visible group, and the titles say what the groups hold")
    func hidden() {
        var p = plan(DateGroupSettings(hidden: [.range2]))
        #expect(p.group(ItemSchedule(day: day(10))) == .range3)
        #expect(p.sections.first { $0.group == .range3 }?.detail == "1–23 Jan")
        #expect(p.destination(of: .range2) == "Next 30 days" && p.destination(of: .range3) == nil)

        p = plan(DateGroupSettings(hidden: [.beyond, .noDate]))
        #expect(p.group(ItemSchedule(day: day(400))) == .range4 && p.group(ItemSchedule()) == .range4)
        #expect(p.sections.last { $0.first != nil }?.title == "Next 3 months and later")
        #expect(p.sections.last { $0.first != nil }?.detail == "from 24 Jan, with no date")
        #expect(p.destination(of: .noDate) == "Next 3 months and later")

        p = plan(DateGroupSettings(hidden: [.overdue, .today]))
        #expect(p.group(ItemSchedule(due: day(-4))) == .tomorrow && p.group(ItemSchedule(day: day(0))) == .tomorrow)
        #expect(p.sections[0].title == "Today and tomorrow" && p.sections[0].detail == "with overdue")

        p = plan(DateGroupSettings(hidden: [.range4]))
        #expect(p.sections.first { $0.group == .beyond }?.title == "Beyond 30 days")

        p = plan(DateGroupSettings(hidden: [.waiting, .deferred]))
        #expect(p.group(ItemSchedule(day: day(3), state: .waiting)) == .range1)
        #expect(p.group(ItemSchedule(deferredUntil: .day(day(9)))) == .noDate)

        // Refused by the validator; the tasks still have a group.
        p = plan(DateGroupSettings(hidden: Set(G.allCases)))
        #expect(p.sections.map(\.title) == ["All dates"])
        #expect(p.group(ItemSchedule()) == .beyond && p.group(ItemSchedule(due: day(-9))) == .beyond)
    }

    @Test("Months are calendar months, also at the end of a month")
    func months() {
        let jan31 = WidgetDate.parse("2027-01-31T09:00:00Z")!
        let p = plan(DateGroupSettings(ranges: [Span(7, .days), Span(1, .months), Span(2, .months), Span(1200, .days)]), at: jan31)
        #expect(p.group(ItemSchedule(day: "2027-02-28")) == .range2)
        #expect(p.group(ItemSchedule(day: "2027-03-01")) == .range3)
        #expect(p.group(ItemSchedule(day: "2027-03-31")) == .range3)
        #expect(p.group(ItemSchedule(day: "2027-04-01")) == .range4)
    }

    @Test("A task changes group at local midnight, and a daylight-saving day counts as one day")
    func midnight() {
        let sp = calendar("America/Sao_Paulo")
        let before = WidgetDate.parse("2026-12-24T23:59:59-03:00")!, after = WidgetDate.parse("2026-12-25T00:00:00-03:00")!
        let s = ItemSchedule(due: "2026-12-25")
        #expect(plan(at: before, sp).group(s) == .tomorrow && plan(at: after, sp).group(s) == .today)
        #expect(plan(at: after, sp).group(ItemSchedule(due: "2026-12-24")) == .overdue)
        // New York: 8 March 2026 has 23 hours, 1 November 2026 has 25.
        let ny = calendar("America/New_York")
        for (start, dates) in [("2026-03-07T23:30:00-05:00", ["2026-03-08", "2026-03-14", "2026-03-15"]),
                               ("2026-10-31T23:30:00-04:00", ["2026-11-01", "2026-11-07", "2026-11-08"])] {
            let p = plan(at: WidgetDate.parse(start)!, ny)
            #expect(dates.map { p.group(ItemSchedule(day: $0)) } == [.tomorrow, .range1, .range2])
        }
        // São Paulo: 4 November 2018 started at 01:00.
        let p = plan(at: WidgetDate.parse("2018-11-04T12:00:00-02:00")!, sp)
        #expect(["2018-11-04", "2018-11-05", "2018-11-06", "2018-11-11", "2018-11-12"].map { p.group(ItemSchedule(due: $0)) }
                == [.today, .tomorrow, .range1, .range1, .range2])
    }

    @Test("The days are Gregorian whatever calendar the Mac shows")
    func otherCalendars() {
        let coptic = WidgetDate.parse("2027-09-05T12:00:00Z")!   // near month 13 of the Coptic year
        for id in [Calendar.Identifier.buddhist, .hebrew, .coptic, .japanese, .islamicUmmAlQura] {
            var c = Calendar(identifier: id)
            c.timeZone = utc.timeZone
            #expect(plan(at: now, c).group(ItemSchedule(due: "2026-12-24")) == .today)
            #expect(plan(at: now, c).sections == plan().sections)
            #expect(plan(at: coptic, c).sections == plan(at: coptic).sections)
            let list = LocalList(items: [LocalList.Item(id: "a", title: "a", due: "2026-12-24", createdAt: now)])
            #expect(LocalListWidget.document(widgetId: "w", list: list, now: now, calendar: c)
                    == LocalListWidget.document(widgetId: "w", list: list, now: now, calendar: utc))
        }
    }

    @Test("A count outside the limits, while it is typed, does not stop the preview")
    func typedLimits() {
        for n in [Int.max, Int.min, 0, -1] {
            for unit in Span.Unit.allCases {
                for i in 0..<4 {
                    var s = DateGroupSettings()
                    s.ranges[i] = Span(n, unit)
                    #expect(!s.issues().isEmpty)
                    #expect(plan(s).sections.count == 11)
                }
            }
        }
    }

    @Test("A deferral until a day ends at local midnight in the time zone of the Mac")
    func deferralZone() {
        let s = ItemSchedule(deferredUntil: .day("2026-12-25"))
        let la = calendar("America/Los_Angeles")
        #expect(plan(at: WidgetDate.parse("2026-12-24T23:59:00-08:00")!, la).group(s) == .deferred)
        #expect(plan(at: WidgetDate.parse("2026-12-25T00:00:00-08:00")!, la).group(s) == .noDate)
    }
}

@Suite("Date groups: list")
struct DateGroupListTests {
    @Test("Every item is in the result exactly once, with each group turned off and with all of them turned off")
    func everyItemOnce() {
        var items: [ListPanel.Item] = []
        for n in -3...120 {
            items.append(item("d\(n)", ItemSchedule(day: day(n), due: n % 2 == 0 ? day(n) : nil, urgent: n % 7 == 0,
                                                    state: n % 5 == 0 ? .waiting : .open,
                                                    deferredUntil: n % 11 == 0 ? .day(day(2)) : nil)))
        }
        items += [item("none", ItemSchedule()), item("done", ItemSchedule(state: .done)), item("note", nil)]
        let ids = items.map(\.id).sorted()
        let settings = [DateGroupSettings()] + G.allCases.map { DateGroupSettings(hidden: [$0]) } + [DateGroupSettings(hidden: Set(G.allCases))]
        for s in settings {
            let g = panel(items).grouped(by: plan(s))
            #expect(g.allItems.map(\.id).sorted() == ids)
            #expect(!g.groups.contains { $0.items.isEmpty })
            #expect(Set(g.groups.compactMap(\.key)).count == g.groups.count)
        }
        // Done, then the items without a schedule in the file's group.
        #expect(panel(items).grouped(by: plan()).groups.suffix(2).map(\.title) == ["Done", "From the file"])
    }

    @Test("Inside a group: urgent, then the earliest time, then the file's order; Deferred by the end of the deferral")
    func order() {
        func t(_ s: String) -> Date { WidgetDate.parse(s)! }
        let p = panel([
            item("late", ItemSchedule(day: day(0), at: t("2026-12-24T18:00:00Z"))),
            item("tie1", ItemSchedule(day: day(0))), item("tie2", ItemSchedule(day: day(0))),
            item("early", ItemSchedule(day: day(0), at: t("2026-12-24T10:00:00Z"))),
            item("urgent", ItemSchedule(day: day(0), at: t("2026-12-24T20:00:00Z"), urgent: true)),
            item("def2", ItemSchedule(deferredUntil: .day(day(9)))),
            item("def1", ItemSchedule(day: day(50), deferredUntil: .day(day(4)))),
        ]).grouped(by: plan())
        #expect(p.groups.map { $0.items.map(\.id) } == [["urgent", "tie1", "tie2", "early", "late"], ["def1", "def2"]])
        // Overdue turned off: overdue tasks come before urgent ones.
        let mixed = panel([item("u", ItemSchedule(day: day(0), urgent: true)), item("o", ItemSchedule(due: day(-1)))])
        #expect(mixed.grouped(by: plan(DateGroupSettings(hidden: [.overdue]))).groups.map { $0.items.map(\.id) } == [["o", "u"]])
    }

    @Test("The tag filter keeps the headings, and a file without groupBy keeps its own groups")
    func filterAndOwnGroups() {
        var a = item("a", ItemSchedule(day: day(3))), b = item("b", ItemSchedule(day: day(3)))
        a.tag = "Home"
        b.tag = "Work"
        var p = panel([a, b])
        p.tagFilter = true
        let home = p.grouped(by: plan()).filtered(byTags: ["Home"])
        #expect(home.groups.map(\.id) == ["range-1"] && home.groups[0].detail == "26–31 Dec" && home.allItems.map(\.id) == ["a"])
        p.groupsBySchedule = false
        #expect(p.grouped(by: plan()) == p)
    }

    @Test("The decoder reads the schedule; an unreadable value is a warning and the item stays")
    func decode() {
        let text = #"""
        {"format":"freedesk.widget/1.5","id":"t","title":"T","panel":{"kind":"list","groupBy":"schedule","groups":[{"items":[
          {"id":"1","title":"A","schedule":{"day":"2026-12-26","at":"2026-12-26T09:00:00Z","due":"2026-12-27","urgent":true,
            "overdue":false,"state":"waiting","deferredUntil":"2026-12-25"}},
          {"id":"2","title":"B","schedule":{"day":"soon","state":"new","deferredUntil":"later"}},
          {"id":"3","title":"C","schedule":"x"}]}]}}
        """#
        guard case .valid(let doc, let warnings) = WidgetDecoder.decode(text, expectedId: "t"), case .list(let p)? = doc.panel else {
            Issue.record("not decodable")
            return
        }
        #expect(p.groupsBySchedule)
        #expect(p.allItems.map(\.schedule) == [
            ItemSchedule(day: "2026-12-26", at: WidgetDate.parse("2026-12-26T09:00:00Z"), due: "2026-12-27", urgent: true,
                         state: .waiting, deferredUntil: .day("2026-12-25")),
            ItemSchedule(), nil,
        ])
        #expect(warnings.count == 4, "\(warnings)")
        #expect(p.grouped(by: plan()).allItems.count == 3)
    }

    @Test("The built-in list: the file's facts give the groups of the settings")
    func localList() {
        func i(_ id: String, _ planned: String?, _ status: LocalList.Status = .open, until: String? = nil) -> LocalList.Item {
            LocalList.Item(id: id, title: id, plannedOn: planned, status: status, deferredUntil: until, createdAt: now)
        }
        let list = LocalList(items: [i("a", day(10)), i("b", day(40)), i("c", nil, .waiting), i("d", nil, .deferred, until: day(3)),
                                     i("e", nil, .done)])
        let json = LocalListWidget.document(widgetId: "needs-me", list: list, now: now, calendar: utc)
        guard case .valid(let doc, let warnings) = WidgetDecoder.decode(JSONPrinter.print(json), expectedId: "needs-me"),
              case .list(let p)? = doc.panel else {
            Issue.record("not decodable")
            return
        }
        #expect(warnings.isEmpty)
        // The file already has the default groups.
        #expect(p.groups.map(\.title) == p.grouped(by: plan()).groups.map(\.title))
        let s = DateGroupSettings(ranges: [Span(10, .days), Span(20, .days), Span(40, .days), Span(6, .months)], hidden: [.waiting])
        #expect(p.grouped(by: plan(s)).groups.map(\.title) == ["Next 10 days", "Next 40 days", "No date", "Deferred", "Done"])
    }
}

@Suite("Date groups: settings")
struct DateGroupSettingsTests {
    private func config(_ s: DateGroupSettings) -> FreeDeskConfig {
        var c = FreeDeskConfig.defaults
        c.widgets.custom.append(CustomWidget(id: "needs-me", file: "needs-me.widget.json", dateGroups: s))
        return c
    }

    @Test("The settings are written to config.json and read back; the defaults are not written")
    func roundTrip() throws {
        var s = DateGroupSettings(ranges: [Span(5, .days), Span(12, .days), Span(1, .months), Span(6, .months)],
                                  hidden: [.tomorrow, .waiting], collapsed: [.beyond, .noDate])
        let text = JSONPrinter.print(config(s).json())
        let back = try #require(DocumentLoader.load(FreeDeskConfig.self, text: text).document)
        #expect(back.widgets.custom.last?.dateGroups == s)
        #expect(JSONPrinter.print(back.json()) == text)
        #expect(!JSONPrinter.print(config(.init()).json()).contains("dateGroups"))
        // An invalid order is refused with its place.
        s.ranges[1] = Span(3, .days)
        let c = config(s)
        #expect(ConfigValidator.validate(c).map(\.path.description)
                == ["widgets.custom[\(c.widgets.custom.count - 1)].dateGroups.ranges[1]"])
    }

    @Test("The schema describes the settings")
    func schema() throws {
        let s = DateGroupSettings(ranges: [Span(5, .days), Span(12, .days), Span(1, .months), Span(6, .months)],
                                  hidden: [.tomorrow], collapsed: [.beyond])
        let (schema, _) = try JSONParser.parse(String(decoding: try Data(contentsOf: ConfigSchemaTests.schemaURL), as: UTF8.self))
        #expect(ConfigSchemaTests.undocumented(config(s).json(), schema, schema, "") == [])
    }

    @Test("Problems: the order, the limits, the number of ranges, no day group left")
    func issues() {
        func keys(_ s: DateGroupSettings) -> [String] { s.issues().map { $0.key + ($0.index.map { "[\($0)]" } ?? "") } }
        #expect(keys(.init()) == [])
        #expect(keys(.init(ranges: [Span(1, .days), Span(14, .days), Span(30, .days), Span(1, .months)])) == ["ranges[0]", "ranges[3]"])
        #expect(keys(.init(ranges: [Span(0, .days), Span(14, .days), Span(30, .days), Span(121, .months)])) == ["ranges[0]", "ranges[3]"])
        // A month has 28 to 31 days: the order must hold on every day.
        #expect(keys(.init(ranges: [Span(7, .days), Span(14, .days), Span(28, .days), Span(1, .months)])) == ["ranges[3]"])
        #expect(keys(.init(ranges: [Span(7, .days), Span(27, .days), Span(1, .months), Span(32, .days)])) == [])
        #expect(keys(.init(ranges: [Span(7, .days), Span(27, .days), Span(1, .months), Span(31, .days)])) == ["ranges[3]"])
        #expect(Span(1, .months).possibleDays == 28...31 && Span(3, .months).possibleDays == 89...92)
        #expect(Span(12, .months).possibleDays == 365...366)
        #expect(keys(.init(ranges: [Span(7, .days)])) == ["ranges"])
        #expect(keys(.init(hidden: Set(G.days))) == ["hidden"])
    }

    @Test("The last day group cannot be turned off")
    func lastDayGroup() {
        var s = DateGroupSettings()
        for g in G.allCases { s.setHidden(g, true) }
        #expect(s.visibleDays == [.beyond] && !s.canHide(.beyond) && s.issues().isEmpty)
        s.setHidden(.today, false)
        #expect(s.canHide(.beyond))
    }

    @Test("A clicked group keeps its state until its default changes to the same state")
    func folding() {
        var f = GroupFolding()
        f.toggle("beyond", defaults: [])
        #expect(f.isFolded("beyond", defaults: []))
        f.toggle("beyond", defaults: [])
        #expect(f.clicked.isEmpty)
        f.toggle("today", defaults: [])
        f.defaultsChanged(to: ["today"])
        #expect(f.clicked.isEmpty && f.isFolded("today", defaults: ["today"]))
        f.open(["today", "beyond"], defaults: ["today"])
        #expect(f.clicked == ["today": false])
        let old = GroupFolding(foldedTitles: ["No date", "Later"])
        #expect(old.isFolded("no-date", defaults: []) && old.isFolded("file:Later", defaults: []))
        #expect(!old.isFolded("beyond", defaults: []))
    }
}
