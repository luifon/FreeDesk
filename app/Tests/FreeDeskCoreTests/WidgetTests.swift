import Foundation
import Testing
@testable import FreeDeskCore

/// A synthetic widget example committed in `docs/examples/`.
func widgetExample(_ name: String) throws -> Data {
    try Data(contentsOf: exampleConfigURL.deletingLastPathComponent().appendingPathComponent(name))
}

func date(_ s: String) -> Date { WidgetDate.parse(s)! }

/// A minimal valid document with `body` added to its top-level members.
func widgetText(_ body: String = "", id: String = "w") -> String {
    #"{"format": "freedesk.widget/1", "id": "\#(id)", "title": "W"\#(body.isEmpty ? "" : ", " + body)}"#
}

@Suite("Widget format: examples")
struct WidgetExampleTests {
    @Test("The list example decodes with its groups, items and actions")
    func list() throws {
        let r = WidgetDecoder.decode(try widgetExample("example-tasks.widget.example.json"), expectedId: "tasks")
        let d = try #require(r.document, "\(r.errors)")
        #expect(r.warnings.isEmpty)
        #expect(d.version == WidgetFormatVersion(major: 1, minor: 0))
        #expect(d.asOf == date("2026-12-03T21:00:00-03:00"))
        #expect(d.staleAfter == 300)
        #expect(d.tile == .text(label: "Tasks", value: "3 open · 1 urgent", level: .warn))
        guard case .list(let p)? = d.panel else { Issue.record("not a list: \(String(describing: d.panel))"); return }
        #expect(p.header == "3 open · 1 urgent · 0 overdue")
        #expect(p.groups.map(\.title) == ["Thu 4 Dec", "No date"])
        let first = p.groups[0].items[0]
        #expect(first.id == "42")
        #expect(first.version == "2026-12-03T18:00:00Z")
        #expect(first.badge == WidgetBadge(text: "urgent", level: .bad))
        #expect(first.openURL == URL(string: "https://example.com/tasks/42"))
        #expect(first.actions == [WidgetItemAction(id: "tasks.done", label: "Done"), WidgetItemAction(id: "outbox", label: "Snooze")])
        #expect(p.groups[1].items[0].changedAt == nil)
        let second = p.groups[0].items[1]
        #expect(second.openURL == nil)
        #expect(second.openAction == "tasks.open")
        #expect(second.openActionButton == WidgetItemAction(id: "tasks.open", label: "Open"))
        #expect(first.openAction == nil)
    }

    @Test("The ranked-list example decodes with reasons, votes and opens")
    func rankedList() throws {
        let r = WidgetDecoder.decode(try widgetExample("news.widget.example.json"), expectedId: "news")
        let d = try #require(r.document, "\(r.errors)")
        #expect(r.warnings.isEmpty)
        #expect(d.tile == .icon(glyph: "newspaper", label: "3 new", level: nil))
        guard case .rankedList(let p)? = d.panel else { Issue.record("not a ranked list"); return }
        #expect(p.caption == "RANKED")
        #expect(p.reasons.count == 6)
        #expect(p.reasons.last == .init(key: "other", label: "other…", freeText: true))
        #expect(p.items.map(\.vote) == [1, 0, -1])
        #expect(p.items[1].opened)
        #expect(p.items[2].voteReason == "dup")
        #expect(p.reasonLabel("knew-it") == "knew it")
        #expect(p.reasonLabel("unknown-key") == "unknown-key")
    }

    @Test("The summary example decodes with its number style")
    func summary() throws {
        let r = WidgetDecoder.decode(try widgetExample("finance.widget.example.json"), expectedId: "finance")
        let d = try #require(r.document, "\(r.errors)")
        #expect(r.warnings.isEmpty)
        guard case .summary(let p)? = d.panel else { Issue.record("not a summary"); return }
        #expect(p.number == NumberStyle(currency: "EUR", locale: "en-IE", fractionDigits: 0))
        #expect(p.value == 123456)
        #expect(p.delta == .init(abs: 321, pct: 0.26))
        #expect(p.lines == [.init(label: "Liquid", value: 45678)])
        #expect(p.series.count == 8)
        #expect(p.movers.map(\.name) == ["ACME", "EXMPL", "WIDGT"])
    }

    @Test("The forecast example decodes with its conditions")
    func forecast() throws {
        let r = WidgetDecoder.decode(try widgetExample("weather.widget.example.json"), expectedId: "weather")
        let d = try #require(r.document, "\(r.errors)")
        #expect(r.warnings.isEmpty)
        guard case .forecast(let p)? = d.panel else { Issue.record("not a forecast"); return }
        #expect(p.header == "Example City")
        #expect(p.current.condition == .cloudy)
        #expect(p.current.text == "Overcast")
        #expect(p.hourly.map(\.condition) == [.mostlyClear, .partlyCloudy, .cloudy, .rain, .cloudy])
        #expect(p.high == 29.6)
        #expect(p.low == 17.8)
    }

    @Test("The metrics example decodes without a panel")
    func metrics() throws {
        let r = WidgetDecoder.decode(try widgetExample("build-status.widget.example.json"), expectedId: "build-status")
        let d = try #require(r.document, "\(r.errors)")
        #expect(d.panel == nil)
        #expect(d.tile == .metrics([WidgetMetric(label: "main", value: "ok", level: .ok),
                                    WidgetMetric(label: "dev", value: "2", level: .warn),
                                    WidgetMetric(label: "rel", value: "fail", level: .bad)]))
    }
}

@Suite("Widget format: rejected and shortened files")
struct WidgetRejectionTests {
    func errors(_ text: String, id: String? = "w") -> [String] {
        WidgetDecoder.decode(text, expectedId: id).errors.map(\.description)
    }

    @Test("A syntax error is reported with its line")
    func syntax() {
        let e = WidgetDecoder.decode("{\n  \"format\": \"freedesk.widget/1\",\n  \"id\": }", expectedId: "w").errors
        #expect(e.count == 1)
        #expect(e[0].line == 3)
        #expect(e[0].message.hasPrefix("JSON syntax error"))
    }

    @Test("A file over the size limit is rejected before it is parsed")
    func oversize() throws {
        let padding = String(repeating: " ", count: WidgetLimits.maxFileBytes)
        #expect(errors(widgetText() + padding) == ["the file has \(WidgetLimits.maxFileBytes + widgetText().utf8.count) bytes; the limit is \(WidgetLimits.maxFileBytes) bytes"])

        let dir = try TemporaryFolder()
        let url = dir.url.appendingPathComponent("big.widget.json")
        try Data((widgetText() + padding).utf8).write(to: url)
        #expect(WidgetDecoder.load(contentsOf: url, expectedId: "w").errors.first?.message.hasPrefix("the file has") == true)
    }

