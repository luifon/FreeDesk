import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Cleared shortcuts")
struct ClearedShortcutsTests {
    static let clearedFixture = exampleConfigURL.deletingLastPathComponent()
        .appendingPathComponent("config-cleared-shortcuts.example.json")

    @Test("Cleared workspace and dictation shortcuts: valid, and the schema allows them")
    func clearedShortcuts() throws {
        let text = String(decoding: try Data(contentsOf: Self.clearedFixture), as: UTF8.self)
        let c = try #require(load(text).document, "\(load(text).issues)")
        #expect(c.workspaces.map(\.shortcut) == ["", ""])
        #expect(c.dictation.pt == "" && c.dictation.en == "")
        let (schema, _) = try JSONParser.parse(String(decoding: try Data(contentsOf: ConfigSchemaTests.schemaURL), as: UTF8.self))
        guard case .array(let options)? = schema["$defs"]?["hotkey"]?["anyOf"] else {
            Issue.record("hotkey has no anyOf"); return
        }
        #expect(options.contains(.object(JSONObject([("const", .string(""))]))))
    }
}
