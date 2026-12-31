import Foundation

/// Limits that keep a faulty producer from slowing FreeDesk down. A file over
/// `maxFileBytes` is not read. Over the other limits FreeDesk keeps the first
/// values (the first items, the start of a text) and reports a warning.
public enum WidgetLimits {
    public static let maxFileBytes = 1_048_576
    /// Items of a list or ranked list, over all groups.
    public static let maxItems = 500
    public static let maxGroups = 50
    /// The `tags` of a list (its filter badges).
    public static let maxTags = 100
    /// Titles, labels, values, URLs and every other single-line text.
    public static let maxTextLength = 1_000
    /// `brief` and `note`.
    public static let maxLongTextLength = 4_000
    public static let maxSeries = 1_000
    public static let maxMovers = 20
    public static let maxHourly = 48
    public static let maxReasons = 12
    public static let maxSummaryLines = 6
    /// Parsing stops at these values, before any item or text limit applies,
    /// so a file with an unexpected structure costs bounded work.
    public static let parser = JSONParser.Limits(maxDepth: 16, maxMembersPerObject: 200, maxValues: 100_000)
    /// Temperatures (°C or °F) outside this range are not weather; they are
    /// refused so that drawing never meets an unrepresentable number.
    public static let temperatureRange: ClosedRange<Double> = -150...150
}

/// The result of reading a widget file.
public enum WidgetLoadResult: Equatable, Sendable {
    /// The file is usable. `warnings` lists what FreeDesk ignored or shortened.
    case valid(WidgetDocument, warnings: [ConfigIssue])
    /// FreeDesk cannot show the file; the tile and the panel show the first
    /// error.
    case invalid([ConfigIssue])

    public var document: WidgetDocument? {
        if case .valid(let d, _) = self { return d }
        return nil
    }

    public var errors: [ConfigIssue] {
        if case .invalid(let e) = self { return e }
        return []
    }

    public var warnings: [ConfigIssue] {
        if case .valid(_, let w) = self { return w }
        return []
    }
}

/// Reads and checks a widget file (`freedesk.widget/1`, `docs/widgets.md`).
///
/// - Errors make the whole file unusable: a syntax error, a missing or
///   unknown major `format`, a missing `id` or `title`, an `id` that is not
///   the configured widget's id, a `tile` or `panel` that is not an object or
///   lacks a required value.
/// - Warnings leave the rest of the file usable: an unknown key (a newer
///   minor version can add keys), an item without `id` or `title` (the item
///   is left out), a value of the wrong type in an optional key (ignored), a
///   value over a limit in `WidgetLimits` (shortened).
public enum WidgetDecoder {
    /// Reads the file at `url`. The size is checked before the file is read.
    public static func load(contentsOf url: URL, expectedId: String?) -> WidgetLoadResult {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let size = (attributes?[.size] as? NSNumber)?.intValue, size > WidgetLimits.maxFileBytes {
            return .invalid([ConfigIssue(path: .root, message: tooLargeMessage(size))])
        }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            return .invalid([ConfigIssue(path: .root, message: "cannot read \(url.lastPathComponent)")])
        }
        return decode(data, expectedId: expectedId)
    }

    static func tooLargeMessage(_ size: Int) -> String {
        "the file has \(size) bytes; the limit is \(WidgetLimits.maxFileBytes) bytes"
    }

    public static func decode(_ data: Data, expectedId: String?) -> WidgetLoadResult {
        if data.count > WidgetLimits.maxFileBytes {
            return .invalid([ConfigIssue(path: .root, message: tooLargeMessage(data.count))])
        }
        let value: JSONValue, map: JSONSourceMap
        do {
            (value, map) = try JSONParser.parse(data, limits: WidgetLimits.parser)
        } catch {
            let message = error.isLimit ? "the file is too large to read: \(error.message)" : "JSON syntax error: \(error.message)"
            return .invalid([ConfigIssue(path: .root, message: message, line: error.line)])
        }
        let r = WidgetReading(map: map)
        let document = r.document(value, expectedId: expectedId)
        if let document, r.errors.isEmpty {
            return .valid(document, warnings: r.warnings)
        }
        return .invalid(r.errors.isEmpty
                        ? [ConfigIssue(path: .root, message: "the file is not a widget document")]
                        : r.errors)
    }

    public static func decode(_ text: String, expectedId: String?) -> WidgetLoadResult {
        decode(Data(text.utf8), expectedId: expectedId)
    }
}

/// Parses ISO 8601 times with or without fractional seconds, the two forms
/// producers write.
public enum WidgetDate {
    public static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// Always with milliseconds: two records in the same second (a vote, then
    /// its reason) must keep their order when compared by time.
    public static func string(_ d: Date, timeZone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = timeZone
        return f.string(from: d)
    }
}

