import Foundation

/// The widget document FreeDesk writes for a local list: the same panel as
/// the "Needs me" producer of a Nucleus setup (cards, the category as the
/// tag, the description as the body, "✓ Done" and "When"), plus an "Edit"
/// button, a "+ Add" button above the list, and a Done group from which an
/// item can be reopened.
///
/// Each item carries its `schedule` and the panel has `groupBy: "schedule"`,
/// so the panel shows the date groups chosen in Settings. The groups in the
/// file are the default date groups (`DateGroupPlan`), then Done.
public enum LocalListWidget {
    public struct Facts: Equatable {
        /// Days from today to the item's day; `nil` without a day.
        public var dayOffset: Int?
        /// Days since the deadline; > 0 only when overdue.
        public var daysOverdue: Int
        public var overdue: Bool { daysOverdue > 0 }
    }

    static func offset(_ day: String?, today: Date, calendar: Calendar) -> Int? {
        guard let day, let d = ItemEditDay.date(day, calendar: calendar) else { return nil }
        let start = calendar.startOfDay(for: today)
        return calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: d)).day
    }

    public static func facts(_ item: LocalList.Item, now: Date, calendar: Calendar) -> Facts {
        let planned = offset(item.plannedOn, today: now, calendar: calendar)
        let due = offset(item.due, today: now, calendar: calendar)
        let candidates = [planned, due].compactMap { $0 }
        return Facts(dayOffset: candidates.min(), daysOverdue: max(0, -(due ?? 0)))
    }

    /// The facts by which FreeDesk groups the item.
    static func schedule(_ item: LocalList.Item) -> ItemSchedule {
        // The text order of `YYYY-MM-DD` days is their date order.
        ItemSchedule(day: [item.plannedOn, item.due].compactMap { $0 }.min(), due: item.due,
                     state: item.status == .done ? .done : item.status == .waiting ? .waiting : .open,
                     deferredUntil: item.status == .deferred ? item.deferredUntil.map { .day($0) } : nil)
    }

    private static func json(_ s: ItemSchedule) -> JSONValue {
        var o = JSONObject()
        if let d = s.day { o["day"] = .string(d) }
        if let d = s.due { o["due"] = .string(d) }
        if s.state != .open { o["state"] = .string(s.state.rawValue) }
        if case .day(let d)? = s.deferredUntil { o["deferredUntil"] = .string(d) }
        return .object(o)
    }

    /// "5 Dec" for a day.
    static func short(_ day: String, calendar: Calendar) -> String {
        guard let p = ItemEditDay.parse(day) else { return day }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(p.day) \(months[p.month - 1])"
    }

    /// "today", "tomorrow", "do 7 Dec" / "due 7 Dec", "overdue 3 d"; `nil`
    /// without a day.
    public static func whenText(_ item: LocalList.Item, now: Date, calendar: Calendar) -> String? {
        let f = facts(item, now: now, calendar: calendar)
        if f.overdue { return "overdue \(f.daysOverdue) d" }
        guard let d = f.dayOffset else { return nil }
        if d <= 0 { return "today" }
        if d == 1 { return "tomorrow" }
        let due = offset(item.due, today: now, calendar: calendar)
        if let day = (due == d ? item.due : item.plannedOn) ?? item.due {
            return "\(due == d ? "due" : "do") \(short(day, calendar: calendar))"
        }
        return nil
    }

    /// `group`: `nil` for a done item.
    static func meta(_ item: LocalList.Item, group: DateGroupSettings.Group?, now: Date, calendar: Calendar) -> String {
        var parts: [String] = []
        if let p = item.plannedOn { parts.append("do \(short(p, calendar: calendar))") }
        if let d = item.due { parts.append("due \(short(d, calendar: calendar))") }
        let f = facts(item, now: now, calendar: calendar)
        if f.overdue { parts.append("overdue \(f.daysOverdue) d") }
        if item.status == .waiting { parts.append("waiting") }
        if item.status == .deferred, let u = item.deferredUntil, group == .deferred || f.overdue {
            parts.append("deferred until \(short(u, calendar: calendar))")
        }
        if item.status == .done, let at = item.doneAt {
            parts.append("done \(short(ItemEditDay.string(from: at, calendar: calendar), calendar: calendar))")
        }
        return parts.joined(separator: " · ")
    }

    static func itemJSON(_ item: LocalList.Item, group: DateGroupSettings.Group?, now: Date, calendar: Calendar) -> JSONValue {
        var o = JSONObject([("id", .string(item.id)), ("version", .string(item.version)),
                            ("changedAt", .string(LocalList.timestamp(item.updatedAt))), ("title", .string(item.title))])
        let m = meta(item, group: group, now: now, calendar: calendar)
        if !m.isEmpty { o["meta"] = .string(m) }
        if let t = item.tag { o["tag"] = .string(t) }
        if let b = item.body { o["body"] = .string(b) }
        o["schedule"] = json(schedule(item))
        if group == .overdue { o["badge"] = .object(JSONObject([("text", .string("overdue")), ("level", .string("bad"))])) }
        func button(_ a: LocalListAction, _ label: String) -> JSONValue {
            .object(JSONObject([("id", .string(a.rawValue)), ("label", .string(label))]))
        }
        if item.status == .done {
            o["actions"] = .array([button(.reopen, "Reopen"), button(.edit, "Edit")])
        } else {
            let field: (String, String, String?) -> JSONValue = { key, label, value in
                .object(JSONObject([("key", .string(key)), ("label", .string(label)), ("kind", .string("date")),
                                    ("value", value.map { .string($0) } ?? .null)]))
            }
            o["actions"] = .array([
                button(.done, "✓ Done"),
                .object(JSONObject([("id", .string(LocalListAction.when.rawValue)), ("label", .string("When")),
                                    ("edit", .object(JSONObject([("fields", .array([
                                        field("planned", "Do on", item.plannedOn), field("due", "Deadline", item.due),
                                    ]))])))])),
                button(.edit, "Edit"),
            ])
        }
        return .object(o)
    }

    /// The size a written widget file may have: FreeDesk's read limit with
    /// room for the parts that change between writes (times).
    public static let byteLimit = WidgetLimits.maxFileBytes - 16 * 1024

    public static func byteCount(_ doc: JSONValue) -> Int { JSONPrinter.print(doc).utf8.count + 1 }

    /// A refusal for a list whose full widget would be over `byteLimit`
    /// (the add or edit that made it so is not saved).
    public static func sizeRefusal(widgetId: String, list: LocalList, now: Date = Date(),
                                   calendar: Calendar = .current) -> LocalList.EditError? {
        let bytes = byteCount(document(widgetId: widgetId, list: list, now: now, calendar: calendar))
        return bytes > byteLimit ? .tooLarge(bytes: bytes, limit: byteLimit) : nil
    }

    /// The document to write: the full one when it is under `byteLimit`;
    /// else without the descriptions; else also without the done items.
    /// Every smaller form keeps "+ Add" and each item's buttons, so the list
    /// can still be edited, and says in its note what is left out. A list
    /// can only get this large by a hand edit of the file.
    public static func fittingDocument(widgetId: String, list: LocalList, error: String? = nil,
                                       now: Date, calendar: Calendar = .current) -> JSONValue {
        let full = document(widgetId: widgetId, list: list, error: error, now: now, calendar: calendar)
        if byteCount(full) <= byteLimit { return full }
        let noBodies = document(widgetId: widgetId, list: list, error: error, now: now, calendar: calendar, bodies: false,
                                sizeNote: "The list is too large for the widget file: descriptions are not shown here (Edit shows them).")
        if byteCount(noBodies) <= byteLimit { return noBodies }
        return document(widgetId: widgetId, list: list, error: error, now: now, calendar: calendar, bodies: false, doneItems: false,
                        sizeNote: "The list is too large for the widget file: descriptions and done items are not shown. Delete done items in needs-me.list.json or with Edit › Delete.")
    }

    /// The widget document for `list`. `title` is the panel title; an
    /// `error` (the list file cannot be read) replaces the list with the
    /// message, and FreeDesk does not write the list file meanwhile.
    /// `bodies` and `doneItems` false leave those out (`fittingDocument`).
    public static func document(widgetId: String, title: String = "Needs me", list: LocalList, error: String? = nil,
                                now: Date, calendar: Calendar = .current, bodies: Bool = true, doneItems: Bool = true,
                                sizeNote: String? = nil) -> JSONValue {
        // The default groups, whatever Settings says: the counts and the tile
        // do not depend on how the panel is grouped.
        let plan = DateGroupPlan(now: now, calendar: calendar)
        var byGroup: [DateGroupSettings.Group: [LocalList.Item]] = [:]
        var doneList: [LocalList.Item] = []
        // The oldest first; the order of equal tasks in every group.
        for var item in list.items.sorted(by: { $0.createdAt < $1.createdAt }) {
            if !bodies { item.body = nil }
            if item.status == .done {
                if doneItems { doneList.append(item) }
            } else {
                byGroup[plan.group(schedule(item)), default: []].append(item)
            }
        }
        // Done: the latest first.
        doneList.sort { ($0.doneAt ?? $0.updatedAt) > ($1.doneAt ?? $1.updatedAt) }
        func groupJSON(_ title: String, _ items: [LocalList.Item], _ group: DateGroupSettings.Group?) -> JSONValue {
            .object(JSONObject([("title", .string(title)),
                                ("items", .array(items.map { itemJSON($0, group: group, now: now, calendar: calendar) }))]))
        }
        var groups: [JSONValue] = plan.sections.compactMap { section in
            guard let items = byGroup[section.group] else { return nil }
            return groupJSON(section.title, plan.ordered(items.map { ($0, schedule($0)) }, in: section.group), section.group)
        }
        if !doneList.isEmpty { groups.append(groupJSON("Done", doneList, nil)) }
        let active = byGroup.filter { $0.key != .waiting && $0.key != .deferred }.flatMap(\.value)
        let overdue = byGroup[.overdue]?.count ?? 0
        let waiting = byGroup[.waiting]?.count ?? 0
        let deferred = byGroup[.deferred]?.count ?? 0
        let done = doneList.count
        var header = "\(active.count) open · \(overdue) overdue"
        if waiting > 0 { header += " · \(waiting) waiting" }
        if deferred > 0 { header += " · \(deferred) deferred" }
        if done > 0 { header += " · \(done) done" }

        let label = "\(title) · \(active.count)"
        var tile = JSONObject([("kind", .string("item")), ("label", .string(label))])
        if error != nil {
            tile["title"] = .string("The list file cannot be read")
            tile["level"] = .string("bad")
        } else if let first = pressing(active, now: now, calendar: calendar) {
            tile["title"] = .string(first.title)
            if let w = whenText(first, now: now, calendar: calendar) { tile["detail"] = .string(w) }
            let f = facts(first, now: now, calendar: calendar)
            if f.overdue { tile["level"] = .string("bad") } else if let d = f.dayOffset, d <= 0 { tile["level"] = .string("warn") }
        } else {
            tile["title"] = .string("Nothing needs you")
        }

        let panel = JSONObject([
            ("kind", .string("list")), ("style", .string("cards")), ("groupBy", .string("schedule")), ("bodyEmpty", .string("No description")),
            ("header", .string(error == nil ? header : "list file error")), ("tagFilter", .bool(true)),
            ("empty", .string(error ?? "Nothing on the list. Click + Add to add an item.")),
            ("actions", .array(error == nil ? [.object(JSONObject([("id", .string(LocalListAction.add.rawValue)),
                                                                   ("label", .string("+ Add"))]))] : [])),
            ("groups", .array(error == nil ? groups : [])),
            ("note", .string(error.map { _ in
                "FreeDesk does not change the file while it cannot read it. Correct it or move it away; the list then shows again."
            } ?? ((sizeNote.map { $0 + " " } ?? "")
                  + "FreeDesk keeps this list in \(widgetId).list.json in its support folder. Done items stay in the Done group, where Reopen puts them back; Edit › Delete removes an item."))),
        ])
        return .object(JSONObject([
            ("format", .string("freedesk.widget/1.5")), ("id", .string(widgetId)), ("title", .string(title)),
            ("asOf", .string(LocalList.timestamp(now))), ("tile", .object(tile)), ("panel", .object(panel)),
        ]))
    }

    /// The item the tile shows: the most days overdue first, then the
    /// earliest day; items without a day last.
    static func pressing(_ items: [LocalList.Item], now: Date, calendar: Calendar) -> LocalList.Item? {
        items.min { a, b in
            let fa = facts(a, now: now, calendar: calendar), fb = facts(b, now: now, calendar: calendar)
            if fa.daysOverdue != fb.daysOverdue { return fa.daysOverdue > fb.daysOverdue }
            let da = fa.dayOffset ?? Int.max, db = fb.dayOffset ?? Int.max
            if da != db { return da < db }
            return a.createdAt < b.createdAt
        }
    }
}
