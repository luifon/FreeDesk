import Foundation
import Testing
@testable import FreeDeskCore

/// The synthetic example committed in `docs/examples/`.
let exampleConfigURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("docs/examples/config.example.json")

func exampleText() throws -> String {
    String(decoding: try Data(contentsOf: exampleConfigURL), as: UTF8.self)
}

/// The example with `schemaVersion` 1, for tests of a migration from
/// version 1. Its content is already in the current shape (the steps leave
/// parts that are already new unchanged).
func exampleV1Text() throws -> String {
    try exampleText().replacingOccurrences(of: #""schemaVersion": \#(FreeDeskConfig.currentSchemaVersion)"#,
                                           with: #""schemaVersion": 1"#)
}

func load(_ text: String) -> LoadResult<FreeDeskConfig> {
    DocumentLoader.load(FreeDeskConfig.self, text: text)
}

/// The issues for a config whose text is the example with `edit` applied to
/// its document.
func issues(editing edit: (inout JSONValue) -> Void) throws -> [ConfigIssue] {
    var (value, _) = try JSONParser.parse(try exampleText())
    edit(&value)
    return load(JSONPrinter.print(value)).issues
}

@Suite("Configuration model")
struct ConfigModelTests {
    @Test("The example config decodes with every section")
    func decodeExample() throws {
        let result = load(try exampleText())
        let c = try #require(result.document, "issues: \(result.issues)")
        #expect(c.schemaVersion == FreeDeskConfig.currentSchemaVersion)
        #expect(c.workspaces.map(\.name) == ["Work", "Personal"])
        #expect(c.workspaces[0].allApps.contains(.instance("research")))
        #expect(c.workspaces[0].groups.map(\.name) == ["Browsers"])
        #expect(c.workspaces[0].folderEntries == [FolderEntry(path: "~/Documents/Example", label: "Example")])
        #expect(c.dock.hideApps == [HideRule(kind: .bundleId, value: "com.google.chrome.for.testing"),
                                    HideRule(kind: .namePattern, value: "Chromium")])
        #expect(c.dock.instances.first?.startCommand.first == "/usr/bin/open")
        #expect(c.dock.appWidgets == [AppWidget(bundleId: "com.spotify.client", widget: "spotify")])
        #expect(c.widgets.system.cpu == ThresholdPair(70, 90))
        #expect(c.widgets.clocks.map(\.short) == ["NY", "TYO"])
        #expect(c.widgets.custom.map(\.id) == ["news", "weather", "finance", "tasks"])
        #expect(c.widgets.custom[3].dismissUntilChanged)
        #expect(c.widgets.custom[3].tagColors == [TagColor(tag: "Home", color: "#62dcff"), TagColor(tag: "Errands", color: "#73e9ac")])
        #expect(c.widgets.custom[3].color(ofTag: "Errands") == HexColor(hex: "#73e9ac"))
        #expect(c.widgets.custom[3].color(ofTag: "Garden") == nil)
        #expect(c.actions.map(\.id) == ["tasks.done", "tasks.open"])
        #expect(c.quickActions.map(\.action.kind) == [.builtIn, .command, .shortcut, .builtIn])
        #expect(c.notch.pages == ["meetings", "news", "weather", "finance"])
    }

    @Test("The example file is in the form FreeDesk writes")
    func exampleIsCanonical() throws {
        let text = try exampleText()
        let c = try #require(load(text).document)
        #expect(c.fileText() == text)
    }

    @Test("Round trip: decode → encode → decode is equal")
    func roundTrip() throws {
        let c = try #require(load(try exampleText()).document)
        let again = try #require(load(c.fileText()).document)
        #expect(again == c)
        #expect(again.fileText() == c.fileText())
    }

    @Test("Round trip of the defaults")
    func defaultsRoundTrip() throws {
        #expect(ConfigValidator.validate(.defaults).isEmpty)
        let back = try #require(load(FreeDeskConfig.defaults.fileText()).document)
        #expect(back == .defaults)
    }

    /// The config with the lists that come from JSON objects (keyed by id,
    /// bundle id, calendar title or row tag) put in key order. `JSONDecoder` does not
    /// give the order of an object's keys (see the Codable bridge of
    /// `JSONValue`), so after a pass through it these lists can be in any
    /// order. FreeDesk's own files keep the order (`JSONParser`).
    private func keyOrdered(_ c: FreeDeskConfig) -> FreeDeskConfig {
        var c = c
        c.actions.sort { $0.id < $1.id }
        c.dock.appWidgets.sort { $0.bundleId < $1.bundleId }
        c.dock.appLabels.sort { $0.bundleId < $1.bundleId }
        c.widgets.calendar.calendars.sort { $0.title < $1.title }
        for i in c.widgets.custom.indices { c.widgets.custom[i].tagColors.sort { $0.tag < $1.tag } }
        return c
    }

    @Test("Codable: JSONDecoder and JSONEncoder give the same value, except the order of keyed lists")
    func codable() throws {
        let c = try #require(load(try exampleText()).document)
        #expect(c.actions.count > 1, "the example needs several actions to test the order")
        let data = try JSONEncoder().encode(c)
        #expect(keyOrdered(try JSONDecoder().decode(FreeDeskConfig.self, from: data)) == keyOrdered(c))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FreeDeskConfig.self, from: Data(#"{"schemaVersion": 1, "workspaces": []}"#.utf8))
        }
    }

    @Test("Missing sections take the defaults an existing file always had (fileDefaults)")
    func partial() throws {
        let c = try #require(load(#"{"schemaVersion": 2, "workspaces": [{"id": "a", "name": "A", "shortcut": "cmd+opt+1"}]}"#).document)
        #expect(c.dock == DockSettings())
        #expect(c.widgets == FreeDeskConfig.fileDefaults.widgets)
        #expect(c.notch == FreeDeskConfig.fileDefaults.notch)
        #expect(c.workspaces[0].items.isEmpty)
    }
}