    @Test("An unknown major version is rejected with a message for the tile")
    func unknownMajor() {
        #expect(errors(#"{"format": "freedesk.widget/2", "id": "w", "title": "W"}"#)
                == ["line 1, format: format version 2 is not supported; this FreeDesk reads freedesk.widget/1"])
    }

    @Test("A newer minor version is read")
    func newerMinor() throws {
        let d = try #require(WidgetDecoder.decode(#"{"format": "freedesk.widget/1.4", "id": "w", "title": "W", "future": 1}"#, expectedId: "w").document)
        #expect(d.version == WidgetFormatVersion(major: 1, minor: 4))
    }

    @Test("Malformed format names are rejected")
    func badFormat() {
        for f in ["freedesk.widget/", "freedesk.widget/01", "freedesk.widget/1.x", "widget/1", "freedesk.widget/1.2.3"] {
            #expect(errors(#"{"format": "\#(f)", "id": "w", "title": "W"}"#).first?.contains("is not a format name") == true, "\(f)")
        }
    }

    @Test("Missing id, title or format, and a document that is not an object")
    func missing() {
        #expect(errors(#"{"format": "freedesk.widget/1", "title": "W"}"#) == ["line 1, id: missing; expected a string"])
        #expect(errors(#"{"format": "freedesk.widget/1", "id": "w"}"#) == ["line 1, title: missing; expected a string"])
        #expect(errors(#"{"id": "w", "title": "W"}"#) == ["line 1, format: missing; expected a string"])
        #expect(errors("[1, 2]") == ["line 1: expected an object, found a list"])
    }

    @Test("An id that is not the configured widget's id is rejected")
    func wrongId() {
        #expect(errors(widgetText(id: "other"), id: "w")
                == ["line 1, id: \"other\" is not the id of this widget; the configuration names it \"w\""])
        #expect(errors(widgetText(id: "other"), id: nil).isEmpty)
    }

    @Test("A panel without its required values is rejected")
    func panelRequired() {
        #expect(errors(widgetText(#""panel": {"kind": "summary"}"#)) == ["line 1, panel.value: missing; expected a number"])
        #expect(errors(widgetText(#""panel": {"kind": "list"}"#)) == ["line 1, panel.groups: missing; expected a list"])
        #expect(errors(widgetText(#""panel": {"kind": "forecast", "current": {"temperature": 3, "condition": "sunny"}}"#)).first?
                .contains("unknown condition \"sunny\"") == true)
        #expect(errors(widgetText(#""tile": "big""#)) == ["line 1, tile: expected an object, found a string"])
        #expect(errors(widgetText(#""tile": {"kind": "text"}"#)) == ["line 1, tile.value: missing; expected a string"])
    }

    @Test("Unknown kinds and keys are warnings, not errors")
    func unknownKinds() throws {
        let r = WidgetDecoder.decode(widgetText(#""tile": {"kind": "gauge", "x": 1}, "panel": {"kind": "map"}, "colour": "red""#), expectedId: "w")
        let d = try #require(r.document)
        #expect(d.tile == .unsupported(kind: "gauge"))
        #expect(d.panel == .unsupported(kind: "map"))
        #expect(r.warnings.map(\.path.description) == ["tile.kind", "panel.kind", "colour"])
    }

    @Test("A misspelt key gets a suggestion")
    func suggestion() {
        let w = WidgetDecoder.decode(widgetText(#""stalAfter": 5"#), expectedId: "w").warnings
        #expect(w.map(\.message) == ["unknown key \"stalAfter\"; ignored (did you mean \"staleAfter\"?)"])
    }

    @Test("Items without id or title, and duplicate ids, are left out with a warning")
    func badItems() throws {
        let text = widgetText(#""panel": {"kind": "list", "groups": [{"items": [{"id": "a", "title": "A"}, {"title": "no id"}, {"id": "a", "title": "again"}, 7, {"id": 5, "title": "number id"}]}]}"#)
        let r = WidgetDecoder.decode(text, expectedId: "w")
        let d = try #require(r.document)
        guard case .list(let p)? = d.panel else { Issue.record("no list"); return }
        #expect(p.allItems.map(\.id) == ["a", "5"])
        #expect(r.warnings.count == 3)
    }

    @Test("Item count, text length and series length are limited")
    func limits() throws {
        let items = (0..<(WidgetLimits.maxItems + 20)).map { #"{"id": "i\#($0)", "title": "T"}"# }.joined(separator: ",")
        let long = String(repeating: "x", count: WidgetLimits.maxTextLength + 5)
        let text = widgetText(#""panel": {"kind": "ranked-list", "header": "\#(long)", "items": [\#(items)]}"#)
        let r = WidgetDecoder.decode(text, expectedId: "w")
        let d = try #require(r.document)
        guard case .rankedList(let p)? = d.panel else { Issue.record("no ranked list"); return }
        #expect(p.items.count == WidgetLimits.maxItems)
        #expect(p.header?.count == WidgetLimits.maxTextLength)
        #expect(r.warnings.count == 2)

        let series = (0..<(WidgetLimits.maxSeries + 3)).map(String.init).joined(separator: ",")
        let s = try #require(WidgetDecoder.decode(widgetText(#""panel": {"kind": "summary", "value": 1, "series": [\#(series)]}"#), expectedId: "w").document)
        guard case .summary(let sp)? = s.panel else { Issue.record("no summary"); return }
        #expect(sp.series.count == WidgetLimits.maxSeries)
        #expect(sp.series.last == Double(WidgetLimits.maxSeries + 2))   // the latest values are kept
    }

    @Test("URLs for local files and scripts are not opened")
    func blockedURL() throws {
        let text = widgetText(#""panel": {"kind": "list", "groups": [{"items": [{"id": "a", "title": "A", "open": {"url": "file:///Applications/Calculator.app"}}, {"id": "b", "title": "B", "open": {"url": "obsidian://open?vault=x"}}]}]}"#)
        let r = WidgetDecoder.decode(text, expectedId: "w")
        guard case .list(let p)? = r.document?.panel else { Issue.record("no list"); return }
        #expect(p.allItems[0].openURL == nil)
        #expect(p.allItems[1].openURL?.scheme == "obsidian")
        #expect(r.warnings.first?.message == "file: URLs are not opened from widget files")
    }

    @Test("A row's open names a configured action; a URL wins over an action")
    func openAction() throws {
        let text = widgetText(#""panel": {"kind": "list", "groups": [{"items": [{"id": "a", "title": "A", "open": {"action": "w.open"}}, {"id": "b", "title": "B", "open": {"url": "https://example.com/b", "action": "w.open"}}, {"id": "c", "title": "C", "open": {"action": ""}}]}]}"#)
        let r = WidgetDecoder.decode(text, expectedId: "w")
        guard case .list(let p)? = r.document?.panel else { Issue.record("no list"); return }
        #expect(p.allItems[0].openAction == "w.open")
        #expect(p.allItems[0].openURL == nil)
        #expect(p.allItems[1].openURL == URL(string: "https://example.com/b"))
        #expect(p.allItems[1].openAction == nil)
        #expect(p.allItems[1].openActionButton == nil)
        #expect(p.allItems[2].openAction == nil)
        #expect(r.warnings.map(\.message) == ["has both url and action; FreeDesk uses the url", "expected a non-empty action id; ignored"])
        // The model keeps one click target: a URL clears an action.
        #expect(ListPanel.Item(id: "d", title: "D", openURL: URL(string: "https://example.com"), openAction: "x").openAction == nil)
        // The action is resolved like a button: only config.json supplies the command.
        let configured = [ConfiguredAction(id: "w.open", command: ["opener", "{itemId}"])]
        let resolved = WidgetActionResolver.resolve(try #require(p.allItems[0].openActionButton), itemId: "a", itemVersion: nil, configured: configured)
        #expect(resolved == .command(["opener", "a"]))
    }
}

@Suite("Dismiss until changed")
struct WidgetDismissalTests {
    let panel = ListPanel(groups: [.init(items: [
        .init(id: "a", changedAt: date("2026-12-03T10:00:00Z"), title: "A"),
        .init(id: "b", changedAt: nil, title: "B"),
        .init(id: "c", changedAt: date("2026-12-03T10:00:00Z"), title: "C"),
    ])])

    @Test("A dismissed item stays hidden until its changedAt is later than the dismissal")
    func hideUntilChanged() {
        var d = WidgetDismissals()
        d.dismiss(widget: "agents", item: "a", at: date("2026-12-03T11:00:00Z"))
        #expect(d.visible(panel, widget: "agents").allItems.map(\.id) == ["b", "c"])
        // Reloads with the same changedAt: still hidden.
        #expect(d.hides(widget: "agents", item: "a", changedAt: date("2026-12-03T10:00:00Z")))
        #expect(d.hides(widget: "agents", item: "a", changedAt: date("2026-12-03T11:00:00Z")))
        // The producer reports a newer change: shown again.
        #expect(!d.hides(widget: "agents", item: "a", changedAt: date("2026-12-03T11:00:01Z")))
        // Another widget with the same item id is not affected.
        #expect(!d.hides(widget: "tasks", item: "a", changedAt: nil))
    }

    @Test("An item without changedAt stays hidden while it is listed")
    func noChangedAt() {
        var d = WidgetDismissals()
        d.dismiss(widget: "w", item: "b", at: date("2026-12-03T11:00:00Z"))
        #expect(d.visible(panel, widget: "w").allItems.map(\.id) == ["a", "c"])
    }

    @Test("Pruning forgets changed items and old dismissals of unlisted items")
    func prune() {
        var d = WidgetDismissals()
        let now = date("2026-12-04T12:00:00Z")
        d.dismiss(widget: "w", item: "a", at: date("2026-12-03T09:00:00Z"))   // changed since (10:00)
        d.dismiss(widget: "w", item: "c", at: date("2026-12-03T11:00:00Z"))   // still hidden
        d.dismiss(widget: "w", item: "gone-recent", at: date("2026-12-01T00:00:00Z"))
        d.dismiss(widget: "w", item: "gone-old", at: date("2026-10-01T00:00:00Z"))
        let first = d.prune(widget: "w", listed: panel, now: now)
        #expect(first)
        #expect(d.entries["w"].map { Set($0.keys) } == ["c", "gone-recent"])
        let second = d.prune(widget: "w", listed: panel, now: now)
        #expect(!second)
    }

    @Test("The file round trip keeps every dismissal; a damaged file reads as empty")
    func file() {
        var d = WidgetDismissals()
        d.dismiss(widget: "w", item: "a", at: date("2026-12-03T11:00:00.250Z"))
        d.dismiss(widget: "v", item: "x y", at: date("2026-12-03T12:00:00Z"))
        #expect(WidgetDismissals.decode(d.encoded()) == d)
        #expect(WidgetDismissals.decode(Data("{ broken".utf8)) == WidgetDismissals())
    }
}

@Suite("Tile click state machine")
struct TileClickMachineTests {
    let interval = 0.5

    @Test("Single click opens the panel; a later click closes it")
    func single() {
        var m = TileClickMachine()
        #expect(m.click(tile: "spotify", hasApp: true, at: 10, doubleClickInterval: interval) == [.openPanel(tile: "spotify")])
        #expect(m.openTile == "spotify")
        #expect(m.click(tile: "spotify", hasApp: true, at: 12, doubleClickInterval: interval) == [.closePanel(tile: "spotify")])
        #expect(m.openTile == nil)
    }

    @Test("Double click within the interval closes the panel and brings the app forward")
    func doubleWithin() {
        var m = TileClickMachine()
        #expect(m.click(tile: "spotify", hasApp: true, at: 10, doubleClickInterval: interval) == [.openPanel(tile: "spotify")])
        #expect(m.click(tile: "spotify", hasApp: true, at: 10.3, doubleClickInterval: interval)
                == [.closePanel(tile: "spotify"), .activateApp(tile: "spotify")])
        #expect(m.openTile == nil)
        // A third quick click starts a new pair.
        #expect(m.click(tile: "spotify", hasApp: true, at: 10.5, doubleClickInterval: interval) == [.openPanel(tile: "spotify")])
    }

    @Test("A second click after the interval is a single click")
    func doubleAfter() {
        var m = TileClickMachine()
        _ = m.click(tile: "spotify", hasApp: true, at: 10, doubleClickInterval: interval)
        #expect(m.click(tile: "spotify", hasApp: true, at: 10.6, doubleClickInterval: interval) == [.closePanel(tile: "spotify")])
    }

    @Test("A click on another tile in between ends the pair")
    func otherTileBetween() {
        var m = TileClickMachine()
        _ = m.click(tile: "spotify", hasApp: true, at: 10, doubleClickInterval: interval)
        #expect(m.click(tile: "calendar", hasApp: false, at: 10.1, doubleClickInterval: interval)
                == [.closePanel(tile: "spotify"), .openPanel(tile: "calendar")])
        #expect(m.click(tile: "spotify", hasApp: true, at: 10.2, doubleClickInterval: interval)
                == [.closePanel(tile: "calendar"), .openPanel(tile: "spotify")])
    }

    @Test("A tile without an app never brings an app forward")
    func noApp() {
        var m = TileClickMachine()
        _ = m.click(tile: "clocks", hasApp: false, at: 10, doubleClickInterval: interval)
        #expect(m.click(tile: "clocks", hasApp: false, at: 10.1, doubleClickInterval: interval) == [.closePanel(tile: "clocks")])
    }

    @Test("A panel closed from outside resets the machine")
    func closedOutside() {
        var m = TileClickMachine()
        _ = m.click(tile: "spotify", hasApp: true, at: 10, doubleClickInterval: interval)
        m.panelClosed()
        #expect(m.openTile == nil)
        #expect(m.click(tile: "spotify", hasApp: true, at: 10.2, doubleClickInterval: interval) == [.openPanel(tile: "spotify")])
    }
}

@Suite("Widget actions and the outbox")
struct WidgetActionTests {
    let configured = [ConfiguredAction(id: "tasks.done", command: ["/usr/local/bin/tasks", "done", "{itemId}", "--version={itemVersion}"])]

    @Test("A configured action gets the item's values; reserved and unknown ids")
    func resolve() {
        #expect(WidgetActionResolver.resolve(.init(id: "tasks.done", label: "Done"), itemId: "42", itemVersion: "7", configured: configured)
                == .command(["/usr/local/bin/tasks", "done", "42", "--version=7"]))
        #expect(WidgetActionResolver.resolve(.init(id: "outbox", label: "Snooze"), itemId: "42", itemVersion: nil, configured: configured) == .outbox)
        #expect(WidgetActionResolver.resolve(.init(id: "dismiss", label: "Clear"), itemId: "42", itemVersion: nil, configured: configured) == .dismissOnly)
        #expect(WidgetActionResolver.resolve(.init(id: "rm.everything", label: "X"), itemId: "42", itemVersion: nil, configured: configured)
                == .notConfigured(id: "rm.everything"))
    }

    @Test("An item id with spaces or shell syntax stays one argument")
    func noInjection() {
        let argv = WidgetActionResolver.substitute(["prog", "{itemId}"], itemId: "a; rm -rf ~ $(x)", itemVersion: nil)
        #expect(argv == ["prog", "a; rm -rf ~ $(x)"])
    }

    @Test("Program lookup: ~ expansion, paths, and the search path")
    func locate() {
        let exists: Set<String> = ["/home/x/.local/bin/tool", "/usr/bin/env", "/opt/homebrew/bin/node"]
        let path = CommandLocator.searchPath(environmentPath: "/usr/bin:/bin", home: "/home/x")
        #expect(path.first == "/usr/bin")
        #expect(path.contains("/home/x/.local/bin"))
        func find(_ p: String) -> String? { CommandLocator.locate(p, searchPath: path, home: "/home/x", isExecutable: exists.contains) }
        #expect(find("tool") == "/home/x/.local/bin/tool")
        #expect(find("~/.local/bin/tool") == "/home/x/.local/bin/tool")
        #expect(find("node") == "/opt/homebrew/bin/node")
        #expect(find("env") == "/usr/bin/env")
        #expect(find("missing") == nil)
        #expect(find("/usr/bin/missing") == nil)
    }

    @Test("Records are appended one per line and read back in order")
    func appendAndRead() throws {
        let dir = try TemporaryFolder()
        let url = dir.url.appendingPathComponent("sub/w.actions.jsonl")
        let a = OutboxRecord(at: date("2026-12-04T10:00:00Z"), widget: "w", type: .action, itemId: "1", itemVersion: "3", actionId: "outbox")
        let b = OutboxRecord(at: date("2026-12-04T10:00:01Z"), widget: "w", type: .vote, itemId: "2", vote: -1, reason: "dup")
        try WidgetOutbox.append(a, to: url)
        try WidgetOutbox.append(b, to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.split(separator: "\n").count == 2)
        #expect(!text.contains("\\/"))
        #expect(WidgetOutbox.read(url) == [a, b])
    }

    @Test("Pruning removes old records and lines that are not records")
    func prune() throws {
        let dir = try TemporaryFolder()
        let url = dir.url.appendingPathComponent("w.actions.jsonl")
        let now = date("2026-12-20T00:00:00Z")
        let old = OutboxRecord(at: date("2026-12-01T00:00:00Z"), widget: "w", type: .open, itemId: "1", url: "https://example.com")
        let recent = OutboxRecord(at: date("2026-12-19T00:00:00Z"), widget: "w", type: .open, itemId: "2", url: "https://example.com")
        try Data((old.line() + "not json\n" + recent.line()).utf8).write(to: url)
        #expect(try WidgetOutbox.prune(url, now: now) == 2)
        #expect(WidgetOutbox.read(url) == [recent])
        #expect(try WidgetOutbox.prune(url, now: now) == 0)
    }
}

@Suite("Ranked list votes and opens")
struct RankedListOverlayTests {
    let panel = RankedListPanel(items: [
        .init(id: "a", title: "A", vote: 1),
        .init(id: "b", title: "B", vote: -1, voteReason: "dup"),
        .init(id: "c", title: "C", opened: true),
    ])
    let asOf = date("2026-12-04T08:00:00Z")

    func vote(_ item: String, _ v: Int, at: String, reason: String? = nil) -> OutboxRecord {
        OutboxRecord(at: date(at), widget: "news", type: .vote, itemId: item, vote: v, reason: reason)
    }

    @Test("A vote recorded after asOf wins; an older one does not")
    func votes() {
        let records = [vote("a", -1, at: "2026-12-04T07:00:00Z"), vote("b", 0, at: "2026-12-04T09:00:00Z")]
        let v = RankedListOverlay.votes(panel, asOf: asOf, records: records)
        #expect(v["a"] == RankedVote(vote: 1))
        #expect(v["b"] == RankedVote(vote: 0))
        #expect(v["c"] == RankedVote(vote: 0))
    }

    @Test("Of two records at the same time, the later line wins")
    func tie() {
        let t = "2026-12-04T09:00:00.500Z"
        let v = RankedListOverlay.votes(panel, asOf: asOf, records: [vote("c", -1, at: t), vote("c", -1, at: t, reason: "old")])
        #expect(v["c"] == RankedVote(vote: -1, reason: "old"))
    }

    @Test("Opens combine the document and the outbox; toggling clears a repeated vote")
    func opensAndToggle() {
        let o = OutboxRecord(at: date("2026-12-04T09:00:00Z"), widget: "news", type: .open, itemId: "a", url: "https://example.com")
        #expect(RankedListOverlay.opened(panel, records: [o]) == ["a", "c"])
        #expect(RankedListOverlay.toggled(current: 1, clicked: 1) == 0)
        #expect(RankedListOverlay.toggled(current: -1, clicked: 1) == 1)
        #expect(RankedListOverlay.toggled(current: 0, clicked: -1) == -1)
    }

    @Test("Default header: count and time today, age in days before")
    func header() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = date("2026-12-04T12:00:00Z")
        #expect(RankedListOverlay.defaultHeader(count: 13, asOf: date("2026-12-04T08:30:00Z"), now: now, calendar: cal) == "13 · 08:30")
        #expect(RankedListOverlay.defaultHeader(count: 13, asOf: date("2026-12-02T08:30:00Z"), now: now, calendar: cal) == "13 · 2d")
        #expect(RankedListOverlay.defaultHeader(count: 0, asOf: nil, now: now, calendar: cal) == nil)
    }

    @Test("Staleness and age text")
    func stale() {
        let d = WidgetDocument(id: "w", title: "W", asOf: date("2026-12-04T08:00:00Z"), staleAfter: 300)
        #expect(!WidgetFreshness.isStale(d, now: date("2026-12-04T08:05:00Z")))
        #expect(WidgetFreshness.isStale(d, now: date("2026-12-04T08:05:01Z")))
        #expect(!WidgetFreshness.isStale(WidgetDocument(id: "w", title: "W"), now: .now))
        #expect(WidgetFreshness.ageText(30) == "now")
        #expect(WidgetFreshness.ageText(42 * 60) == "42m")
        #expect(WidgetFreshness.ageText(3 * 3600 + 5) == "3h")
        #expect(WidgetFreshness.ageText(2 * 86400) == "2d")
    }
}

@Suite("Configuration version 2: notch pages are widgets")
struct NotchPagesMigrationTests {
    let v1 = """
    {
      "schemaVersion": 1,
      "workspaces": [{ "id": "work", "name": "Work", "shortcut": "cmd+opt+1" }],
      "widgets": { "custom": [{ "id": "news", "file": "news.widget.json", "surfaces": ["dock"] }] },
      "notch": { "pages": ["meetings", "news", "finance"] }
    }
    """

    @Test("Version 1 pages news and finance get custom entries; an existing entry gets the notch surface")
    func migrate() throws {
        let r = DocumentLoader.load(FreeDeskConfig.self, text: v1)
        guard case .valid(let c, let from) = r else { Issue.record("\(r.issues)"); return }
        #expect(from == 1)
        #expect(c.schemaVersion == FreeDeskConfig.currentSchemaVersion)
        #expect(c.notch.pages == ["meetings", "news", "finance"])
        #expect(c.widgets.custom == [
            CustomWidget(id: "news", file: "news.widget.json", surfaces: [.dock, .notch]),
            CustomWidget(id: "finance", file: "finance.widget.json", surfaces: [.notch]),
        ])
    }

    @Test("A version 1 file without notch pages keeps the four pages it showed")
    func defaultPages() throws {
        let text = #"{"schemaVersion": 1, "workspaces": [{"id": "a", "name": "A", "shortcut": "cmd+opt+1"}]}"#
        let c = try #require(load(text).document, "\(load(text).issues)")
        #expect(c.notch.pages == ["meetings", "news", "weather", "finance"])
        #expect(c.widgets.custom.map(\.id) == ["news", "weather", "finance"])
    }

    @Test("A notch page must be meetings or a custom widget shown in the notch")
    func validation() {
        var c = FreeDeskConfig.defaults
        c.widgets.custom = [CustomWidget(id: "news", file: "news.widget.json", surfaces: [.notch]),
                            CustomWidget(id: "weather", file: "weather.widget.json", surfaces: [.notch])]
        for i in c.workspaces.indices { c.workspaces[i].items.removeAll { $0.widgetId == "needs-me" || $0.widgetId == "agents" } }
        c.actions = []
        c.notch.pages = ["meetings", "stocks"]
        #expect(ConfigValidator.validate(c).map(\.message)
                == ["unknown page \"stocks\"; use meetings or the id of a widgets.custom entry with the surface \"notch\" (now: meetings, news, weather)"])
        c.notch.pages = ["news"]
        c.widgets.custom[0].surfaces = [.dock]
        #expect(ConfigValidator.validate(c).map(\.message)
                == ["the widget \"news\" is not shown in the notch; add \"notch\" to its surfaces in widgets.custom"])
    }

    @Test("Without a notch section, only the default pages the widgets can show are used")
    func missingNotch() throws {
        let text = #"{"schemaVersion": 2, "workspaces": [{"id": "a", "name": "A", "shortcut": "cmd+opt+1"}], "widgets": {"custom": [{"id": "news", "file": "news.widget.json", "surfaces": ["notch"]}]}}"#
        let c = try #require(load(text).document, "\(load(text).issues)")
        #expect(c.notch.pages == ["meetings", "news"])
    }

    @Test("dismiss is a reserved action id")
    func reserved() {
        var c = FreeDeskConfig.defaults
        c.actions = [ConfiguredAction(id: "dismiss", command: ["/bin/echo"])]
        #expect(ConfigValidator.validate(c).map(\.message) == ["\"dismiss\" is reserved: widget files name it to hide an item until it changes"])
    }
}