// MARK: - Reading

/// The state of one decode: the issues found so far and the source lines.
private final class WidgetReading {
    let map: JSONSourceMap
    var errors: [ConfigIssue] = []
    var warnings: [ConfigIssue] = []

    init(map: JSONSourceMap) { self.map = map }

    func error(_ path: JSONPath, _ message: String) {
        let issue = ConfigIssue(path: path, message: message, line: map.line(for: path))
        if !errors.contains(issue) { errors.append(issue) }
    }

    func warn(_ path: JSONPath, _ message: String) {
        let issue = ConfigIssue(path: path, message: message, line: map.line(for: path))
        if !warnings.contains(issue) { warnings.append(issue) }
    }

    // MARK: Document

    func document(_ value: JSONValue, expectedId: String?) -> WidgetDocument? {
        guard let o = obj(value, .root, required: true) else { return nil }

        guard let formatText = o.requiredString("format") else { return nil }
        guard let version = WidgetFormatVersion(formatString: formatText) else {
            error(JSONPath("format"), "\"\(formatText)\" is not a format name; expected \"\(WidgetFormatVersion.current)\"")
            return nil
        }
        guard WidgetFormatVersion.supportedMajors.contains(version.major) else {
            error(JSONPath("format"), "format version \(version.major) is not supported; this FreeDesk reads "
                  + WidgetFormatVersion.supportedMajors.map { "\(WidgetFormatVersion.prefix)\($0)" }.joined(separator: ", "))
            return nil
        }

        let id = o.requiredString("id")
        if let id, let expectedId, id != expectedId {
            error(JSONPath("id"), "\"\(id)\" is not the id of this widget; the configuration names it \"\(expectedId)\"")
        }
        let title = o.requiredString("title")
        let asOf = o.date("asOf")
        var staleAfter = o.int("staleAfter")
        if let s = staleAfter, s <= 0 {
            warn(JSONPath("staleAfter"), "must be a number of seconds above 0; ignored")
            staleAfter = nil
        }
        let tileValue = o.object("tile").flatMap { self.tile($0) }
        let panelValue = o.object("panel").flatMap { self.panel($0) }
        o.finish()
        guard let id, let title else { return nil }
        return WidgetDocument(version: version, id: id, title: title, asOf: asOf, staleAfter: staleAfter,
                              tile: tileValue, panel: panelValue)
    }

    // MARK: Tile

    func tile(_ o: Obj) -> WidgetTile? {
        guard let kind = o.requiredString("kind") else { return nil }
        let result: WidgetTile?
        switch kind {
        case "text":
            let label = o.string("label")
            let value = o.requiredString("value")
            let level = o.level("level")
            result = value.map { .text(label: label, value: $0, level: level) }
        case "metrics":
            var cells: [WidgetMetric] = []
            if let items = o.requiredList("cells") {
                for (p, v) in items.prefix(WidgetTile.maxMetrics) {
                    guard let c = obj(v, p, required: true) else { continue }
                    if let value = c.requiredString("value") {
                        cells.append(WidgetMetric(label: c.string("label"), value: value, level: c.level("level")))
                    }
                    c.finish()
                }
                if items.count > WidgetTile.maxMetrics {
                    warn(o.path.appending("cells"), "has \(items.count) cells; the tile shows the first \(WidgetTile.maxMetrics)")
                }
                if items.isEmpty { error(o.path.appending("cells"), "needs at least one cell") }
            }
            result = cells.isEmpty ? nil : .metrics(cells)
        case "icon":
            let glyph = o.requiredString("glyph")
            result = glyph.map { .icon(glyph: $0, label: o.string("label"), level: o.level("level")) }
        case "item":
            let label = o.string("label")
            let title = o.requiredString("title")
            let detail = o.string("detail")
            let level = o.level("level")
            result = title.map { .item(label: label, title: $0, detail: detail, level: level) }
        default:
            warn(o.path.appending("kind"), "unknown tile kind \"\(kind)\"; this FreeDesk knows "
                 + WidgetTile.kinds.joined(separator: ", ") + "; the tile shows the title")
            o.acceptAll()
            return .unsupported(kind: kind)
        }
        o.finish()
        return result
    }

    // MARK: Panel

