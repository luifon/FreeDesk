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
        // The group that the widget file gives the item.
        func g(_ i: LocalList.Item) -> String? {
            let json = LocalListWidget.document(widgetId: "needs-me", list: LocalList(items: [i]), now: now, calendar: utc)
            guard case .list(let p)? = WidgetDecoder.decode(JSONPrinter.print(json), expectedId: "needs-me").document?.panel,
                  p.groups.count == 1 else { return nil }
            return p.groups[0].title
        }
        #expect(g(item("a", "x", due: "2026-12-08")) == "Overdue")
        #expect(g(item("a", "x", due: "2026-12-08", status: .waiting)) == "Overdue")
        #expect(g(item("a", "x", planned: "2026-12-09")) == "Today")          // a passed "Do on" is today
        #expect(g(item("a", "x", planned: "2026-12-10")) == "Today")
        #expect(g(item("a", "x", due: "2026-12-11")) == "Tomorrow")
        #expect(g(item("a", "x", due: "2026-12-17")) == "Next 7 days")
        #expect(g(item("a", "x", due: "2026-12-18")) == "Next 14 days")
        #expect(g(item("a", "x", due: "2027-03-11")) == "Beyond 3 months")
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

private func listFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("local-list-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Local list: the file and its writers")
struct LocalListStoreTests {
    @Test("A change is applied to the file as it is now: an edit by hand after the last read is kept")
    func externalEditKept() throws {
        let dir = try listFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalListStore(url: dir.appendingPathComponent("needs-me.list.json"))
        let a = item("a", "Pay rent")
        try store.save(LocalList(items: [a]))
        // FreeDesk read the file here (cached: only "a"); then a hand edit adds "b".
        try store.save(LocalList(items: [a, item("b", "Added by hand")]))
        let written = try store.modify { try $0.markingDone("a", version: a.version, now: now) }
        #expect(written.items.map(\.id) == ["a", "b"])
        guard case .list(let onDisk) = store.load() else { Issue.record("not readable"); return }
        #expect(onDisk.items.map(\.id) == ["a", "b"] && onDisk.items[0].status == .done)
    }

    @Test("A version that differs from the file's is refused, and nothing is written")
    func versionAgainstFile() throws {
        let dir = try listFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalListStore(url: dir.appendingPathComponent("needs-me.list.json"))
        let a = item("a", "Pay rent")
        try store.save(LocalList(items: [a]))
        var edited = a
        edited.title = "Pay rent (edited by hand)"
        edited.updatedAt = a.updatedAt.addingTimeInterval(60)
        try store.save(LocalList(items: [edited]))
        #expect(throws: LocalListStore.ModifyError.edit(.changed)) {
            try store.modify { try $0.markingDone("a", version: a.version, now: now) }
        }
        guard case .list(let onDisk) = store.load() else { Issue.record("not readable"); return }
        #expect(onDisk.items[0].title == "Pay rent (edited by hand)" && onDisk.items[0].status == .open)
    }

    @Test("Only a missing file is an empty list; an unreadable file refuses every write")
    func unreadableIsNotMissing() throws {
        let dir = try listFolder()
        defer {
            _ = chmod(dir.appendingPathComponent("needs-me.list.json").path, 0o600)
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("needs-me.list.json")
        let store = LocalListStore(url: url)
        #expect(store.load() == .missing)
        try store.save(LocalList(items: [item("a", "Keep me")]))
        #expect(chmod(url.path, 0o000) == 0)
        guard case .invalid(let message) = store.load() else { Issue.record("an unreadable file counted as \(store.load())"); return }
        #expect(message.contains("cannot be read"))
        #expect(throws: LocalListStore.ModifyError.self) { try store.modify { try $0.adding(LocalList.Draft(title: "x"), now: now).0 } }
        #expect(chmod(url.path, 0o600) == 0)
        guard case .list(let l) = store.load() else { Issue.record("not readable"); return }
        #expect(l.items.map(\.title) == ["Keep me"])
    }

    @Test("A change whose widget would be over the size limit is refused; a list that is already too large keeps its buttons")
    func sizeLimit() throws {
        let body = String(repeating: "x", count: LocalList.maxBodyLength)
        var big = LocalList()
        for i in 0..<300 {
            var it = item("i\(i)", "Item \(i)")
            it.body = body
            big.items.append(it)
        }
        let refusal = LocalListWidget.sizeRefusal(widgetId: "needs-me", list: big, now: now, calendar: utc)
        guard case .tooLarge? = refusal else { Issue.record("no refusal for \(big.items.count) items with 4,000-character bodies"); return }

        let dir = try listFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalListStore(url: dir.appendingPathComponent("needs-me.list.json"))
        try store.save(LocalList(items: Array(big.items.prefix(200))))
        #expect(throws: LocalListStore.ModifyError.self) {
            try store.modify({ l in
                var next = l
                next.items.append(contentsOf: big.items.suffix(100))
                return next
            }, check: { LocalListWidget.sizeRefusal(widgetId: "needs-me", list: $0, now: now, calendar: utc) })
        }

        // A list made too large by hand: the written widget stays under the
        // limit and keeps "+ Add" and the buttons of each item.
        let doc = LocalListWidget.fittingDocument(widgetId: "needs-me", list: big, now: now, calendar: utc)
        let text = JSONPrinter.print(doc)
        #expect(text.utf8.count <= LocalListWidget.byteLimit)
        guard case .valid(let d, _) = WidgetDecoder.decode(text, expectedId: "needs-me"), case .list(let p)? = d.panel else {
            Issue.record("the fitted widget is not readable"); return
        }
        #expect(p.actions.map(\.id) == ["freedesk.list.add"])
        #expect(p.allItems.count == 300 && p.allItems.allSatisfy { $0.actions.contains { $0.id == "freedesk.list.edit" } })
        #expect(p.note?.contains("too large") == true)
    }
}
