import Foundation
import Testing
@testable import FreeDeskCore

/// A list document whose only item has `actions` (JSON text).
private func listWith(actions: String) -> String {
    widgetText(#""panel": {"kind": "list", "groups": [{"title": "Today", "items": [{"id": "t1", "title": "Task", "version": "v1", "actions": \#(actions)}]}]}"#)
}

private func firstItem(_ text: String) throws -> (ListPanel.Item, [ConfigIssue]) {
    let r = WidgetDecoder.decode(text, expectedId: "w")
    let d = try #require(r.document, "\(r.errors)")
    guard case .list(let p)? = d.panel else { throw CocoaError(.coderInvalidValue) }
    return (try #require(p.allItems.first), r.warnings)
}

private let whenAction = #"""
[{"id": "tasks.when", "label": "When", "edit": {"fields": [
  {"key": "planned", "label": "Do on", "kind": "date", "value": "2026-12-05"},
  {"key": "due", "label": "Deadline", "kind": "date", "value": null}]}}]
"""#

@Suite("Inline item editor")
struct ItemEditorTests {
    @Test("A button's edit is read with its date fields; an empty value is an empty field")
    func decode() throws {
        let (item, warnings) = try firstItem(listWith(actions: whenAction))
        #expect(warnings.isEmpty)
        let edit = try #require(item.actions.first?.edit)
        #expect(edit.fields == [
            ItemEditor.Field(key: "planned", label: "Do on", kind: .date, value: "2026-12-05"),
            ItemEditor.Field(key: "due", label: "Deadline", kind: .date, value: nil),
        ])
    }

    @Test("A field with a problem is left out with a warning; an editor without fields is dropped")
    func decodeProblems() throws {
        let actions = #"""
        [{"id": "a", "label": "A", "edit": {"fields": [
           {"key": "bad key", "label": "X"},
           {"key": "k", "label": "K", "kind": "time"},
           {"key": "d", "label": "D", "value": "2026-02-30"},
           {"key": "d", "label": "Again"}]}},
         {"id": "b", "label": "B", "edit": {"fields": []}},
         {"id": "c", "label": "C", "edit": "dates"},
         {"id": "e", "label": "E", "edit": {"fields": [{"label": "No key"}]}}]
        """#
        let (item, warnings) = try firstItem(listWith(actions: actions))
        #expect(item.actions.map(\.id) == ["a", "b", "c", "e"])
        #expect(item.actions[3].edit == nil)
        // Only "d" survives; its impossible day opens empty.
        #expect(item.actions[0].edit?.fields == [ItemEditor.Field(key: "d", label: "D", value: nil)])
        #expect(item.actions[1].edit == nil)
        #expect(item.actions[2].edit == nil)
        let messages = warnings.map(\.message).joined(separator: "\n")
        #expect(messages.contains("\"bad key\" is not a valid key"))
        #expect(messages.contains("unknown kind \"time\""))
        #expect(messages.contains("\"2026-02-30\" is not a day"))
        #expect(messages.contains("\"d\" is used by an earlier field"))
        #expect(messages.contains("a field needs a key and a label"))
        #expect(messages.contains("an editor without a usable field is left out"))
        #expect(messages.contains("expected an object, found a string"))
    }

    @Test("More than four fields: the first four are kept")
    func maxFields() throws {
        let fields = (1...6).map { #"{"key": "f\#($0)", "label": "F\#($0)"}"# }.joined(separator: ",")
        let (item, warnings) = try firstItem(listWith(actions: #"[{"id": "a", "label": "A", "edit": {"fields": [\#(fields)]}}]"#))
        #expect(item.actions[0].edit?.fields.map(\.key) == ["f1", "f2", "f3", "f4"])
        #expect(warnings.contains { $0.message.contains("has 6 fields") })
    }

    @Test("Days: only real YYYY-MM-DD days are accepted")
    func days() {
        #expect(ItemEditDay.parse("2026-12-05")! == (2026, 12, 5))
        #expect(ItemEditDay.parse("2028-02-29") != nil)
        #expect(ItemEditDay.parse("2026-02-29") == nil)
        #expect(ItemEditDay.parse("2026-13-01") == nil)
        #expect(ItemEditDay.parse("2026-1-05") == nil)
        #expect(ItemEditDay.parse("2026-12-05T10:00:00Z") == nil)
        #expect(ItemEditDay.parse("２０２６-12-05") == nil)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let d = ItemEditDay.date("2026-12-05", calendar: cal)!
        #expect(ItemEditDay.string(from: d, calendar: cal) == "2026-12-05")
    }

    @Test("Keys: letters, digits, _ and -, at most 32 characters")
    func keys() {
        #expect(ItemEditor.isValidKey("due_at-2"))
        #expect(!ItemEditor.isValidKey(""))
        #expect(!ItemEditor.isValidKey("a b"))
        #expect(!ItemEditor.isValidKey("a}"))
        #expect(!ItemEditor.isValidKey(String(repeating: "k", count: 33)))
    }

    @Test("A session sets and clears values, and passes an empty string for an empty field")
    func session() throws {
        let (item, _) = try firstItem(listWith(actions: whenAction))
        var s = try #require(ItemEditSession(item: item, action: item.actions[0]))
        #expect(s.version == "v1")
        #expect(!s.changed)
        #expect(s.arguments == ["planned": "2026-12-05", "due": ""])
        s.set("due", "2026-12-09")
        s.set("planned", nil)
        s.set("due", "not a day")      // ignored
        s.set("unknown", "2026-12-01") // ignored
        #expect(s.changed)
        #expect(s.arguments == ["planned": "", "due": "2026-12-09"])
        #expect(ItemEditSession(item: item, action: WidgetItemAction(id: "x", label: "X")) == nil)
    }

    @Test("Save uses the version the editor opened with; the editor closes when its item changed or left")
    func versions() throws {
        let (item, _) = try firstItem(listWith(actions: whenAction))
        let s = try #require(ItemEditSession(item: item, action: item.actions[0]))
        var newer = item
        newer.version = "v2"
        #expect(s.item(from: newer).version == "v1")
        #expect(s.survives(ListPanel(groups: [.init(title: nil, items: [item])])))
        #expect(!s.survives(ListPanel(groups: [.init(title: nil, items: [newer])])))
        #expect(!s.survives(ListPanel(groups: [])))
    }

    @Test("The command gets each field's value in {field:<key>}, in one pass")
    func resolve() {
        let configured = [ConfiguredAction(id: "tasks.when", command: ["tasks", "when", "{itemId}", "{itemVersion}", "--do={field:planned}", "--due={field:due}"])]
        let action = WidgetItemAction(id: "tasks.when", label: "When")
        #expect(WidgetActionResolver.resolve(action, itemId: "t1", itemVersion: "v1", configured: configured,
                                             fields: ["planned": "2026-12-05", "due": ""])
                == .command(["tasks", "when", "t1", "v1", "--do=2026-12-05", "--due="]))
        // A missing field is refused: an empty value would clear it.
        #expect(WidgetActionResolver.resolve(action, itemId: "t1", itemVersion: "v1", configured: configured, fields: ["planned": "2026-12-05"])
                == .missingField(key: "due"))
        #expect(WidgetActionResolver.resolve(action, itemId: "t1", itemVersion: "v1", configured: configured)
                == .missingField(key: "planned"))
        // A replaced value is not read again for placeholders.
        #expect(WidgetActionResolver.substitute(["{itemId}", "{field:a}"], itemId: "{itemVersion}", itemVersion: "7", fields: ["a": "{itemId}"])
                == ["{itemVersion}", "{itemId}"])
        // Other braces stay as they are.
        #expect(WidgetActionResolver.substitute(["{x} {itemId}"], itemId: "1", itemVersion: nil) == ["{x} 1"])
    }

    @Test("config.json accepts {field:<key>} and refuses an invalid key")
    func placeholders() {
        #expect(ConfiguredAction.isPlaceholder("{field:due}"))
        #expect(ConfiguredAction.isPlaceholder("{itemId}"))
        #expect(!ConfiguredAction.isPlaceholder("{field:}"))
        #expect(!ConfiguredAction.isPlaceholder("{field:a b}"))
        #expect(!ConfiguredAction.isPlaceholder("{itemTitle}"))
        #expect(ConfiguredAction.fieldKey("{field:planned}") == "planned")
    }

    @Test("Editor layout: one line per field, Save and Cancel at the bottom right")
    func layout() {
        let m = ListCardLayout.Measure { s, _ in CGFloat(s.count) * 6 }
        let l = ItemEditorLayout.layout(labels: ["Do on", "Deadline"], width: 400, measure: m)
        typealias M = ItemEditorLayout.Metrics
        #expect(l.fields.count == 2)
        #expect(l.fields[0].input.minX == l.fields[1].input.minX)
        #expect(l.fields[0].input.minX == 48 + M.gap)  // "Deadline" is 8 × 6 points
        #expect(l.fields[1].label.minY == l.fields[0].label.maxY)
        #expect(l.cancel.maxX == 400)
        #expect(l.save.maxX < l.cancel.minX)
        #expect(l.save.minY > l.fields[1].label.maxY)
        #expect(l.height == M.padTop + 2 * M.fieldLine + M.buttonsGap + M.buttonH)
    }

    @Test("A card with an open editor reserves its area between the info line and the body")
    func cardArea() throws {
        let m = ListCardLayout.Measure { s, _ in CGFloat(s.count) * 6 }
        let (item, _) = try firstItem(listWith(actions: whenAction))
        let closed = ListCardLayout.card(item, width: 400, expanded: true, measure: m)
        let open = ListCardLayout.card(item, width: 400, expanded: true, editorHeight: 80, measure: m)
        #expect(closed.editor == nil)
        let e = try #require(open.editor)
        #expect(open.height == closed.height + 80)
        #expect(e.height == 80)
        #expect(e.minX == ListCardLayout.contentX)
        #expect(e.minY >= (open.buttons.first?.maxY ?? 0))
        #expect((open.bodyLines.first?.y ?? 0) >= e.maxY)
    }
}