    func panel(_ o: Obj) -> WidgetPanel? {
        guard let kind = o.requiredString("kind") else { return nil }
        let result: WidgetPanel?
        switch kind {
        case "list": result = list(o).map { .list($0) }
        case "ranked-list": result = rankedList(o).map { .rankedList($0) }
        case "summary": result = summary(o).map { .summary($0) }
        case "forecast": result = forecast(o).map { .forecast($0) }
        default:
            warn(o.path.appending("kind"), "unknown panel kind \"\(kind)\"; this FreeDesk knows "
                 + WidgetPanel.kinds.joined(separator: ", "))
            o.acceptAll()
            return .unsupported(kind: kind)
        }
        o.finish()
        return result
    }

    func list(_ o: Obj) -> ListPanel? {
        let header = o.string("header")
        let empty = o.string("empty")
        let note = o.string("note", limit: WidgetLimits.maxLongTextLength)
        let tagFilter = o.bool("tagFilter") ?? false
        let allTags = tagList(o)
        let style = listStyle(o)
        let bodyEmpty = o.string("bodyEmpty")
        let panelActions = actionList(o, limit: ListPanel.maxPanelActions)
        let groupBy = o.string("groupBy")
        if let groupBy, groupBy != "schedule" {
            warn(o.path.appending("groupBy"), "unknown value \"\(groupBy)\"; expected \"schedule\"; the file's groups are used")
        }
        var groups: [ListPanel.Group] = []
        var itemCount = 0, dropped = 0
        var seenIds = Set<String>()
        if let list = o.requiredList("groups") {
            if list.count > WidgetLimits.maxGroups {
                warn(o.path.appending("groups"), "has \(list.count) groups; FreeDesk shows the first \(WidgetLimits.maxGroups)")
            }
            for (gp, gv) in list.prefix(WidgetLimits.maxGroups) {
                guard let g = obj(gv, gp, required: false) else { continue }
                let title = g.string("title")
                var items: [ListPanel.Item] = []
                for (ip, iv) in g.list("items") ?? [] {
                    guard itemCount < WidgetLimits.maxItems else { dropped += 1; continue }
                    guard let item = listItem(iv, ip) else { continue }
                    guard seenIds.insert(item.id).inserted else {
                        warn(ip.appending("id"), "the id \"\(item.id)\" is used by an earlier item; this item is left out")
                        continue
                    }
                    items.append(item)
                    itemCount += 1
                }
                g.finish()
                groups.append(ListPanel.Group(title: title, items: items))
            }
        }
        if dropped > 0 {
            warn(o.path.appending("groups"), "has more than \(WidgetLimits.maxItems) items; FreeDesk shows the first \(WidgetLimits.maxItems)")
        }
        guard o.has("groups") else { return nil }
        return ListPanel(header: header, empty: empty, groups: groups, note: note, tagFilter: tagFilter,
                         style: style, bodyEmpty: bodyEmpty, actions: panelActions, groupsBySchedule: groupBy == "schedule",
                         allTags: allTags)
    }

