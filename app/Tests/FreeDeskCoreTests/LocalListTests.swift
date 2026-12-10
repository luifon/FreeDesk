import Foundation
import Testing
@testable import FreeDeskCore

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private func at(_ s: String) -> Date { LocalList.parseTimestamp(s)! }

/// 2026-12-10, noon UTC.
private let now = at("2026-12-10T12:00:00.000Z")

private func item(_ id: String, _ title: String, planned: String? = nil, due: String? = nil,
                  status: LocalList.Status = .open, until: String? = nil, created: String = "2026-12-01T10:00:00.000Z") -> LocalList.Item {
    LocalList.Item(id: id, title: title, plannedOn: planned, due: due, status: status, deferredUntil: until, createdAt: at(created))
}

@Suite("Local list: edits")
struct LocalListEditTests {
    @Test("Add trims the fields, refuses an empty title and a deferred item without a day")
    func add() throws {
        let (list, added) = try LocalList().adding(LocalList.Draft(title: "  Renew passport ", body: " \n", tag: " Home "),
                                                   id: "a", now: now)
        #expect(list.items == [added])
        #expect(added.title == "Renew passport" && added.body == nil && added.tag == "Home" && added.status == .open)
        #expect(throws: LocalList.EditError.emptyTitle) { try LocalList().adding(LocalList.Draft(title: " "), now: now) }
        #expect(throws: LocalList.EditError.deferredWithoutDay) {
            try LocalList().adding(LocalList.Draft(title: "x", status: .deferred), now: now)
        }
        #expect(throws: LocalList.EditError.notADay("2026-02-30")) {
            try LocalList().adding(LocalList.Draft(title: "x", due: "2026-02-30"), now: now)
        }
    }

    @Test("An edit names the version it was made on; a changed item refuses it; every edit makes a new version")
    func versions() throws {
        let list = LocalList(items: [item("a", "Pay rent")])
        let v1 = list.items[0].version
        let done = try list.markingDone("a", version: v1, now: now)
        #expect(done.items[0].status == .done && done.items[0].doneAt == now)
        let v2 = done.items[0].version
        #expect(v2 != v1)
        #expect(throws: LocalList.EditError.changed) { try done.reopening("a", version: v1, now: now) }
        let reopened = try done.reopening("a", version: v2, now: now)
        #expect(reopened.items[0].status == .open && reopened.items[0].doneAt == nil)
        #expect(reopened.items[0].version != v2)   // same millisecond, still a new version
        #expect(throws: LocalList.EditError.notFound) { try list.markingDone("b", version: nil, now: now) }
    }

    @Test("When sets and clears the days; Delete removes the item")
    func datesAndDelete() throws {
        let list = LocalList(items: [item("a", "Dentist", planned: "2026-12-11")])
        let changed = try list.settingDates("a", version: list.items[0].version, plannedOn: "", due: "2026-12-20", now: now)
        #expect(changed.items[0].plannedOn == nil && changed.items[0].due == "2026-12-20")
        #expect(try changed.deleting("a", version: changed.items[0].version).items.isEmpty)
    }

    @Test("The file is written and read back unchanged; a broken file is refused")
    func file() throws {
        var a = item("a", "Pay rent", planned: "2026-12-11", status: .deferred, until: "2026-12-15")
        a.body = "two\nlines"
        a.tag = "Home"
        let list = LocalList(items: [a, item("b", "Call back", status: .done)])
        let text = JSONPrinter.print(list.json())
        #expect(try LocalList.read(Data(text.utf8)).get() == list)
        #expect((try? LocalList.read(Data("{\"format\":\"other\",\"items\":[]}".utf8)).get()) == nil)
        #expect((try? LocalList.read(Data("{\"format\":\"freedesk.list/1\",\"items\":[{\"id\":\"a\"}]}".utf8)).get()) == nil)
    }
}

@Suite("Local list: widget document")
struct LocalListWidgetTests {
    @Test("Groups follow the days, waiting and deferred; an overdue item stays in Overdue")
    func groups() {
        func g(_ i: LocalList.Item) -> String { LocalListWidget.group(i, now: now, calendar: utc) }
        #expect(g(item("a", "x", due: "2026-12-08")) == "Overdue")
        #expect(g(item("a", "x", due: "2026-12-08", status: .waiting)) == "Overdue")
        #expect(g(item("a", "x", planned: "2026-12-09")) == "Today")          // a passed "Do on" is today
        #expect(g(item("a", "x", planned: "2026-12-10")) == "Today")
        #expect(g(item("a", "x", due: "2026-12-11")) == "Tomorrow")
        #expect(g(item("a", "x", due: "2026-12-17")) == "This week")
        #expect(g(item("a", "x", due: "2026-12-18")) == "Later")
        #expect(g(item("a", "x")) == "No date")
        #expect(g(item("a", "x", status: .waiting)) == "Waiting")
        #expect(g(item("a", "x", status: .deferred, until: "2026-12-12")) == "Deferred")
        #expect(g(item("a", "x", planned: "2026-12-10", status: .deferred, until: "2026-12-10")) == "Today")  // the day came
        #expect(g(item("a", "x", status: .done)) == "Done")
    }