@Suite("P2 review fixes")
struct WidgetReviewFixTests {
    @Test("An object with too many keys is refused before any item limit, with a visible message")
    func manyKeys() {
        let keys = (0..<5_000).map { #""k\#($0)": 1"# }.joined(separator: ",")
        let started = Date()
        let errors = WidgetDecoder.decode(widgetText(#""extra": {\#(keys)}"#), expectedId: "w").errors
        #expect(Date().timeIntervalSince(started) < 1)
        #expect(errors.first?.message == "the file is too large to read: an object has more than \(WidgetLimits.parser.maxMembersPerObject) keys")
    }

    @Test("Too deep nesting and too many values are refused")
    func depthAndValues() {
        let deep = String(repeating: "[", count: 40) + String(repeating: "]", count: 40)
        #expect(WidgetDecoder.decode(widgetText(#""x": \#(deep)"#), expectedId: "w").errors.first?.message
                == "the file is too large to read: values are nested more than \(WidgetLimits.parser.maxDepth) levels deep")
        let many = Array(repeating: "0", count: WidgetLimits.parser.maxValues + 10).joined(separator: ",")
        #expect(WidgetDecoder.decode(widgetText(#""x": [\#(many)]"#), expectedId: "w").errors.first?.message
                == "the file is too large to read: the document has more than \(WidgetLimits.parser.maxValues) values")
    }

    @Test("Configuration files keep the standard limits and duplicate keys are still found")
    func standardLimits() throws {
        #expect(throws: JSONSyntaxError.self) { try JSONParser.parse(#"{"a": 1, "b": 2, "a": 3}"#) }
        let keys = (0..<3_000).map { #""k\#($0)": 1"# }.joined(separator: ",")
        let (v, _) = try JSONParser.parse("{\(keys)}")
        guard case .object(let o) = v else { Issue.record("not an object"); return }
        #expect(o.members.count == 3_000)
    }

    @Test("Temperatures outside the supported range are refused or left out")
    func temperatures() throws {
        let bad = widgetText(#""panel": {"kind": "forecast", "current": {"temperature": 1e300, "condition": "clear"}}"#)
        #expect(WidgetDecoder.decode(bad, expectedId: "w").errors.first?.path.description == "panel.current.temperature")
        let mixed = widgetText(#""panel": {"kind": "forecast", "high": 9e18, "low": -9e18, "current": {"temperature": 20, "feelsLike": 1e20, "condition": "clear"}, "hourly": [{"label": "1h", "temperature": 1e19, "condition": "rain"}, {"label": "2h", "temperature": 21, "condition": "rain"}]}"#)
        let r = WidgetDecoder.decode(mixed, expectedId: "w")
        guard case .forecast(let p)? = r.document?.panel else { Issue.record("\(r.errors)"); return }
        #expect(p.high == nil && p.low == nil && p.current.feelsLike == nil)
        #expect(p.hourly.map(\.label) == ["2h"])
        #expect(r.warnings.count == 4)
    }

    @Test("A short write continues until the whole line is written")
    func shortWrite() throws {
        let dir = try TemporaryFolder()
        let url = dir.url.appendingPathComponent("w.actions.jsonl")
        let fd = open(url.path, O_WRONLY | O_CREAT, 0o644)
        defer { close(fd) }
        let bytes = Array("0123456789\n".utf8)
        var calls = 0
        try WidgetOutbox.writeAll(fd, bytes, name: "w") { fd, p, n in
            calls += 1
            return Darwin.write(fd, p, min(n, 3))   // at most 3 bytes per call
        }
        #expect(calls == 4)
        #expect(try String(contentsOf: url, encoding: .utf8) == "0123456789\n")
    }

    @Test("A record after a broken last line starts on its own line")
    func repairsFragment() throws {
        let dir = try TemporaryFolder()
        let url = dir.url.appendingPathComponent("w.actions.jsonl")
        let a = OutboxRecord(at: date("2026-12-04T10:00:00Z"), widget: "w", type: .action, itemId: "1", actionId: "outbox")
        let b = OutboxRecord(at: date("2026-12-04T10:00:01Z"), widget: "w", type: .action, itemId: "2", actionId: "outbox")
        try Data((a.line() + #"{"recordId":"half"#).utf8).write(to: url)
        try WidgetOutbox.append(b, to: url)
        #expect(WidgetOutbox.read(url) == [a, b])
    }

    @Test("A dismissal can be undone")
    func undoDismissal() {
        var d = WidgetDismissals()
        d.dismiss(widget: "w", item: "a", at: date("2026-12-04T10:00:00Z"))
        d.undo(widget: "w", item: "a")
        #expect(d == WidgetDismissals())
    }
}

@Suite("Command runner")
struct CommandRunnerTests {
    let env = ["PATH": "/usr/bin:/bin"]

    @Test("Output on both streams is read at the same time; much error output does not block")
    func floods() {
        let started = Date()
        let r = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "head -c 1000000 /dev/zero >&2; echo done"],
                                      environment: env, timeout: 10)
        #expect(r == .success(output: "done"))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test("A failure reports the first line of the error output, or the exit status")
    func failure() {
        #expect(CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "echo 'version changed' >&2; echo more >&2; exit 3"],
                                      environment: env, timeout: 10) == .failure("version changed"))
        #expect(CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "exit 4"], environment: env, timeout: 10)
                == .failure("exit status 4"))
    }

    @Test("The time limit ends a program that does not stop, also one that ignores SIGTERM")
    func timeout() {
        let started = Date()
        let r = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "trap '' TERM; sleep 30"],
                                      environment: env, timeout: 0.5)
        #expect(r == .failure("stopped after 0.5 s"))
        #expect(Date().timeIntervalSince(started) < 6)
    }