    /// A list's `tags` (version 1.6): every tag of the producer, each once,
    /// in the file's order. An entry that is not a text is left out with a
    /// warning; a blank one is no tag, as for an item.
    func tagList(_ o: Obj) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for (p, v) in o.list("tags") ?? [] {
            guard case .string(let s) = v else {
                warn(p, "expected a string, found \(v.typeName); ignored")
                continue
            }
            guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            // The same limit as an item's `tag`, so that both stay equal.
            if s.count > WidgetLimits.maxTextLength {
                warn(p, "is \(s.count) characters long; FreeDesk shows the first \(WidgetLimits.maxTextLength)")
            }
            let tag = String(s.prefix(WidgetLimits.maxTextLength))
            guard seen.insert(tag).inserted else { continue }
            guard out.count < WidgetLimits.maxTags else {
                warn(o.path.appending("tags"), "has more than \(WidgetLimits.maxTags) tags; FreeDesk reads the first \(WidgetLimits.maxTags)")
                break
            }
            out.append(tag)
        }
        return out
    }

    /// A list's `style`: `rows` (the default) or `cards`. Another value is
    /// a warning and the list uses `rows`.
    func listStyle(_ o: Obj) -> ListPanel.Style {
        guard let s = o.string("style") else { return .rows }
        guard let style = ListPanel.Style(rawValue: s) else {
            let names = ListPanel.Style.allCases.map(\.rawValue).joined(separator: " or ")
            warn(o.path.appending("style"), "unknown style \"\(s)\"; expected \(names); rows is used")
            return .rows
        }
        return style
    }

    func listItem(_ v: JSONValue, _ p: JSONPath) -> ListPanel.Item? {
        guard let i = obj(v, p, required: false) else { return nil }
        defer { i.finish() }
        let id = i.itemString("id")
        let title = i.itemString("title")
        let version = i.versionString("version")
        let changedAt = i.date("changedAt")
        let meta = i.string("meta")
        let tag = i.string("tag").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let body = i.string("body", limit: WidgetLimits.maxLongTextLength)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let badge = i.object("badge").flatMap { b -> WidgetBadge? in
            defer { b.finish() }
            guard let text = b.optionalRequired("text") else { return nil }
            return WidgetBadge(text: text, level: b.level("level"))
        }
        let open = i.object("open").map { listOpen($0) }
        let actions = actionList(i)
        let schedule = i.optionalObject("schedule").map { itemSchedule($0) }
        guard let id, let title else {
            warn(p, "an item needs an id and a title; this item is left out")
            return nil
        }
        return ListPanel.Item(id: id, version: version, changedAt: changedAt, title: title, meta: meta,
                              badge: badge, openURL: open?.url, openAction: open?.action, actions: actions, tag: tag,
                              body: body, schedule: schedule)
    }

    /// A list item's `schedule`. A value that cannot be read is left out
    /// with a warning; the item stays in the list.
    func itemSchedule(_ o: Obj) -> ItemSchedule {
        defer { o.finish() }
        func day(_ key: String) -> String? {
            guard let s = o.string(key) else { return nil }
            if ItemEditDay.parse(s) != nil { return s }
            warn(o.path.appending(key), "\"\(s)\" is not a day such as 2026-12-05; ignored")
            return nil
        }
        var state = ItemSchedule.State.open
        if let s = o.string("state") {
            if let known = ItemSchedule.State(rawValue: s) {
                state = known
            } else {
                warn(o.path.appending("state"), "unknown state \"\(s)\"; expected open, waiting or done; open is used")
            }
        }
        var until: ItemSchedule.Deferral?
        if let s = o.string("deferredUntil") {
            until = ItemSchedule.Deferral(s)
            if until == nil { warn(o.path.appending("deferredUntil"), "\"\(s)\" is not a day or an ISO 8601 time; ignored") }
        }
        return ItemSchedule(day: day("day"), at: o.date("at"), due: day("due"), overdue: o.bool("overdue") ?? false,
                            urgent: o.bool("urgent") ?? false, state: state, deferredUntil: until)
    }

    /// A list item's `open`: `{ "url" }` or `{ "action" }` (an action id
    /// that `config.json` defines, as for a button). With both, the URL is
    /// used and a warning is logged.
    func listOpen(_ o: Obj) -> (url: URL?, action: String?) {
        defer { o.finish() }
        var action: String?
        if o.has("action") {
            action = o.optionalRequired("action")
            if action == nil { warn(o.path.appending("action"), "expected a non-empty action id; ignored") }
        }
        let u = o.optionalRequired("url").flatMap { url($0, o.path.appending("url")) }
        if u != nil && action != nil {
            warn(o.path, "has both url and action; FreeDesk uses the url")
            return (u, nil)
        }
        return (u, action)
    }

    func openURL(_ o: Obj) -> URL? {
        defer { o.finish() }
        guard let text = o.optionalRequired("url") else { return nil }
        return url(text, o.path.appending("url"))
    }

    func url(_ text: String, _ p: JSONPath) -> URL? {
        guard let u = URL(string: text), let scheme = u.scheme?.lowercased(), !text.contains(" ") else {
            warn(p, "\"\(text)\" is not a URL; the item opens nothing")
            return nil
        }
        // A widget file must not make a click open a local file (which can
        // be a program) or run a script. App URL schemes (for example
        // obsidian://) are allowed: the app decides what they do.
        guard !Self.blockedSchemes.contains(scheme) else {
            warn(p, "\(scheme): URLs are not opened from widget files")
            return nil
        }
        return u
    }

    func actionList(_ o: Obj, limit: Int = WidgetItemAction.maxPerItem) -> [WidgetItemAction] {
        guard let list = o.list("actions") else { return [] }
        if list.count > limit {
            warn(o.path.appending("actions"), "has \(list.count) actions; FreeDesk shows the first \(limit)")
        }
        var out: [WidgetItemAction] = []
        for (p, v) in list.prefix(limit) {
            guard let a = obj(v, p, required: false) else { continue }
            defer { a.finish() }
            guard let id = a.optionalRequired("id"), let label = a.optionalRequired("label") else {
                warn(p, "an action needs an id and a label; it is left out")
                continue
            }
            let edit = a.optionalObject("edit").flatMap { itemEditor($0) }
            out.append(WidgetItemAction(id: id, label: label, dismiss: a.bool("dismiss") ?? false, edit: edit))
        }
        return out
    }

    /// A button's `edit` (version 1.3): `fields`, 1 to 4 of `{ "key",
    /// "label", "kind", "value" }`. A field with a problem is left out with
    /// a warning; an editor without a usable field is left out, and the
    /// button then runs its action at once.
    func itemEditor(_ o: Obj) -> ItemEditor? {
        defer { o.finish() }
        guard let list = o.list("fields") else {
            warn(o.path, "an editor needs a list of fields; the button runs its action without an editor")
            return nil
        }
        if list.count > ItemEditor.maxFields {
            warn(o.path.appending("fields"), "has \(list.count) fields; FreeDesk shows the first \(ItemEditor.maxFields)")
        }
        var fields: [ItemEditor.Field] = []
        for (p, v) in list.prefix(ItemEditor.maxFields) {
            guard let f = obj(v, p, required: false) else { continue }
            defer { f.finish() }
            guard let key = f.optionalRequired("key"), let label = f.optionalRequired("label") else {
                warn(p, "a field needs a key and a label; it is left out")
                continue
            }
            guard ItemEditor.isValidKey(key) else {
                warn(p.appending("key"), "\"\(key)\" is not a valid key (1 to \(ItemEditor.maxKeyLength) of A-Z a-z 0-9 _ -); the field is left out")
                continue
            }
            guard !fields.contains(where: { $0.key == key }) else {
                warn(p.appending("key"), "\"\(key)\" is used by an earlier field; this field is left out")
                continue
            }
            let kindName = f.string("kind") ?? ItemEditor.Field.Kind.date.rawValue
            guard let kind = ItemEditor.Field.Kind(rawValue: kindName) else {
                let names = ItemEditor.Field.Kind.allCases.map(\.rawValue).joined(separator: ", ")
                warn(p.appending("kind"), "unknown kind \"\(kindName)\"; expected \(names); the field is left out")
                continue
            }
            var value = f.string("value")
            if let s = value, ItemEditDay.parse(s) == nil {
                warn(p.appending("value"), "\"\(s)\" is not a day such as 2026-12-05; the field opens empty")
                value = nil
            }
            fields.append(ItemEditor.Field(key: key, label: label, kind: kind, value: value))
        }
        guard !fields.isEmpty else {
            warn(o.path, "an editor without a usable field is left out; the button runs its action without an editor")
            return nil
        }
        return ItemEditor(fields: fields)
    }

    func rankedList(_ o: Obj) -> RankedListPanel? {
        let header = o.string("header")
        let brief = o.string("brief", limit: WidgetLimits.maxLongTextLength)
        let caption = o.string("caption")
        var reasons: [RankedListPanel.Reason] = []
        if let list = o.list("reasons") {
            if list.count > WidgetLimits.maxReasons {
                warn(o.path.appending("reasons"), "has \(list.count) reasons; FreeDesk shows the first \(WidgetLimits.maxReasons)")
            }
            for (p, v) in list.prefix(WidgetLimits.maxReasons) {
                guard let r = obj(v, p, required: false) else { continue }
                defer { r.finish() }
                guard let key = r.optionalRequired("key"), let label = r.optionalRequired("label") else {
                    warn(p, "a reason needs a key and a label; it is left out")
                    continue
                }
                reasons.append(.init(key: key, label: label, freeText: r.bool("freeText") ?? false))
            }
        }
        var items: [RankedListPanel.Item] = []
        var seenIds = Set<String>()
        if let list = o.requiredList("items") {
            if list.count > WidgetLimits.maxItems {
                warn(o.path.appending("items"), "has \(list.count) items; FreeDesk shows the first \(WidgetLimits.maxItems)")
            }
            for (p, v) in list.prefix(WidgetLimits.maxItems) {
                guard let item = rankedItem(v, p) else { continue }
                guard seenIds.insert(item.id).inserted else {
                    warn(p.appending("id"), "the id \"\(item.id)\" is used by an earlier item; this item is left out")
                    continue
                }
                items.append(item)
            }
        }
        guard o.has("items") else { return nil }
        return RankedListPanel(header: header, brief: brief, caption: caption, reasons: reasons, items: items)
    }

    func rankedItem(_ v: JSONValue, _ p: JSONPath) -> RankedListPanel.Item? {
        guard let i = obj(v, p, required: false) else { return nil }
        defer { i.finish() }
        let id = i.itemString("id")
        let title = i.itemString("title")
        var vote = i.int("vote") ?? 0
        if ![-1, 0, 1].contains(vote) {
            warn(p.appending("vote"), "must be 1, -1 or 0; read as 0")
            vote = 0
        }
        let item = RankedListPanel.Item(
            id: id ?? "", title: title ?? "", source: i.string("source"),
            openURL: i.object("open").flatMap { openURL($0) }, publishedAt: i.date("publishedAt"),
            why: i.string("why"), vote: vote, voteReason: i.string("voteReason"),
            voteNote: i.string("voteNote", limit: WidgetLimits.maxLongTextLength), opened: i.bool("opened") ?? false)
        guard id != nil, title != nil else {
            warn(p, "an item needs an id and a title; this item is left out")
            return nil
        }
        return item
    }

    func summary(_ o: Obj) -> SummaryPanel? {
        let header = o.string("header")
        var style = NumberStyle.plain
        if let n = o.object("number") {
            style.currency = n.string("currency")
            if let c = style.currency, !(c.count == 3 && c.allSatisfy({ $0.isLetter && $0.isASCII })) {
                warn(n.path.appending("currency"), "\"\(c)\" is not a 3-letter currency code; numbers are shown without a currency")
                style.currency = nil
            }
            style.locale = n.string("locale")
            if let d = n.int("fractionDigits") {
                if (0...6).contains(d) { style.fractionDigits = d }
                else { warn(n.path.appending("fractionDigits"), "must be from 0 to 6; 0 is used") }
            }
            n.finish()
        }
        let value = o.requiredNumber("value")
        let delta = o.object("delta").flatMap { d -> SummaryPanel.Delta? in
            defer { d.finish() }
            guard let abs = d.number("abs") else {
                warn(d.path.appending("abs"), "missing; the change is not shown")
                return nil
            }
            return .init(abs: abs, pct: d.number("pct"))
        }
        var lines: [SummaryPanel.Line] = []
        for (p, v) in (o.list("lines") ?? []).prefix(WidgetLimits.maxSummaryLines) {
            guard let l = obj(v, p, required: false) else { continue }
            defer { l.finish() }
            guard let label = l.optionalRequired("label"), let value = l.number("value") else {
                warn(p, "a line needs a label and a value; it is left out")
                continue
            }
            lines.append(.init(label: label, value: value))
        }
        let series = numbers(o, "series", limit: WidgetLimits.maxSeries)
        var movers: [SummaryPanel.Mover] = []
        for (p, v) in (o.list("movers") ?? []).prefix(WidgetLimits.maxMovers) {
            guard let m = obj(v, p, required: false) else { continue }
            defer { m.finish() }
            guard let name = m.optionalRequired("name"), let abs = m.number("deltaAbs"), let pct = m.number("deltaPct") else {
                warn(p, "a mover needs a name, deltaAbs and deltaPct; it is left out")
                continue
            }
            movers.append(.init(name: name, deltaAbs: abs, deltaPct: pct))
        }
        guard let value else { return nil }
        return SummaryPanel(header: header, number: style, value: value, delta: delta, lines: lines,
                            series: series, movers: movers)
    }

    func numbers(_ o: Obj, _ key: String, limit: Int) -> [Double] {
        guard let list = o.list(key) else { return [] }
        if list.count > limit { warn(o.path.appending(key), "has \(list.count) values; FreeDesk uses the last \(limit)") }
        var out: [Double] = []
        for (p, v) in list.suffix(limit) {
            guard let d = Self.double(v) else {
                warn(p, "expected a number, found \(v.typeName); the list is not shown")
                return []
            }
            out.append(d)
        }
        return out
    }

    func forecast(_ o: Obj) -> ForecastPanel? {
        let header = o.string("header")
        var unit = ForecastPanel.TemperatureUnit.c
        if let u = o.string("unit") {
            if let parsed = ForecastPanel.TemperatureUnit(rawValue: u) { unit = parsed }
            else { warn(o.path.appending("unit"), "\"\(u)\" is not C or F; C is used") }
        }
        let current = o.requiredObject("current").flatMap { c -> ForecastPanel.Current? in
            defer { c.finish() }
            var temperature = c.requiredNumber("temperature")
            if let t = temperature, !WidgetLimits.temperatureRange.contains(t) {
                error(c.path.appending("temperature"), Self.temperatureMessage(t))
                temperature = nil
            }
            let condition = c.requiredCondition("condition")
            let feels = optionalTemperature(c, "feelsLike")
            guard let temperature, let condition else { return nil }
            return .init(temperature: temperature, feelsLike: feels, condition: condition,
                         label: c.string("label"))
        }
        var hours: [ForecastPanel.Hour] = []
        if let list = o.list("hourly") {
            if list.count > WidgetLimits.maxHourly {
                warn(o.path.appending("hourly"), "has \(list.count) hours; FreeDesk uses the first \(WidgetLimits.maxHourly)")
            }
            for (p, v) in list.prefix(WidgetLimits.maxHourly) {
                guard let h = obj(v, p, required: false) else { continue }
                defer { h.finish() }
                guard let label = h.optionalRequired("label"), let t = h.number("temperature"),
                      let cText = h.optionalRequired("condition") else {
                    warn(p, "an hour needs a label, a temperature and a condition; it is left out")
                    continue
                }
                guard WidgetLimits.temperatureRange.contains(t) else {
                    warn(p.appending("temperature"), Self.temperatureMessage(t) + "; the hour is left out")
                    continue
                }
                guard let c = WeatherCondition(rawValue: cText) else {
                    warn(p.appending("condition"), Self.conditionMessage(cText) + "; the hour is left out")
                    continue
                }
                hours.append(.init(label: label, temperature: t, condition: c))
            }
        }
        let high = optionalTemperature(o, "high"), low = optionalTemperature(o, "low")
        guard let current else { return nil }
        return ForecastPanel(header: header, unit: unit, current: current, high: high, low: low, hourly: hours)
    }

    /// An optional temperature; outside `WidgetLimits.temperatureRange` it is
    /// ignored with a warning.
    func optionalTemperature(_ o: Obj, _ key: String) -> Double? {
        guard let t = o.number(key) else { return nil }
        guard WidgetLimits.temperatureRange.contains(t) else {
            warn(o.path.appending(key), Self.temperatureMessage(t) + "; ignored")
            return nil
        }
        return t
    }

    static func temperatureMessage(_ t: Double) -> String {
        "\(t) is not a temperature; expected \(Int(WidgetLimits.temperatureRange.lowerBound)) to \(Int(WidgetLimits.temperatureRange.upperBound))"
    }

    static let blockedSchemes: Set<String> = ["file", "javascript", "data", "vbscript"]

    static func conditionMessage(_ text: String) -> String {
        "unknown condition \"\(text)\"; expected one of " + WeatherCondition.allCases.map(\.rawValue).joined(separator: ", ")
    }

    // MARK: Values

    func obj(_ v: JSONValue, _ p: JSONPath, required: Bool) -> Obj? {
        guard case .object(let o) = v else {
            if required { error(p, "expected an object, found \(v.typeName)") }
            else { warn(p, "expected an object, found \(v.typeName); left out") }
            return nil
        }
        return Obj(o, path: p, reading: self)
    }

    static func double(_ v: JSONValue) -> Double? {
        switch v {
        case .int(let i): return Double(i)
        case .double(let d) where d.isFinite: return d
        default: return nil
        }
    }
}