    @Test("The document has the cards panel, the Add button, the buttons per item and the most pressing item on the tile")
    func document() throws {
        let list = LocalList(items: [
            item("late", "Pay the bill", due: "2026-12-07"),
            item("soon", "Buy paper", planned: "2026-12-11"),
            item("old", "Old task", status: .done),
        ])
        let json = LocalListWidget.document(widgetId: "needs-me", list: list, now: now, calendar: utc)
        let text = JSONPrinter.print(json)
        guard case .valid(let doc, let warnings) = WidgetDecoder.decode(text, expectedId: "needs-me") else {
            Issue.record("not decodable: \(text)")
            return
        }
        #expect(warnings.isEmpty, "\(warnings)")
        #expect(doc.tile == .item(label: "Needs me · 2", title: "Pay the bill", detail: "overdue 3 d", level: .bad))
        guard case .list(let p)? = doc.panel else { Issue.record("no list"); return }
        #expect(p.style == .cards && p.tagFilter)
        #expect(p.actions.map(\.id) == ["freedesk.list.add"])
        #expect(p.groups.map(\.title) == ["Overdue", "Tomorrow", "Done"])
        #expect(p.header == "2 open · 1 overdue · 1 done")
        let late = p.groups[0].items[0]
        #expect(late.actions.map(\.id) == ["freedesk.list.done", "freedesk.list.when", "freedesk.list.edit"])
        #expect(late.actions[1].edit?.fields.map(\.key) == ["planned", "due"])
        #expect(late.badge?.text == "overdue")
        #expect(late.meta == "due 7 Dec · overdue 3 d")
        #expect(p.groups[2].items[0].actions.map(\.id) == ["freedesk.list.reopen", "freedesk.list.edit"])
    }

    @Test("A list file error replaces the list with the message")
    func error() {
        let json = LocalListWidget.document(widgetId: "needs-me", list: LocalList(), error: "needs-me.list.json: not valid JSON",
                                            now: now, calendar: utc)
        guard case .valid(let doc, _) = WidgetDecoder.decode(JSONPrinter.print(json), expectedId: "needs-me"),
              case .list(let p)? = doc.panel else { Issue.record("not decodable"); return }
        #expect(p.empty == "needs-me.list.json: not valid JSON")
        #expect(p.actions.isEmpty && p.groups.isEmpty)
    }
}

@Suite("Local list: configuration and actions")
struct LocalListConfigTests {
    @Test("source is read and written; an unknown source is a problem")
    func source() throws {
        var (value, _) = try JSONParser.parse(try exampleText())
        guard case .array(var custom)? = value["widgets"]?["custom"] else { Issue.record("no custom"); return }
        custom.append(.object(JSONObject([("id", .string("todo")), ("file", .string("todo.widget.json")),
                                          ("source", .string("local-list"))])))
        value["widgets"]?["custom"] = .array(custom)
        let c = try #require(load(JSONPrinter.print(value)).document)
        #expect(c.widgets.custom.last?.source == .localList)
        #expect(c.widgets.custom.first?.source == .file)
        #expect(JSONPrinter.print(c.json()).contains("\"source\": \"local-list\""))
        custom[custom.count - 1]["source"] = .string("cloud")
        value["widgets"]?["custom"] = .array(custom)
        #expect(load(JSONPrinter.print(value)).issues.contains { $0.message.contains("unknown source \"cloud\"") })
    }

    @Test("freedesk.list ids are FreeDesk's own only on a local list")
    func resolve() {
        let done = WidgetItemAction(id: "freedesk.list.done", label: "Done", dismiss: false)
        #expect(WidgetActionResolver.resolve(done, itemId: "a", itemVersion: "1", configured: [], localList: true) == .localList(.done))
        #expect(WidgetActionResolver.resolve(done, itemId: "a", itemVersion: "1", configured: []) == .notConfigured(id: "freedesk.list.done"))
        let other = WidgetItemAction(id: "freedesk.list.other", label: "x", dismiss: false)
        #expect(WidgetActionResolver.resolve(other, itemId: "a", itemVersion: nil, configured: [], localList: true)
                == .notConfigured(id: "freedesk.list.other"))
    }
}