    @Test("A child process that keeps a pipe open does not delay the result")
    func childHoldsPipe() {
        let started = Date()
        let r = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "sleep 20 & echo started"],
                                      environment: env, timeout: 10)
        #expect(r == .success(output: "started"))
        #expect(Date().timeIntervalSince(started) < 4)
    }
}

@Suite("Configuration version 2: migration collisions")
struct MigrationCollisionTests {
    func migrate(_ body: String) throws -> FreeDeskConfig {
        let text = #"{"schemaVersion": 1, "workspaces": [{"id": "a", "name": "A", "shortcut": "cmd+opt+1"}]\#(body)}"#
        let r = load(text)
        return try #require(r.document, "\(r.issues)")
    }

    @Test("A custom widget named news with its own file stays; the page gets its own entry")
    func idTakenByAnotherWidget() throws {
        let c = try migrate(#", "widgets": {"custom": [{"id": "news", "file": "headlines.widget.json", "surfaces": ["dock"]}]}, "notch": {"pages": ["meetings", "news"]}"#)
        #expect(c.widgets.custom == [
            CustomWidget(id: "news", file: "headlines.widget.json", surfaces: [.dock]),
            CustomWidget(id: "news-page", file: "news.widget.json", surfaces: [.notch]),
        ])
        #expect(c.notch.pages == ["meetings", "news-page"])
    }

    @Test("Another widget that owns news.widget.json keeps it; the page gets a free file name")
    func fileTaken() throws {
        let c = try migrate(#", "widgets": {"custom": [{"id": "headlines", "file": "news.widget.json"}]}, "notch": {"pages": ["news"]}"#)
        #expect(c.widgets.custom.map(\.file) == ["news.widget.json", "news-page.widget.json"])
        #expect(c.widgets.custom.map(\.id) == ["headlines", "news"])
        #expect(c.notch.pages == ["news"])
    }

    @Test("Both the id and the file are taken by different widgets")
    func bothTaken() throws {
        let c = try migrate(#", "widgets": {"custom": [{"id": "news", "file": "a.widget.json"}, {"id": "b", "file": "news.widget.json"}]}, "notch": {"pages": ["news"]}"#)
        #expect(c.widgets.custom.last == CustomWidget(id: "news-page", file: "news-page.widget.json", surfaces: [.notch]))
        #expect(c.notch.pages == ["news-page"])
    }

    @Test("An action named dismiss is renamed; its command stays")
    func reservedAction() throws {
        let c = try migrate(#", "actions": {"dismiss": {"command": ["/bin/echo"]}, "dismiss-command": {"command": ["/bin/true"]}}, "notch": {"pages": ["meetings"]}"#)
        #expect(c.actions == [ConfiguredAction(id: "dismiss-command-2", command: ["/bin/echo"]),
                              ConfiguredAction(id: "dismiss-command", command: ["/bin/true"])])
    }
}