/// Reads the members of one object. A missing optional key gives `nil`; a
/// wrong type gives `nil` and a warning; a missing or wrong required key
/// gives `nil` and an error. `finish()` warns about keys no read asked for.
private final class Obj {
    let path: JSONPath
    private let object: JSONObject
    private unowned let r: WidgetReading
    private var known: [String] = []
    private var acceptsAll = false

    init(_ object: JSONObject, path: JSONPath, reading: WidgetReading) {
        self.object = object
        self.path = path
        r = reading
    }

    func has(_ key: String) -> Bool { object[key] != nil }

    private func raw(_ key: String) -> JSONValue? {
        known.append(key)
        guard let v = object[key] else { return nil }
        if case .null = v { return nil }
        return v
    }

    private func clip(_ s: String, _ key: String, _ limit: Int) -> String {
        guard s.count > limit else { return s }
        r.warn(path.appending(key), "is \(s.count) characters long; FreeDesk shows the first \(limit)")
        return String(s.prefix(limit))
    }

    /// An optional string.
    func string(_ key: String, limit: Int = WidgetLimits.maxTextLength) -> String? {
        guard let v = raw(key) else { return nil }
        guard case .string(let s) = v else {
            r.warn(path.appending(key), "expected a string, found \(v.typeName); ignored")
            return nil
        }
        return clip(s, key, limit)
    }

