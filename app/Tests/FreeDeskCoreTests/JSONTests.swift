import Foundation
import Testing
@testable import FreeDeskCore

@Suite("JSON parser and printer")
struct JSONTests {
    @Test("Parser keeps key order and integer types")
    func order() throws {
        let (v, _) = try JSONParser.parse(#"{"b": 1, "a": 2.5, "c": [true, null, "x"]}"#)
        guard case .object(let o) = v else { Issue.record("not an object"); return }
        #expect(o.keys == ["b", "a", "c"])
        #expect(o["b"] == .int(1))
        #expect(o["a"] == .double(2.5))
        #expect(o["c"] == .array([.bool(true), .null, .string("x")]))
    }

    @Test("Source map records the line of each key and list item")
    func lines() throws {
        let text = """
        {
          "a": 1,
          "list": [
            "x",
            { "k": true }
          ]
        }
        """
        let (_, map) = try JSONParser.parse(text)
        #expect(map.line(for: JSONPath("a")) == 2)
        #expect(map.line(for: JSONPath("list")) == 3)
        #expect(map.line(for: JSONPath("list[0]")) == 4)
        #expect(map.line(for: JSONPath("list[1].k")) == 5)
        // A missing key falls back to the nearest value that exists.
        #expect(map.line(for: JSONPath("list[1].missing")) == 5)
    }

    @Test("Syntax errors name the line and column", arguments: [
        ("{\n  \"a\": 1,\n}", 3, "a comma before } is not allowed in JSON"),
        ("{\n  \"a\": 1\n  \"b\": 2\n}", 3, "expected , or } after the value of \"a\""),
        ("{\"a\": 'x'}", 1, "strings need double quotes (\")"),
        ("{\"a\": 1, \"a\": 2}", 1, "the key \"a\" appears twice in this object"),
        ("", 1, "the file is empty"),
        ("{\"a\": [1, 2,]}", 1, "a comma before ] is not allowed in JSON"),
        ("{\"a\": 01}", 1, "numbers cannot start with 0"),
        ("{} x", 1, "unexpected text after the end of the document"),
        ("// note\n{}", 1, "comments are not allowed in JSON"),
    ])
    func syntaxErrors(text: String, line: Int, message: String) {
        #expect(throws: JSONSyntaxError.self) { try JSONParser.parse(text) }
        do {
            _ = try JSONParser.parse(text)
        } catch {
            #expect(error.line == line)
            #expect(error.message == message)
        }
    }

    @Test("Strings: escapes and surrogate pairs")
    func strings() throws {
        let (v, _) = try JSONParser.parse(#"["a\"b\\c\/d\n", "é😀", "ação"]"#)
        #expect(v == .array([.string("a\"b\\c/d\n"), .string("é😀"), .string("ação")]))
    }

    @Test("Printer output parses back to the same value")
    func printerRoundTrip() throws {
        let value = JSONValue.object(JSONObject([
            ("z", .int(1)), ("a", .array([.string("x"), .double(0.5), .null])),
            ("nested", .object(JSONObject([("q", .string("line\nbreak \"quoted\"")), ("list", .array([]))]))),
            ("empty", .object(JSONObject())),
        ]))
        let text = JSONPrinter.print(value)
        let (back, _) = try JSONParser.parse(text)
        #expect(back == value)
        #expect(text.hasSuffix("}\n"))
    }

    @Test("Printer puts short plain lists and objects on one line")
    func inline() {
        let value = JSONValue.object(JSONObject([
            ("cpu", .array([.int(70), .int(90)])),
            ("clock", .object(JSONObject([("city", .string("Tokyo")), ("short", .string("TYO"))]))),
        ]))
        #expect(JSONPrinter.print(value) == """
        {
          "cpu": [70, 90],
          "clock": { "city": "Tokyo", "short": "TYO" }
        }

        """)
    }

    @Test("Paths: written form and parsing")
    func paths() {
        #expect(JSONPath("workspaces[0].apps[2]").description == "workspaces[0].apps[2]")
        #expect(JSONPath([.key("actions"), .key("tasks.done")]).description == #"actions["tasks.done"]"#)
        #expect(JSONPath.root.description == "(top level)")
        #expect(JSONPath("a.b[1]").hasPrefix(JSONPath("a")))
    }
}

@Suite("Hotkeys and command text")
struct HotkeyAndCommandTests {
    @Test("Hotkey parsing and canonical form", arguments: [
        ("cmd+opt+1", "cmd+opt+1", "⌥⌘1"),
        ("Opt + Shift + Space", "opt+shift+space", "⌥⇧Space"),
        ("alt+command+f5", "cmd+opt+f5", "⌥⌘F5"),
        ("ctrl+esc", "ctrl+escape", "⌃⎋"),
    ])
    func parse(text: String, canonical: String, symbols: String) throws {
        let h = try Hotkey.parse(text)
        #expect(h.description == canonical)
        #expect(h.symbols == symbols)
        #expect(h.keyCode >= 0)
    }

    @Test("Hotkey errors", arguments: [
        ("", Hotkey.ParseError.empty),
        ("cmd+opt", .noKey),
        ("space", .noModifier),
        ("cmd+a+b", .twoKeys("a", "b")),
        ("cmd+cmd+a", .repeatedModifier("cmd")),
        ("hyper+a", .unknownPart("hyper")),
    ])
    func errors(text: String, expected: Hotkey.ParseError) {
        #expect(throws: expected) { try Hotkey.parse(text) }
    }

    @Test("Key codes match Carbon for keys used by the defaults")
    func keyCodes() throws {
        #expect(try Hotkey.parse("cmd+opt+1").keyCode == 0x12)
        #expect(try Hotkey.parse("cmd+opt+2").keyCode == 0x13)
        #expect(try Hotkey.parse("opt+space").keyCode == 0x31)
        #expect(Hotkey.keyName(forKeyCode: 0x31) == "space")
    }

    @Test("Command text splits like a shell and joins back", arguments: [
        ("prog a b", ["prog", "a", "b"]),
        ("prog 'two words' \"x \\\"y\\\"\"", ["prog", "two words", "x \"y\""]),
        ("a\\ b  c", ["a b", "c"]),
        ("prog ''", ["prog", ""]),
        ("", []),
    ])
    func split(line: String, words: [String]) throws {
        #expect(try CommandText.split(line) == words)
        #expect(try CommandText.split(CommandText.join(words)) == words)
    }

    @Test("Command text errors")
    func splitErrors() {
        #expect(throws: CommandText.SplitError.unclosedQuote("'")) { try CommandText.split("a 'b") }
        #expect(throws: CommandText.SplitError.unclosedQuote("\"")) { try CommandText.split("a \"b") }
        #expect(throws: CommandText.SplitError.trailingBackslash) { try CommandText.split("a \\") }
    }

    @Test("Join quotes only words that need it")
    func joinQuoting() {
        #expect(CommandText.join(["~/bin/x", "{itemId}", "it's here"]) == #"~/bin/x {itemId} 'it'\''s here'"#)
    }
}