@Suite("Widget format: row tags, tag filter and item tile")
struct WidgetTagTests {
    @Test("The tags example decodes with its item tile, tags and tag filter")
    func example() throws {
        let r = WidgetDecoder.decode(try widgetExample("example-tags.widget.example.json"), expectedId: "chores")
        let d = try #require(r.document, "\(r.errors)")
        #expect(r.warnings.isEmpty)
        #expect(d.version == WidgetFormatVersion.current)
        #expect(d.tile == .item(label: "Chores · 3", title: "Pay the example electricity bill", detail: "overdue 1 d", level: .bad))
        guard case .list(let p)? = d.panel else { Issue.record("not a list"); return }
        #expect(p.tagFilter)
        #expect(p.allItems.map(\.tag) == ["Errands", "Home", "Errands"])
        #expect(p.tags == ["Errands", "Home"])
        #expect(p.allTags == ["Errands", "Garden", "Home"])
        #expect(p.filterBadges(selected: []).map(\.label) == ["All", "Errands (2)", "Garden (0)", "Home (1)"])
    }

    @Test("A file without the list of tags has badges for the tags of its items")
    func olderFile() throws {
        let r = WidgetDecoder.decode(try widgetExample("example-cards.widget.example.json"), expectedId: "chores")
        guard case .list(let p)? = r.document?.panel else { Issue.record("not a list"); return }
        #expect(p.tagFilter && p.allTags.isEmpty)
        #expect(p.filterBadges(selected: []).compactMap(\.tag) == p.tags)
    }