    /// A string the document needs; a problem is an error.
    func requiredString(_ key: String) -> String? {
        guard let v = raw(key) else {
            r.error(path.appending(key), "missing; expected a string")
            return nil
        }
        guard case .string(let s) = v, !s.isEmpty else {
            r.error(path.appending(key), "expected a non-empty string, found \(v.typeName == "a string" ? "an empty string" : v.typeName)")
            return nil
        }
        return clip(s, key, WidgetLimits.maxTextLength)
    }

    /// A string an optional part needs; a problem is a warning (the caller
    /// leaves the part out).
    func optionalRequired(_ key: String) -> String? {
        guard let v = raw(key), case .string(let s) = v, !s.isEmpty else { return nil }
        return clip(s, key, WidgetLimits.maxTextLength)
    }

    /// An item's `id` or `title`: a string, or a number written as text.
    func itemString(_ key: String) -> String? {
        guard let v = raw(key) else { return nil }
        switch v {
        case .string(let s) where !s.isEmpty: return clip(s, key, WidgetLimits.maxTextLength)
        case .int(let i): return String(i)
        default:
            r.warn(path.appending(key), "expected a non-empty string, found \(v.typeName)")
            return nil
        }
    }

    /// `version`: any string or number; passed to actions as text.
    func versionString(_ key: String) -> String? {
        guard let v = raw(key) else { return nil }
        switch v {
        case .string(let s): return clip(s, key, WidgetLimits.maxTextLength)
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        default:
            r.warn(path.appending(key), "expected a string or a number, found \(v.typeName); ignored")
            return nil
        }
    }

