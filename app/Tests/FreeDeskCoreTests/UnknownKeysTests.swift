import Foundation
import Testing
@testable import FreeDeskCore

/// Keys that this FreeDesk version does not know: kept, shown as warnings,
/// and written back unchanged. Values of known keys are still checked.
@Suite("Unknown configuration keys")
struct UnknownKeysTests {
    static let keptMessage = "not used by this FreeDesk version, kept in the file"

    /// The defaults with keys from a later version at the root, in a section,
    /// in the second workspace and in the dictation section.
    static func textWithUnknownKeys() throws -> String {
        var value = FreeDeskConfig.defaults.json()
        value["futureSection"] = .object(JSONObject([("enabled", .bool(true)), ("levels", .array([.int(1), .int(2)]))]))
        value["dock"]?["magnify"] = .double(1.5)
        guard case .array(var list)? = value["workspaces"] else { throw TestFailure("no workspaces") }
        list[1]["wallpaper"] = .string("blue")
        value["workspaces"] = .array(list)
        value["dictation"]?["model"] = .null
        return JSONPrinter.print(value)
    }

    struct TestFailure: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    @Test("A file with unknown keys is valid; each key is a warning with its line")
    func validWithWarnings() throws {
        let text = try Self.textWithUnknownKeys()
        let result = DocumentLoader.load(FreeDeskConfig.self, text: text)
        let c = try #require(result.document, "issues: \(result.issues)")
        #expect(c.workspaces.map(\.id) == FreeDeskConfig.defaults.workspaces.map(\.id))
        let warnings = DocumentLoader.warnings(c, text: text)
        #expect(Set(warnings.map(\.path.description)) ==
                ["futureSection", "dock.magnify", "workspaces[1].wallpaper", "dictation.model"])
        let lines = text.components(separatedBy: "\n")
        for w in warnings {
            let line = try #require(w.line, "\(w.path): no line")
            let key = w.path.components.last.map { c -> String in if case .key(let k) = c { k } else { "" } } ?? ""
            #expect(lines[line - 1].contains("\"\(key)\""), "\(w.path) at line \(line): \(lines[line - 1])")
            #expect(w.message.hasSuffix(Self.keptMessage))
        }
    }

    @Test("Writing the document puts every unknown key back with its value")
    func roundTrip() throws {
        let text = try Self.textWithUnknownKeys()
        let c = try #require(DocumentLoader.load(FreeDeskConfig.self, text: text).document)
        let (original, _) = try JSONParser.parse(text)
        let (written, _) = try JSONParser.parse(c.fileText())
        #expect(written["futureSection"] == original["futureSection"])
        #expect(written["dock"]?["magnify"] == .double(1.5))
        #expect(written["dictation"]?["model"] == .null)
        #expect(written["dictation"]?.objectKeys.contains("model") == true)
        guard case .array(let list)? = written["workspaces"] else { Issue.record("no workspaces"); return }
        #expect(list[1]["wallpaper"] == .string("blue"))
        #expect(list[0]["wallpaper"] == nil)
        // Reading the written text gives the same document again.
        #expect(DocumentLoader.load(FreeDeskConfig.self, text: c.fileText()).document == c)
    }

    @Test("A Settings change keeps the unknown keys; a known setting changes as asked")
    func editKeepsKeys() throws {
        let text = try Self.textWithUnknownKeys()
        var c = try #require(DocumentLoader.load(FreeDeskConfig.self, text: text).document)
        c.workspaces[1].name = "Home"
        c.dock.keepWindowsOffDock.toggle()
        let (written, _) = try JSONParser.parse(c.fileText())
        #expect(written["futureSection"]?["levels"] == .array([.int(1), .int(2)]))
        guard case .array(let list)? = written["workspaces"] else { Issue.record("no workspaces"); return }
        #expect(list[1]["name"] == .string("Home"))
        #expect(list[1]["wallpaper"] == .string("blue"))
    }

    @Test("A key in a workspace stays with that workspace when the list order changes")
    func followsWorkspaceId() throws {
        var c = try #require(DocumentLoader.load(FreeDeskConfig.self, text: try Self.textWithUnknownKeys()).document)
        let personal = c.workspaces[1].id
        c.workspaces.reverse()
        let (written, _) = try JSONParser.parse(c.fileText())
        guard case .array(let list)? = written["workspaces"] else { Issue.record("no workspaces"); return }
        #expect(list[0]["id"] == .string(personal))
        #expect(list[0]["wallpaper"] == .string("blue"))
        #expect(list[1]["wallpaper"] == nil)
        let warning = c.unknownKeys.warnings(in: written).first { $0.path.description.hasSuffix("wallpaper") }
        #expect(warning?.path.description == "workspaces[0].wallpaper")
    }

    @Test("A key of a removed workspace is not written back")
    func removedObject() throws {
        var c = try #require(DocumentLoader.load(FreeDeskConfig.self, text: try Self.textWithUnknownKeys()).document)
        c.workspaces.removeLast()
        let written = c.json()
        guard case .array(let list)? = written["workspaces"] else { Issue.record("no workspaces"); return }
        #expect(list.allSatisfy { $0["wallpaper"] == nil })
        #expect(!c.unknownKeys.warnings(in: written).contains { $0.path.description.hasSuffix("wallpaper") })
        #expect(written["futureSection"] != nil)
    }

    @Test("An invalid value of a known key still rejects the file; unknown keys are not listed as problems")
    func invalidKnownValue() throws {
        let text = try Self.textWithUnknownKeys()
            .replacingOccurrences(of: #""keepWindowsOffDock": true"#, with: #""keepWindowsOffDock": "yes""#)
            .replacingOccurrences(of: #""keepWindowsOffDock": false"#, with: #""keepWindowsOffDock": "yes""#)
        let issues = DocumentLoader.load(FreeDeskConfig.self, text: text).issues
        #expect(issues.map(\.path.description) == ["dock.keepWindowsOffDock"])
        #expect(issues.first?.message == "expected true or false, found a string")
    }

    @Test("A misspelled key is kept with a suggestion; the known key takes its default")
    func misspelledKey() throws {
        var value = FreeDeskConfig.defaults.json()
        value["dock"]?["keepWindowsOfDock"] = .bool(false)
        let text = JSONPrinter.print(value)
        let c = try #require(DocumentLoader.load(FreeDeskConfig.self, text: text).document)
        let w = try #require(DocumentLoader.warnings(c, text: text).first)
        #expect(w.path.description == "dock.keepWindowsOfDock")
        #expect(w.message == "unknown key \"keepWindowsOfDock\"; did you mean \"keepWindowsOffDock\"?; \(Self.keptMessage)")
    }

    @Test("JSONDecoder keeps unknown keys too")
    func codable() throws {
        let data = Data(try Self.textWithUnknownKeys().utf8)
        let c = try JSONDecoder().decode(FreeDeskConfig.self, from: data)
        #expect(c.unknownKeys.entries.count == 4)
        #expect(c.json()["futureSection"]?["enabled"] == .bool(true))
    }

    @Test("layouts.json keeps an unknown key with its workspace layout")
    func layouts() throws {
        let text = """
        {
          "schemaVersion": 1,
          "workspaces": [
            {"workspace": "work", "savedAt": "2026-12-04T08:00:00Z", "windows": [], "pinned": true},
            {"workspace": "personal", "savedAt": "2026-12-04T08:00:00Z", "windows": []}
          ]
        }
        """
        var l = try #require(DocumentLoader.load(SavedLayouts.self, text: text).document)
        #expect(l.unknownKeys.warnings(in: l.json()).map(\.path.description) == ["workspaces[0].pinned"])
        l.workspaces.reverse()
        guard case .array(let list) = l.json()["workspaces"] ?? .null else { Issue.record("no list"); return }
        #expect(list[1]["workspace"] == .string("work"))
        #expect(list[1]["pinned"] == .bool(true))
        #expect(list[0]["pinned"] == nil)
    }
}

@Suite("Unknown configuration keys in the store", .serialized)
struct UnknownKeysStoreTests {
    @Test("The store applies a file with unknown keys, lists them, and keeps them on a Settings save")
    func storeKeepsKeys() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        let text = try UnknownKeysTests.textWithUnknownKeys()
        try atomicWrite(text, to: file)
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        let state = try #require(h.last)
        #expect(state.fileIssues.isEmpty)
        #expect(state.warnings.count == 4)
        #expect(state.warnings.allSatisfy { $0.line != nil })

        var c = state.active
        c.workspaces[0].name = "Deep work"
        let result = try h.sync { try $0.update(c, base: state.active) }
        #expect(result == .saved)
        let saved = try String(contentsOf: file, encoding: .utf8)
        let (value, _) = try JSONParser.parse(saved)
        let (original, _) = try JSONParser.parse(text)
        #expect(value["futureSection"] == original["futureSection"])
        #expect(value["dock"]?["magnify"] == .double(1.5))
        #expect(saved.contains(#""name": "Deep work""#))
        #expect(h.last?.warnings.count == 4)
        let lines = saved.components(separatedBy: "\n")
        for w in h.last?.warnings ?? [] {
            let line = try #require(w.line)
            #expect(lines[line - 1].contains(w.path.description.split(separator: ".").last.map(String.init) ?? "-"))
        }
        h.sync { $0.stop() }
    }

    @Test("A save merged with another program's edit keeps the unknown keys of both")
    func mergeKeepsKeys() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        try atomicWrite(try UnknownKeysTests.textWithUnknownKeys(), to: file)
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        let base = try #require(h.last?.active)

        // Another program adds one more unknown key and renames a workspace.
        var theirs = base.json()
        theirs["laterKey"] = .string("x")
        guard case .array(var list)? = theirs["workspaces"] else { Issue.record("no workspaces"); return }
        list[1]["name"] = .string("Home")
        theirs["workspaces"] = .array(list)
        try atomicWrite(JSONPrinter.print(theirs), to: file)

        var ours = base
        ours.dock.keepWindowsOffDock.toggle()
        let result = try h.sync { try $0.update(ours, base: base) }
        guard case .merged = result else { Issue.record("not merged: \(result)"); return }
        let (saved, _) = try JSONParser.parse(try String(contentsOf: file, encoding: .utf8))
        #expect(saved["laterKey"] == .string("x"))
        #expect(saved["futureSection"]?["enabled"] == .bool(true))
        #expect(saved["dock"]?["keepWindowsOffDock"] == .bool(ours.dock.keepWindowsOffDock))
        guard case .array(let out)? = saved["workspaces"] else { Issue.record("no workspaces"); return }
        #expect(out[1]["name"] == .string("Home"))
        #expect(out[1]["wallpaper"] == .string("blue"))
        #expect(h.last?.warnings.count == 5)
        h.sync { $0.stop() }
    }
}

private extension JSONValue {
    var objectKeys: [String] {
        if case .object(let o) = self { return o.keys }
        return []
    }
}