    @Test("The list of tags: repeated and blank entries are left out, a wrong type is a warning, and the number is limited")
    func decodeTags() throws {
        let some = WidgetDecoder.decode(widgetText(#""panel": {"kind": "list", "groups": [], "tags": ["B", "A", " ", "B", 3]}"#), expectedId: "w")
        guard case .list(let p)? = some.document?.panel else { Issue.record("not a list"); return }
        #expect(p.allTags == ["B", "A"])
        #expect(some.warnings.map(\.path.description) == ["panel.tags[4]"])

        let wrong = WidgetDecoder.decode(widgetText(#""panel": {"kind": "list", "groups": [], "tags": "A"}"#), expectedId: "w")
        guard case .list(let q)? = wrong.document?.panel else { Issue.record("not a list"); return }
        #expect(q.allTags.isEmpty && wrong.warnings.map(\.path.description) == ["panel.tags"])

        let names = (0...WidgetLimits.maxTags).map { "\"t\($0)\"" }.joined(separator: ",")
        let many = WidgetDecoder.decode(widgetText(#""panel": {"kind": "list", "groups": [], "tags": [\#(names)]}"#), expectedId: "w")
        guard case .list(let m)? = many.document?.panel else { Issue.record("not a list"); return }
        #expect(m.allTags.count == WidgetLimits.maxTags && many.warnings.count == 1)
    }

    @Test("An item tile needs a title; label, detail and level are optional")
    func itemTile() {
        let ok = WidgetDecoder.decode(widgetText(#""tile": {"kind": "item", "title": "Do it"}"#), expectedId: "w")
        #expect(ok.document?.tile == .item(label: nil, title: "Do it", detail: nil, level: nil))
        let missing = WidgetDecoder.decode(widgetText(#""tile": {"kind": "item", "detail": "today"}"#), expectedId: "w")
        #expect(missing.document == nil)
        #expect(missing.errors.map(\.path.description) == ["tile.title"])
    }

    @Test("A blank tag is no tag; tagFilter defaults to off")
    func blankTag() throws {
        let text = widgetText(#""panel": {"kind": "list", "groups": [{"items": [{"id": "1", "title": "A", "tag": "  "}, {"id": "2", "title": "B", "tag": "Home"}]}]}"#)
        let d = try #require(WidgetDecoder.decode(text, expectedId: "w").document)
        guard case .list(let p)? = d.panel else { Issue.record("not a list"); return }
        #expect(p.allItems.map(\.tag) == [nil, "Home"])
        #expect(!p.tagFilter)
    }

    private func panel() -> ListPanel {
        ListPanel(groups: [
            .init(title: "Today", items: [.init(id: "1", title: "A", tag: "Home"), .init(id: "2", title: "B", tag: "Garden")]),
            .init(title: "Later", items: [.init(id: "3", title: "C", tag: "Garden")]),
            .init(title: "No date", items: [.init(id: "4", title: "D")]),
        ], tagFilter: true)
    }

    @Test("Filtering keeps the items with the tag and drops empty groups")
    func filtering() {
        let p = panel()
        #expect(p.tags == ["Home", "Garden"])
        let garden = p.filtered(byTags: ["Garden"])
        #expect(garden.groups.map(\.title) == ["Today", "Later"])
        #expect(garden.allItems.map(\.id) == ["2", "3"])
        #expect(p.filtered(byTags: ["Garden", "Home"]).allItems.map(\.id) == ["1", "2", "3"])
        #expect(p.filtered(byTags: []) == p)
        var off = p
        off.tagFilter = false
        #expect(off.filtered(byTags: ["Garden"]) == off && off.filterBadges(selected: ["Garden"]).isEmpty)
    }

    @Test("Badges: All first, the file's tags in its order, then other item tags; the numbers do not follow the selection")
    func badges() {
        var p = panel()
        p.allTags = ["Admin", "Home"]
        let all = p.filterBadges(selected: [])
        #expect(all.map(\.label) == ["All", "Admin (0)", "Home (1)", "Garden (2)"])
        #expect(all.map(\.isSelected) == [true, false, false, false])
        let two = p.filterBadges(selected: ["Admin", "Garden"])
        #expect(two.map(\.label) == all.map(\.label))
        #expect(two.map(\.isSelected) == [false, true, false, true])
        #expect(ListPanel(groups: [], tagFilter: true).filterBadges(selected: []).isEmpty)
        // The last item left the list: the selection can still be seen and cleared.
        #expect(ListPanel(groups: [], tagFilter: true).filterBadges(selected: ["Home"]).map(\.label) == ["All", "Home (0)"])
        #expect(ListPanel(groups: [.init(items: [.init(id: "1", title: "A")])], tagFilter: true).filterBadges(selected: []).isEmpty)
    }

    @Test("A selected tag without an item stays selected and never shows every item")
    func emptySelection() {
        var p = panel()
        p.empty = "Nothing open"
        p.allTags = ["Admin", "Home", "Garden"]
        #expect(p.filtered(byTags: ["Admin"]).allItems.isEmpty)
        #expect(p.emptyMessage(selected: ["Admin"]) == "Nothing in Admin")
        #expect(p.emptyMessage(selected: ["Admin", "Home"]) == "Nothing in Admin")
        #expect(p.emptyMessage(selected: ["Home"]) == nil && p.emptyMessage(selected: []) == nil)
        // The tag is no longer in the file: its badge stays while selected.
        #expect(p.filterBadges(selected: ["Gone"]).last == .init(tag: "Gone", count: 0, isSelected: true))
        #expect(p.filtered(byTags: ["Gone"]).allItems.isEmpty && p.emptyMessage(selected: ["Gone"]) == "Nothing in Gone")
        // A list without any item says why itself.
        #expect(ListPanel(empty: "Offline", groups: [], tagFilter: true, allTags: ["Admin"]).emptyMessage(selected: ["Admin"]) == "Offline")
        #expect(ListPanel(groups: []).emptyMessage(selected: []) == "Nothing listed")
    }

    @Test("Clicks: a tag from All is the only one, more tags are added, a selected tag is removed, the last one gives All")
    func toggle() {
        #expect(ListPanel.toggledFilter([], clicked: "Home") == ["Home"])
        #expect(ListPanel.toggledFilter(["Home"], clicked: "Garden") == ["Home", "Garden"])
        #expect(ListPanel.toggledFilter(["Home", "Garden"], clicked: "Home") == ["Garden"])
        #expect(ListPanel.toggledFilter(["Home"], clicked: "Home") == [])
        #expect(ListPanel.toggledFilter(["Home", "Garden"], clicked: nil) == [])
        #expect(ListPanel.toggledFilter([], clicked: nil) == [])
    }

    @Test("Badges continue on the next rows with their full size, after the panel's buttons")
    func badgeRows() {
        func place(_ sizes: [CGSize], firstX: CGFloat) -> [CGRect] {
            FilterBadgeLayout.place(sizes, firstX: firstX, width: 100, gap: 6, rowGap: 6, firstRowHeight: 22)
        }
        let r = place([40, 40, 40, 100, 30].map { CGSize(width: $0, height: 22) }, firstX: 0)
        #expect(r.map(\.origin) == [CGPoint(x: 0, y: 0), CGPoint(x: 46, y: 0), CGPoint(x: 0, y: 28), CGPoint(x: 0, y: 56), CGPoint(x: 0, y: 84)])
        #expect(r.map(\.width) == [40, 40, 40, 100, 30])
        // The first badge does not fit after the buttons; a badge with two lines makes its row higher.
        let s = place([CGSize(width: 100, height: 36), CGSize(width: 10, height: 22)], firstX: 50)
        #expect(s.map(\.minY) == [28, 70])
    }

    @Test("Many rows of badges leave the list its height; a panel that fits everything shows all rows")
    func badgeHeight() {
        func h(_ allRows: CGFloat, panel: CGFloat, list: CGFloat) -> CGFloat {
            FilterBadgeLayout.visibleHeight(allRows: allRows, oneRow: 30, panel: panel, list: list)
        }
        #expect(h(198, panel: 800, list: 200) == 198)
        #expect(h(702, panel: 678, list: 200) == 478)
        #expect(h(100, panel: 128, list: 28) == 100)
        #expect(h(100, panel: 60, list: 200) == 30)
        #expect(h(0, panel: 300, list: 200) == 0)
    }

    @Test("A new tag gets the first palette color that is not used")
    func nextColor() {
        #expect(TagColor.nextColor(used: []) == TagColor.palette[0])
        #expect(TagColor.nextColor(used: [TagColor(tag: "A", color: TagColor.palette[0].uppercased())]) == TagColor.palette[1])
        let all = TagColor.palette.enumerated().map { TagColor(tag: "\($0.offset)", color: $0.element) }
        #expect(TagColor.nextColor(used: all) == TagColor.palette[0])
    }
}

@Suite("Widget format: cards style and item body")
struct WidgetCardsTests {
    @Test("The cards example decodes with its style, bodies and empty-body text")
    func example() throws {
        let r = WidgetDecoder.decode(try widgetExample("example-cards.widget.example.json"), expectedId: "chores")
        let d = try #require(r.document, "\(r.errors)")
        #expect(r.warnings.isEmpty, "\(r.warnings)")
        #expect(d.version == WidgetFormatVersion(major: 1, minor: 3))
        guard case .list(let p)? = d.panel else { Issue.record("not a list"); return }
        #expect(p.style == .cards)
        #expect(p.bodyEmpty == "No description")
        #expect(p.allItems.map(\.body) == ["Call the garage in the morning.\nAsk for the oil change and the brake check.", nil])
        #expect(p.allItems.map { $0.actions.last?.edit?.fields.map(\.value) } == [[nil, "2026-12-04"], ["2026-12-20", nil]])
    }

    @Test("Style defaults to rows; an unknown style is a warning and rows is used; a blank body is no body")
    func defaults() throws {
        let plain = WidgetDecoder.decode(widgetText(#""panel": {"kind": "list", "groups": [{"items": [{"id": "1", "title": "A", "body": " \n "}]}]}"#), expectedId: "w")
        guard case .list(let p)? = plain.document?.panel else { Issue.record("not a list"); return }
        #expect(p.style == .rows)
        #expect(p.bodyEmpty == nil)
        #expect(p.allItems.first?.body == nil)
        #expect(plain.warnings.isEmpty)

        let odd = WidgetDecoder.decode(widgetText(#""panel": {"kind": "list", "style": "tiles", "groups": []}"#), expectedId: "w")
        guard case .list(let q)? = odd.document?.panel else { Issue.record("not a list"); return }
        #expect(q.style == .rows)
        #expect(odd.warnings.map(\.path.description) == ["panel.style"])
    }

    @Test("A body longer than the long-text limit is shortened with a warning")
    func longBody() throws {
        let body = String(repeating: "a", count: WidgetLimits.maxLongTextLength + 10)
        let r = WidgetDecoder.decode(widgetText(#""panel": {"kind": "list", "groups": [{"items": [{"id": "1", "title": "A", "body": "\#(body)"}]}]}"#), expectedId: "w")
        guard case .list(let p)? = r.document?.panel else { Issue.record("not a list"); return }
        #expect(p.allItems.first?.body?.count == WidgetLimits.maxLongTextLength)
        #expect(r.warnings.count == 1)
    }

    @Test("A click expands a card, a second click collapses it; other cards keep their state")
    func toggle() {
        var e: Set<String> = []
        e = ListPanel.toggledExpansion(e, clicked: "a")
        e = ListPanel.toggledExpansion(e, clicked: "b")
        #expect(e == ["a", "b"])
        e = ListPanel.toggledExpansion(e, clicked: "a")
        #expect(e == ["b"])
    }
}

@Suite("List card layout")
struct ListCardLayoutTests {
    /// Every character is 6 points wide; chips and buttons use the same.
    let measure = ListCardLayout.Measure { s, _ in CGFloat(s.count) * 6 }
    let done = WidgetItemAction(id: "x.done", label: "Done")
    let snooze = WidgetItemAction(id: "x.snooze", label: "Snooze")

    private func item(title: String = "Short", meta: String? = "due 5 Dec", body: String? = nil,
                      badge: WidgetBadge? = nil, url: URL? = nil) -> ListPanel.Item {
        ListPanel.Item(id: "1", title: title, meta: meta, badge: badge, openURL: url, actions: [done, snooze], tag: "Home", body: body)
    }

    @Test("A long title wraps over as many lines as it needs and keeps every word")
    func fullTitle() {
        let title = Array(repeating: "word", count: 60).joined(separator: " ")
        let l = ListCardLayout.card(item(title: title), width: 300, expanded: false, measure: measure)
        #expect(l.titleLines.count > 4)
        #expect(l.titleLines.joined(separator: " ") == title)
        #expect(!l.titleLines.joined().contains("…"))
        let inner = 300 - ListCardLayout.contentX - ListCardLayout.Metrics.padX
        #expect(l.titleLines.allSatisfy { CGFloat($0.count) * 6 <= inner })
    }

    @Test("The buttons sit at the right of the info line, after the tag, meta and badge")
    func infoLine() throws {
        let l = ListCardLayout.card(item(badge: WidgetBadge(text: "urgent", level: .warn)), width: 500, expanded: false, measure: measure)
        #expect(l.buttons.count == 2)
        let last = try #require(l.buttons.last)
        #expect(last.maxX == 500 - ListCardLayout.Metrics.padX)
        #expect(l.pieces.map(\.kind) == [.tag, .text, .text, .text, .badge])
        #expect(l.pieces.allSatisfy { $0.rect.midY == l.buttons[0].midY })
        #expect(l.pieces.allSatisfy { $0.rect.maxX <= l.buttons[0].minX })
        #expect(l.pieces.first?.rect.minX == ListCardLayout.contentX)
    }

    @Test("A meta text that does not fit beside the buttons continues on the next line without cutting words")
    func metaWraps() {
        let meta = "do 5 Dec · due 9 Dec · overdue 3 d · planned with the example team"
        let l = ListCardLayout.card(item(meta: meta), width: 260, expanded: false, measure: measure)
        let lines = Set(l.pieces.map(\.rect.minY))
        #expect(lines.count > 1)
        #expect(l.pieces.filter { $0.kind == .text }.map(\.text).joined(separator: " ") == meta)
        #expect(l.pieces.allSatisfy { $0.rect.maxX <= 260 - ListCardLayout.Metrics.padX })
        let oneLine = ListCardLayout.card(item(), width: 260, expanded: false, measure: measure)
        #expect(l.height > oneLine.height)
    }

    @Test("An expanded card shows the body below the info line, paragraphs kept, and is taller")
    func expandedBody() throws {
        let body = "First paragraph of the example description that is long enough to wrap.\n\nThird line."
        let closed = ListCardLayout.card(item(body: body), width: 300, expanded: false, measure: measure)
        let open = ListCardLayout.card(item(body: body), width: 300, expanded: true, measure: measure)
        #expect(closed.bodyLines.isEmpty)
        #expect(open.height > closed.height)
        #expect(!open.bodyIsEmptyText)
        let first = try #require(open.bodyLines.first)
        #expect(first.y > open.buttons[0].maxY)
        #expect(open.bodyLines.contains { $0.text.isEmpty })
        #expect(open.bodyLines.last?.text == "Third line.")
        #expect(open.bodyLines.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
                == "First paragraph of the example description that is long enough to wrap. Third line.")
        #expect(open.openButton == nil)
    }

    @Test("An expanded card without a body shows the empty-body text")
    func emptyBody() {
        let l = ListCardLayout.card(item(), width: 300, expanded: true, emptyBody: "Nothing here", measure: measure)
        #expect(l.bodyIsEmptyText)
        #expect(l.bodyLines.map(\.text) == ["Nothing here"])
        let d = ListCardLayout.card(item(), width: 300, expanded: true, measure: measure)
        #expect(d.bodyLines.map(\.text) == [ListPanel.defaultBodyEmpty])
    }

    @Test("An expanded card with an open target has an Open button at the bottom right")
    func openButton() throws {
        let l = ListCardLayout.card(item(url: URL(string: "https://example.com")), width: 300, expanded: true, measure: measure)
        let open = try #require(l.openButton)
        #expect(open.maxX == 300 - ListCardLayout.Metrics.padX)
        #expect(open.minY > (l.bodyLines.last?.y ?? 0))
        #expect(open.maxY < l.height)
    }

    @Test("The status text replaces the meta text")
    func status() {
        let l = ListCardLayout.card(item(), width: 400, expanded: false, infoText: "Done failed: refused", measure: measure)
        #expect(l.pieces.filter { $0.kind == .text }.map(\.text).joined(separator: " ") == "Done failed: refused")
    }
}