    func int(_ key: String) -> Int? {
        guard let v = raw(key) else { return nil }
        guard let i = ObjectReader.intValue(v) else {
            r.warn(path.appending(key), "expected a whole number, found \(v.typeName); ignored")
            return nil
        }
        return i
    }

    func number(_ key: String) -> Double? {
        guard let v = raw(key) else { return nil }
        guard let d = WidgetReading.double(v) else {
            r.warn(path.appending(key), "expected a number, found \(v.typeName); ignored")
            return nil
        }
        return d
    }

    func requiredNumber(_ key: String) -> Double? {
        guard let v = raw(key) else {
            r.error(path.appending(key), "missing; expected a number")
            return nil
        }
        guard let d = WidgetReading.double(v) else {
            r.error(path.appending(key), "expected a number, found \(v.typeName)")
            return nil
        }
        return d
    }

    func bool(_ key: String) -> Bool? {
        guard let v = raw(key) else { return nil }
        guard case .bool(let b) = v else {
            r.warn(path.appending(key), "expected true or false, found \(v.typeName); ignored")
            return nil
        }
        return b
    }

    func date(_ key: String) -> Date? {
        guard let v = raw(key) else { return nil }
        guard case .string(let s) = v, let d = WidgetDate.parse(s) else {
            r.warn(path.appending(key), "expected an ISO 8601 time such as 2026-12-03T21:00:00-03:00; ignored")
            return nil
        }
        return d
    }