@Suite("Configuration validation")
struct ConfigValidationTests {
    /// One invalid field each: the path and the message that must be reported.
    nonisolated(unsafe) static let cases: [(String, (inout JSONValue) -> Void, String, String)] = [
        ("empty workspace name", { $0["workspaces"] = workspaces($0) { $0[0]["name"] = .string(" ") } },
         "workspaces[0].name", "must not be empty"),
        ("duplicate workspace name", { $0["workspaces"] = workspaces($0) { $0[1]["name"] = .string("work") } },
         "workspaces[1].name", "\"work\" is already the name of workspaces[0]"),
        ("invalid workspace id", { $0["workspaces"] = workspaces($0) { $0[0]["id"] = .string("Work Space") } },
         "workspaces[0].id", "\"Work Space\" may use only a-z, 0-9 and - (starting with a letter or digit)"),
        ("duplicate workspace id", { $0["workspaces"] = workspaces($0) { $0[1]["id"] = .string("work") } },
         "workspaces[1].id", "\"work\" is already the id of workspaces[0]"),
        ("shortcut without modifier", { $0["workspaces"] = workspaces($0) { $0[0]["shortcut"] = .string("1") } },
         "workspaces[0].shortcut", "\"1\" needs at least one modifier (cmd, ctrl, opt or shift)"),
        ("shortcut used twice", { $0["workspaces"] = workspaces($0) { $0[1]["shortcut"] = .string("opt+cmd+1") } },
         "workspaces[1].shortcut", "⌥⌘1 is already used by workspaces[0].shortcut"),
        ("unknown instance", { $0["workspaces"] = workspaces($0) {
            $0[0]["items"] = .array([.object(JSONObject([("instance", .string("nope"))]))]) } },
         "workspaces[0].items[0].instance", "there is no instance rule \"nope\" in dock.instances"),
        ("unknown widget", { $0["workspaces"] = workspaces($0) {
            $0[1]["items"] = .array([.object(JSONObject([("widget", .string("weather-radar"))]))]) } },
         "workspaces[1].items[0].widget", ConfigValidator.unknownWidgetMessage("weather-radar", .defaults)),
        ("link without scheme", { $0["workspaces"] = workspaces($0) {
            $0[0]["items"] = .array([.object(JSONObject([("link", .string("example.com")), ("label", .string("x"))]))]) } },
         "workspaces[0].items[0].link", "\"example.com\" is not a URL with a scheme (for example https://example.com)"),
        ("item with two kinds", { $0["workspaces"] = workspaces($0) {
            $0[0]["items"] = .array([.object(JSONObject([("app", .string("com.example.a")), ("widget", .string("calendar"))]))]) } },
         "workspaces[0].items[0]", "set only one of \"app\", \"widget\""),
        ("widget in a group", { $0["workspaces"] = workspaces($0) {
            $0[0]["items"] = .array([.object(JSONObject([("group", .string("g")), ("name", .string("G")), ("apps", .array([
                .object(JSONObject([("app", .string("com.example.a"))])), .object(JSONObject([("widget", .string("calendar"))])),
            ]))]))]) } },
         "workspaces[0].items[0].apps[1]", "a group holds only apps and instances, not a widget"),
        ("unknown display", { $0["dock"]?["display"] = .string("left") },
         "dock.display", "\"left\" is not a display; use \"built-in\", \"main\" or \"uuid:<display UUID>\""),
        ("unknown visibility", { $0["dock"]?["visibility"] = .string("sometimes") },
         "dock.visibility", "unknown value \"sometimes\"; expected one of \"always-hidden-in-full-screen\", \"auto-hide\""),
        ("hide rule with both keys", { $0["dock"]?["hideApps"] = .array([.object(JSONObject([
            ("bundleId", .string("a")), ("namePattern", .string("b"))]))]) },
         "dock.hideApps[0]", "set either \"bundleId\" or \"namePattern\", not both"),
        ("instance without argument", { if case .array(var list)? = $0["dock"]?["instances"] {
            list[0]["argumentContains"] = .string(""); $0["dock"]?["instances"] = .array(list) } },
         "dock.instances[0].argumentContains",
         "must not be empty: it is the only way to tell the instance from the app's other processes"),
        ("app widget unknown", { $0["dock"]?["appWidgets"] = .object(JSONObject([("com.spotify.client", .string("radio"))])) },
         "dock.appWidgets.com.spotify.client", ConfigValidator.unknownWidgetMessage("radio", .defaults)),
        ("app label empty", { $0["dock"]?["appLabels"] = .object(JSONObject([("com.example.mail", .string(" "))])) },
         "dock.appLabels.com.example.mail", "the label must not be empty; remove the entry to use the default label"),
        ("cpu amber above red", { $0["widgets"]?["system"]?["cpu"] = .array([.int(95), .int(90)]) },
         "widgets.system.cpu", "amber (95) must be lower than red (90)"),
        ("cpu one value", { $0["widgets"]?["system"]?["cpu"] = .array([.int(95)]) },
         "widgets.system.cpu", "expected two numbers [amber, red], found 1"),
        ("storage order", { $0["widgets"]?["system"]?["storageFreeGB"] = .array([.int(50), .int(100)]) },
         "widgets.system.storageFreeGB", "amber (50) must be higher than red (100): amber shows first as free space falls"),
        ("bad time zone", { $0["widgets"]?["clocks"] = .array([.object(JSONObject([
            ("city", .string("X")), ("short", .string("X")), ("timeZone", .string("Mars/Base"))]))]) },
         "widgets.clocks[0].timeZone", "\"Mars/Base\" is not a time zone id (for example America/New_York)"),
        ("screenshots keep zero", { $0["widgets"]?["screenshots"]?["keep"] = .int(0) },
         "widgets.screenshots.keep", "must be from 1 to 100"),
        ("focus as text", { $0["widgets"]?["focus"]?["focus"] = .string("25") },
         "widgets.focus.focus", "expected a whole number, found a string"),
        ("custom widget with built-in id", { $0["widgets"]?["custom"] = .array([.object(JSONObject([
            ("id", .string("calendar")), ("file", .string("c.widget.json"))]))]) },
         "widgets.custom[0].id", "\"calendar\" is the id of a built-in widget; choose another id"),
        ("custom widget file", { $0["widgets"]?["custom"] = .array([.object(JSONObject([
            ("id", .string("tasks")), ("file", .string("../tasks.json"))]))]) },
         "widgets.custom[0].file", "\"../tasks.json\" must be a file name ending in .widget.json (the file is in the widgets folder)"),
        ("unknown surface", { $0["widgets"]?["custom"] = .array([.object(JSONObject([
            ("id", .string("tasks")), ("file", .string("tasks.widget.json")), ("surfaces", .array([.string("menu")]))]))]) },
         "widgets.custom[0].surfaces[0]", "unknown surface \"menu\"; expected \"dock\" or \"notch\""),
        ("tag color", { $0["widgets"]?["custom"] = .array([.object(JSONObject([
            ("id", .string("tasks")), ("file", .string("tasks.widget.json")),
            ("tagColors", .object(JSONObject([("Home", .string("blue"))])))]))]) },
         "widgets.custom[0].tagColors.Home", "\"blue\" is not a color such as \"#4d9fff\""),
        ("tag color type", { $0["widgets"]?["custom"] = .array([.object(JSONObject([
            ("id", .string("tasks")), ("file", .string("tasks.widget.json")),
            ("tagColors", .object(JSONObject([("Home", .int(3))])))]))]) },
         "widgets.custom[0].tagColors.Home", "expected a color such as \"#4d9fff\", found a number"),
        ("action placeholder", { $0["actions"] = .object(JSONObject([("tasks.done", .object(JSONObject([
            ("command", .array([.string("x"), .string("{itemTitle}")]))])))])) },
         "actions.tasks.done.command[1]", "unknown placeholder {itemTitle}; only {itemId}, {itemVersion} and {field:<key>} (key: 1 to 32 of A-Z a-z 0-9 _ -) are replaced"),
        ("action without command", { $0["actions"] = .object(JSONObject([("tasks.done", .object(JSONObject()))])) },
         "actions.tasks.done.command", "missing; expected a list [program, arguments…]"),
        ("quick action with two kinds", { $0["quickActions"] = .array([.object(JSONObject([
            ("label", .string("x")), ("icon", .string("bolt")), ("builtIn", .string("mic-mute")), ("shell", .string("ls"))]))]) },
         "quickActions[0]", "set only one of \"builtIn\", \"shell\""),
        ("unknown built-in quick action", { $0["quickActions"] = .array([.object(JSONObject([
            ("label", .string("x")), ("icon", .string("bolt")), ("builtIn", .string("teleport"))]))]) },
         "quickActions[0].builtIn",
         "unknown built-in action \"teleport\"; expected one of focus-start, mic-mute, switch-workspace, save-layout, dock-settings"),
        ("unknown notch page", { $0["notch"]?["pages"] = .array([.string("meetings"), .string("stocks")]) },
         "notch.pages[1]", "unknown page \"stocks\"; use meetings or the id of a widgets.custom entry with the surface \"notch\" (now: meetings, news, weather, finance)"),
        ("wrong type", { $0["dock"]?["keepWindowsOffDock"] = .string("yes") },
         "dock.keepWindowsOffDock", "expected true or false, found a string"),
        ("no workspaces", { $0["workspaces"] = .array([]) },
         "workspaces", "needs at least one workspace"),
    ]