    func level(_ key: String) -> WidgetLevel? {
        guard let s = string(key) else { return nil }
        guard let l = WidgetLevel(rawValue: s) else {
            r.warn(path.appending(key), "unknown level \"\(s)\"; expected ok, warn or bad; ignored")
            return nil
        }
        return l
    }

    func requiredCondition(_ key: String) -> WeatherCondition? {
        guard let s = requiredString(key) else { return nil }
        guard let c = WeatherCondition(rawValue: s) else {
            r.error(path.appending(key), WidgetReading.conditionMessage(s))
            return nil
        }
        return c
    }

    func object(_ key: String) -> Obj? {
        guard let v = raw(key) else { return nil }
        return r.obj(v, path.appending(key), required: true)
    }

    /// An optional object; a value of another type is a warning.
    func optionalObject(_ key: String) -> Obj? {
        guard let v = raw(key) else { return nil }
        return r.obj(v, path.appending(key), required: false)
    }

    func requiredObject(_ key: String) -> Obj? {
        guard let v = raw(key) else {
            r.error(path.appending(key), "missing; expected an object")
            return nil
        }
        return r.obj(v, path.appending(key), required: true)
    }

    /// An optional list with each value's path.
    func list(_ key: String) -> [(JSONPath, JSONValue)]? {
        guard let v = raw(key) else { return nil }
        guard case .array(let items) = v else {
            r.warn(path.appending(key), "expected a list, found \(v.typeName); ignored")
            return nil
        }
        let p = path.appending(key)
        return items.enumerated().map { (p.appending($0.offset), $0.element) }
    }

    func requiredList(_ key: String) -> [(JSONPath, JSONValue)]? {
        guard let v = raw(key) else {
            r.error(path.appending(key), "missing; expected a list")
            return nil
        }
        guard case .array(let items) = v else {
            r.error(path.appending(key), "expected a list, found \(v.typeName)")
            return nil
        }
        let p = path.appending(key)
        return items.enumerated().map { (p.appending($0.offset), $0.element) }
    }

    /// Keys of a part this FreeDesk does not read (an unknown kind) are not
    /// reported one by one.
    func acceptAll() { acceptsAll = true }

    func finish() {
        guard !acceptsAll else { return }
        for key in object.keys where !known.contains(key) {
            var message = "unknown key \"\(key)\"; ignored"
            if let near = ObjectReader.closest(to: key, in: known) { message += " (did you mean \"\(near)\"?)" }
            r.warn(path.appending(key), message)
        }
    }
}