    /// Applies `edit` to the `workspaces` list of `doc`.
    static func workspaces(_ doc: JSONValue, _ edit: (inout [JSONValue]) -> Void) -> JSONValue {
        guard case .array(var list)? = doc["workspaces"] else { return .array([]) }
        edit(&list)
        return .array(list)
    }

    @Test("Each invalid field is rejected with its message", arguments: 0..<cases.count)
    func invalidField(_ index: Int) throws {
        let (name, edit, path, message) = Self.cases[index]
        let found = try issues(editing: edit)
        let match = found.first { $0.path.description.replacingOccurrences(of: "[\"", with: ".").replacingOccurrences(of: "\"]", with: "") == path }
        #expect(match?.message == message, "\(name): got \(found)")
        #expect(match?.line != nil, "\(name): no line number")
    }

    @Test("The reported line is the line of the wrong value")
    func lineOfIssue() throws {
        var text = try exampleText()
        text = text.replacingOccurrences(of: #""keep": 9"#, with: #""keep": 0"#)
        let issue = try #require(load(text).issues.first)
        let expected = text.components(separatedBy: "\n").firstIndex { $0.contains(#""keep": 0"#) }! + 1
        #expect(issue.path.description == "widgets.screenshots.keep")
        #expect(issue.line == expected)
    }

    @Test("Broken JSON is reported with its line")
    func brokenJSON() throws {
        let text = try exampleText().replacingOccurrences(of: #""name": "Personal","#, with: #""name": "Personal""#)
        let issues = load(text).issues
        #expect(issues.count == 1)
        #expect(issues[0].message.hasPrefix("JSON syntax error: expected , or } after the value of \"name\""))
        let nameLine = text.components(separatedBy: "\n").firstIndex { $0.contains(#""name": "Personal""#) }! + 1
        #expect(issues[0].line == nameLine + 1)
    }

    @Test("All problems are reported in one pass")
    func manyIssues() throws {
        let found = try issues {
            $0["dock"]?["display"] = .string("left")
            $0["widgets"]?["screenshots"]?["keep"] = .int(0)
            $0["notch"]?["pages"] = .array([])
        }
        #expect(Set(found.map(\.path.description)) == ["dock.display", "widgets.screenshots.keep", "notch.pages"])
    }
}

@Suite("Configuration migration")
struct ConfigMigrationTests {
    /// A dummy version 2: `workspaces` was called `spaces` in version 1.
    static let dummy = ConfigMigrator(targetVersion: 2, steps: [
        ConfigMigration(from: 1, summary: "rename spaces to workspaces") { o in o.rename("spaces", to: "workspaces") },
    ])

    @Test("Version 1 → 2 with a dummy change")
    func migrate() throws {
        let v1 = try exampleV1Text()
            .replacingOccurrences(of: #""workspaces":"#, with: #""spaces":"#)
        let result = DocumentLoader.load(FreeDeskConfig.self, text: v1, migrator: Self.dummy)
        guard case .valid(let c, let from) = result else { Issue.record("not valid: \(result.issues)"); return }
        #expect(from == 1)
        #expect(c.schemaVersion == 2)
        #expect(c.workspaces.map(\.id) == ["work", "personal"])
    }

    @Test("Legacy dictation is removed while other actions, shortcuts and unknown keys survive")
    func retireDictation() throws {
        let text = """
        {
          "schemaVersion": 3,
          "workspaces": [{ "id": "work", "name": "Work", "shortcut": "opt+space", "items": [] }],
          "dictation": { "pt": "opt+space", "en": "opt+shift+space", "command": ["example-dictate"] },
          "quickActions": [
            { "label": "Portuguese", "builtIn": "dictate-pt" },
            { "label": "Microphone", "builtIn": "mic-mute", "futureOption": true },
            { "label": "English", "builtIn": "dictate-en" },
            { "label": "Orca", "command": ["/usr/bin/open", "-a", "Orca"] }
          ]
        }
        """
        let result = load(text)
        guard case .valid(let config, migratedFrom: 3) = result else {
            Issue.record("legacy config failed to migrate: \(result.issues)")
            return
        }
        #expect(config.workspaces.first?.shortcut == "opt+space")
        #expect(config.quickActions.map(\.action) == [.builtIn("mic-mute"), .command(["/usr/bin/open", "-a", "Orca"])])
        let written = config.json()
        #expect(written["dictation"] == nil)
        guard case .array(let actions)? = written["quickActions"] else {
            Issue.record("missing quick actions")
            return
        }
        #expect(actions.first?["futureOption"] == .bool(true))
        #expect(load(config.fileText()).document == config)
        #expect(try JSONDecoder().decode(FreeDeskConfig.self, from: Data(text.utf8)) == config)
    }

    @Test("A document at the target version is unchanged")
    func noOp() throws {
        let (doc, _) = try JSONParser.parse(try exampleText())
        let r = try ConfigMigrator.standard.migrate(doc)
        #expect(!r.migrated)
        #expect(r.document == doc)
    }

    @Test("A newer version is refused with a message")
    func newer() throws {
        let text = try exampleText().replacingOccurrences(of: #""schemaVersion": \#(FreeDeskConfig.currentSchemaVersion)"#, with: #""schemaVersion": 7"#)
        let issues = load(text).issues
        #expect(issues == [ConfigIssue(path: JSONPath("schemaVersion"),
                                       message: "version 7 was written by a newer FreeDesk; this FreeDesk reads versions up to \(FreeDeskConfig.currentSchemaVersion)",
                                       line: 2)])
    }

    @Test("A missing step is reported")
    func missingStep() {
        let m = ConfigMigrator(targetVersion: 3, steps: [ConfigMigration(from: 1, summary: "x") { _ in }])
        #expect(throws: ConfigMigrator.Failure.missingStep(from: 2)) {
            try m.migrate(.object(JSONObject([("schemaVersion", .int(1))])))
        }
    }

    @Test("A missing schemaVersion is reported")
    func missingVersion() {
        let issues = load(#"{"workspaces": []}"#).issues
        #expect(issues.first?.path == JSONPath("schemaVersion"))
        #expect(issues.first?.message == "missing; expected a whole number (the schema version)")
    }
}

@Suite("Saved layouts")
struct SavedLayoutsTests {
    static let text = """
    {
      "schemaVersion": 1,
      "workspaces": [
        {
          "workspace": "work",
          "savedAt": "2026-12-04T09:00:00Z",
          "windows": [
            { "app": "com.apple.mail", "title": "Inbox", "display": "37D8832A-2D66-02CA-B9F7-8F30A301B230", "frame": [0, 25, 800, 600.5] }
          ]
        }
      ]
    }
    """

    @Test("Decode, round trip, and set/remove")
    func roundTrip() throws {
        let result = DocumentLoader.load(SavedLayouts.self, text: Self.text)
        var l = try #require(result.document, "\(result.issues)")
        #expect(l.layout(for: "work")?.windows.first?.frame.height == 600.5)
        #expect(DocumentLoader.load(SavedLayouts.self, text: l.fileText()).document == l)
        l.set(WorkspaceLayout(workspace: "personal", savedAt: "2026-12-04T10:00:00Z", windows: []))
        l.remove(workspace: "work")
        #expect(l.workspaces.map(\.workspace) == ["personal"])
    }

    @Test("Invalid display and frame are rejected")
    func invalid() {
        let bad = Self.text
            .replacingOccurrences(of: "37D8832A-2D66-02CA-B9F7-8F30A301B230", with: "left")
            .replacingOccurrences(of: "800, 600.5", with: "0, 600")
        let paths = DocumentLoader.load(SavedLayouts.self, text: bad).issues.map(\.path.description)
        #expect(paths == ["workspaces[0].windows[0].display", "workspaces[0].windows[0].frame"])
    }
}

@Suite("JSON Schema")
struct ConfigSchemaTests {
    static let schemaURL = exampleConfigURL.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("config.schema.json")

    /// Follows `$ref` (only `#/$defs/<name>`).
    static func resolve(_ node: JSONValue, _ root: JSONValue) -> JSONValue {
        guard case .string(let ref)? = node["$ref"], ref.hasPrefix("#/$defs/") else { return node }
        return root["$defs"]?[String(ref.dropFirst("#/$defs/".count))] ?? .null
    }

    /// Every key of `value` must be described by `schema`; returns the paths
    /// that are not.
    static func undocumented(_ value: JSONValue, _ schema: JSONValue, _ root: JSONValue, _ path: String) -> [String] {
        let s = resolve(schema, root)
        switch value {
        case .object(let o):
            var missing: [String] = []
            for m in o.members {
                let sub = s["properties"]?[m.key] ?? {
                    if case .object? = s["additionalProperties"] { return s["additionalProperties"] }
                    return nil
                }()
                guard let sub else { missing.append(path + "." + m.key); continue }
                missing += undocumented(m.value, sub, root, path + "." + m.key)
            }
            return missing
        case .array(let items):
            guard let itemSchema = s["items"] else { return [] }
            return items.enumerated().flatMap { undocumented($1, itemSchema, root, path + "[\($0)]") }
        default:
            return []
        }
    }

    @Test("The schema describes every key of the example and of the defaults")
    func coversModel() throws {
        let (schema, _) = try JSONParser.parse(String(decoding: try Data(contentsOf: Self.schemaURL), as: UTF8.self))
        let (example, _) = try JSONParser.parse(try exampleText())
        #expect(Self.undocumented(example, schema, schema, "") == [])
        #expect(Self.undocumented(FreeDeskConfig.defaults.json(), schema, schema, "") == [])
    }
}

@Suite("Migration to one items list (version 2 → 3)")
struct ItemsMigrationTests {
    /// A version 2 file in the shape of a real one: apps with an instance,
    /// widgets, empty folders and links, keys in their usual order.
    static let v2 = """
    {
      "schemaVersion": 2,
      "workspaces": [
        {
          "id": "work",
          "name": "Work",
          "shortcut": "cmd+opt+1",
          "apps": ["com.apple.finder", "com.example.mail", "com.example.browser", "instance:research"],
          "widgets": ["calendar", "system", "workspace"],
          "folders": [{ "path": "~/Documents/Example", "label": "Example" }],
          "links": [{ "url": "https://example.com", "label": "Example" }]
        },
        {
          "id": "personal",
          "name": "Personal",
          "shortcut": "cmd+opt+2",
          "apps": ["com.apple.finder"],
          "widgets": ["calendar"],
          "folders": [],
          "links": []
        }
      ],
      "dock": {
        "instances": [
          { "id": "research", "label": "Research", "bundleId": "com.example.browser", "argumentContains": "example-profile" }
        ]
      }
    }
    """

    @Test("Apps, then folders, links and widgets, each in its order, become one list")
    func order() throws {
        let result = load(Self.v2)
        guard case .valid(let c, let from) = result else { Issue.record("not valid: \(result.issues)"); return }
        #expect(from == 2)
        #expect(c.schemaVersion == FreeDeskConfig.currentSchemaVersion)
        #expect(c.workspaces[0].items == [
            .app(.bundle("com.apple.finder")), .app(.bundle("com.example.mail")), .app(.bundle("com.example.browser")),
            .app(.instance("research")),
            .folder(FolderEntry(path: "~/Documents/Example", label: "Example")),
            .link(LinkEntry(url: "https://example.com", label: "Example")),
            .widget("calendar"), .widget("system"), .widget("workspace"),
        ])
        #expect(c.workspaces[1].items == [.app(.bundle("com.apple.finder")), .widget("calendar")])
    }

    @Test("The Dock shows the migrated list in the order version 2 showed")
    func sameDockOrder() throws {
        let c = try #require(load(Self.v2).document)
        let row = DockModel.build(workspace: c.workspaces[0], settings: c.dock, processes: []).items.map(\.id)
        #expect(row == ["app:com.apple.finder", "app:com.example.mail", "app:com.example.browser", "instance:research",
                        "folder:4:~/Documents/Example", "link:5:https://example.com",
                        "widget:calendar", "widget:system", "widget:workspace"])
    }

    @Test("items takes the place of apps; other keys keep their place and unknown keys stay")
    func keyOrder() throws {
        let text = Self.v2.replacingOccurrences(of: #""shortcut": "cmd+opt+2","#, with: #""shortcut": "cmd+opt+2", "note": "kept","#)
        let (doc, _) = try JSONParser.parse(text)
        let r = try ConfigMigrator.standard.migrate(doc)
        guard case .object(let root) = r.document, case .array(let ws)? = root["workspaces"], case .object(let w1) = ws[1] else {
            Issue.record("no workspaces"); return
        }
        #expect(w1.keys == ["id", "name", "shortcut", "note", "items"])
        #expect(r.documentVersion == FreeDeskConfig.currentSchemaVersion)
    }

    @Test("A wrong type stops the migration with its path")
    func wrongType() throws {
        let text = Self.v2.replacingOccurrences(of: #""widgets": ["calendar"],"#, with: #""widgets": "calendar","#)
        let (doc, _) = try JSONParser.parse(text)
        #expect(throws: ConfigMigrator.Failure.stepFailed(from: 2, message: "workspaces[1].widgets: expected a list, found a string")) {
            try ConfigMigrator.standard.migrate(doc)
        }
    }

    @Test("A workspace with both items and apps is refused")
    func both() throws {
        let text = Self.v2.replacingOccurrences(of: #""widgets": ["calendar"],"#, with: #""widgets": ["calendar"], "items": [],"#)
        let (doc, _) = try JSONParser.parse(text)
        #expect(throws: ConfigMigrator.Failure.self) { try ConfigMigrator.standard.migrate(doc) }
    }

    @Test("The migrated file is written in the current format and reads back the same")
    func roundTrip() throws {
        let c = try #require(load(Self.v2).document)
        let again = try #require(load(c.fileText()).document)
        #expect(again == c)
        #expect(c.fileText().contains(#""items": ["#))
        #expect(!c.fileText().contains(#""apps": ["com"#))
    }
}
