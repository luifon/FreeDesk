import Foundation

// Reading `config.json` into `FreeDeskConfig` and writing it back.
//
// Reading checks types and reports every problem with its path; a missing
// optional value takes its default. Unknown keys are not problems: they are
// kept in `unknownKeys` and written back unchanged. Rules about the values
// themselves (ranges, references between sections) are in `ConfigValidator`.
// Writing produces every key in a fixed order, so a file written by Settings
// lists every setting.

extension FreeDeskConfig {
    /// Reads a configuration from a parsed document. Issues go to `sink`; the
    /// returned value uses defaults where a value was missing or wrong.
    public static func read(_ value: JSONValue, sink: IssueSink) -> FreeDeskConfig {
        // Missing sections get the defaults an existing file always had, not
        // the new-install defaults.
        let d = FreeDeskConfig.fileDefaults
        guard let r = ObjectReader.make(value, path: .root, sink: sink) else { return d }
        var c = d
        if r.has("schemaVersion") {
            c.schemaVersion = r.int("schemaVersion", default: currentSchemaVersion)
        } else {
            _ = r.raw("schemaVersion")
            sink.add(JSONPath("schemaVersion"), "missing; expected \(currentSchemaVersion)")
        }
        if let items = r.list("workspaces") {
            c.workspaces = items.compactMap { Workspace.read($1, path: $0, sink: sink) }
        }
        if let items = r.list("windowRules") {
            c.windowRules = items.compactMap { WindowRule.read($1, path: $0, sink: sink) }
        }
        if let o = r.object("dock") { c.dock = DockSettings.read(o) }
        if let o = r.object("widgets") { c.widgets = WidgetSettings.read(o) }
        if let v = r.raw("actions") { c.actions = ConfiguredAction.readAll(v, path: JSONPath("actions"), sink: sink) }
        if let items = r.list("quickActions") {
            c.quickActions = items.compactMap { QuickAction.read($1, path: $0, sink: sink) }
        }
        if let o = r.object("dictation") { c.dictation = DictationSettings.read(o) }
        if let o = r.object("notch") {
            c.notch = NotchSettings(enabled: o.bool("enabled", default: true),
                                    pages: o.stringList("pages", default: NotchSettings().pages))
            o.finish()
        } else {
            // Without a notch section: the default pages that this file's
            // widgets can show.
            let available = NotchSettings.availablePages(c.widgets)
            c.notch.pages = d.notch.pages.filter(available.contains)
        }
        r.finish()
        c.unknownKeys = UnknownKeys(found: sink.unknown, root: value)
        return c
    }

    /// The document `config.json` holds for this configuration.
    public func json() -> JSONValue {
        var o = JSONObject()
        o["schemaVersion"] = .int(schemaVersion)
        o["workspaces"] = .array(workspaces.map { $0.json() })
        // Written only when there are rules, so a file without the key stays
        // unchanged.
        if !windowRules.isEmpty { o["windowRules"] = .array(windowRules.map { $0.json() }) }
        o["dock"] = dock.json()
        o["widgets"] = widgets.json()
        var actionsObject = JSONObject()
        for a in actions { actionsObject[a.id] = .object(JSONObject([("command", .strings(a.command))])) }
        o["actions"] = .object(actionsObject)
        o["quickActions"] = .array(quickActions.map { $0.json() })
        o["dictation"] = dictation.json()
        o["notch"] = .object(JSONObject([("enabled", .bool(notch.enabled)), ("pages", .strings(notch.pages))]))
        return unknownKeys.applied(to: .object(o))
    }
}

extension JSONValue {
    static func strings(_ list: [String]) -> JSONValue { .array(list.map { .string($0) }) }
}

// MARK: - Codable

/// `FreeDeskConfig` can pass through `JSONDecoder` and `JSONEncoder`. Decoding
/// applies the same checks as `ConfigLoader` (types and `ConfigValidator`;
/// unknown keys are kept) and throws `DecodingError.dataCorrupted` that lists
/// every issue. FreeDesk's own file handling uses `ConfigLoader`, which also
/// reports line numbers and runs migrations.
extension FreeDeskConfig: Codable {
    public init(from decoder: Decoder) throws {
        let value = try JSONValue(from: decoder)
        let sink = IssueSink()
        let config = FreeDeskConfig.read(value, sink: sink)
        let issues = sink.issues + ConfigValidator.validate(config)
        guard issues.isEmpty else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: issues.map(\.description).joined(separator: "\n")))
        }
        self = config
    }

    public func encode(to encoder: Encoder) throws {
        try json().encode(to: encoder)
    }
}

// MARK: - Sections

extension Workspace {
    static func read(_ v: JSONValue, path: JSONPath, sink: IssueSink) -> Workspace? {
        guard let r = ObjectReader.make(v, path: path, sink: sink) else { return nil }
        var w = Workspace(id: r.string("id"), name: r.string("name"), shortcut: r.string("shortcut", default: ""))
        if let list = r.list("items") {
            w.items = list.compactMap { DockItem.read($1, path: $0, sink: sink) }
        }
        r.finish()
        return w
    }

    func json() -> JSONValue {
        .object(JSONObject([
            ("id", .string(id)), ("name", .string(name)), ("shortcut", .string(shortcut)),
            ("items", .array(items.map { $0.json() })),
        ]))
    }
}

extension WindowRule {
    static func read(_ v: JSONValue, path: JSONPath, sink: IssueSink) -> WindowRule? {
        guard let r = ObjectReader.make(v, path: path, sink: sink) else { return nil }
        defer { r.finish() }
        let id = r.string("id")
        let bundle = r.optionalString("app"), instance = r.optionalString("instance")
        let app: AppRef
        switch (bundle, instance) {
        case let (b?, nil): app = .bundle(b)
        case let (nil, i?): app = .instance(i)
        case (_?, _?):
            sink.add(path, "set either \"app\" or \"instance\", not both")
            return nil
        case (nil, nil):
            sink.add(path, "needs \"app\" (a bundle id) or \"instance\" (the id of a dock.instances entry)")
            return nil
        }
        return WindowRule(id: id, app: app, titleContains: r.optionalString("titleContains"),
                          workspace: r.string("workspace"))
    }

    func json() -> JSONValue {
        var o = JSONObject()
        o["id"] = .string(id)
        switch app {
        case .bundle(let b): o["app"] = .string(b)
        case .instance(let i): o["instance"] = .string(i)
        }
        if let titleContains { o["titleContains"] = .string(titleContains) }
        o["workspace"] = .string(workspace)
        return .object(o)
    }
}

/// Reads an enum value from a string; an unknown string is reported with the
/// allowed values and the default is kept.
func readEnum<E: RawRepresentable & CaseIterable>(_ r: ObjectReader, _ key: String, default d: E) -> E
where E.RawValue == String {
    let text = r.string(key, default: d.rawValue)
    if let e = E(rawValue: text) { return e }
    let allowed = E.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
    r.sink.add(r.path.appending(key), "unknown value \"\(text)\"; expected one of \(allowed)")
    return d
}

extension DockSettings {
    static func read(_ r: ObjectReader) -> DockSettings {
        var d = DockSettings()
        d.displays = readEnum(r, "displays", default: d.displays)
        d.display = r.string("display", default: d.display)
        d.visibility = readEnum(r, "visibility", default: d.visibility)
        d.keepWindowsOffDock = r.bool("keepWindowsOffDock", default: d.keepWindowsOffDock)
        d.addWidgetTile = r.bool("addWidgetTile", default: d.addWidgetTile)
        if let items = r.list("hideApps") {
            d.hideApps = items.compactMap { p, item in
                guard let h = ObjectReader.make(item, path: p, sink: r.sink) else { return nil }
                defer { h.finish() }
                let bundle = h.optionalString("bundleId"), pattern = h.optionalString("namePattern")
                switch (bundle, pattern) {
                case let (b?, nil): return HideRule(kind: .bundleId, value: b)
                case let (nil, n?): return HideRule(kind: .namePattern, value: n)
                case (_?, _?):
                    r.sink.add(p, "set either \"bundleId\" or \"namePattern\", not both")
                    return nil
                case (nil, nil):
                    r.sink.add(p, "needs \"bundleId\" or \"namePattern\"")
                    return nil
                }
            }
        }
        if let items = r.list("instances") {
            d.instances = items.compactMap { p, item in
                guard let i = ObjectReader.make(item, path: p, sink: r.sink) else { return nil }
                defer { i.finish() }
                var rule = InstanceRule(id: i.string("id"), label: i.string("label", default: ""),
                                        icon: i.optionalString("icon"), bundleId: i.string("bundleId"),
                                        argumentContains: i.string("argumentContains"))
                if let start = i.object("start") {
                    rule.startCommand = start.stringList("command", default: [])
                    start.finish()
                }
                return rule
            }
        }
        if let v = r.raw("appWidgets") {
            if case .object(let o) = v {
                d.appWidgets = o.members.compactMap { m in
                    guard case .string(let w) = m.value else {
                        r.sink.add(r.path.appending("appWidgets").appending(m.key),
                                   "expected a widget id (a string), found \(m.value.typeName)")
                        return nil
                    }
                    return AppWidget(bundleId: m.key, widget: w)
                }
            } else {
                r.sink.add(r.path.appending("appWidgets"), "expected an object (bundle id → widget id), found \(v.typeName)")
            }
        }
        if let v = r.raw("appLabels") {
            if case .object(let o) = v {
                d.appLabels = o.members.compactMap { m in
                    guard case .string(let l) = m.value else {
                        r.sink.add(r.path.appending("appLabels").appending(m.key),
                                   "expected a label (a string), found \(m.value.typeName)")
                        return nil
                    }
                    return AppLabel(bundleId: m.key, label: l)
                }
            } else {
                r.sink.add(r.path.appending("appLabels"), "expected an object (bundle id → label), found \(v.typeName)")
            }
        }
        r.finish()
        return d
    }

    func json() -> JSONValue {
        var appWidgetObject = JSONObject()
        for a in appWidgets { appWidgetObject[a.bundleId] = .string(a.widget) }
        var members: [(key: String, value: JSONValue)] = [
            ("displays", .string(displays.rawValue)),
            ("display", .string(display)),
            ("visibility", .string(visibility.rawValue)),
            ("keepWindowsOffDock", .bool(keepWindowsOffDock)),
            ("hideApps", .array(hideApps.map { .object(JSONObject([($0.kind.rawValue, .string($0.value))])) })),
            ("instances", .array(instances.map { $0.json() })),
            ("appWidgets", .object(appWidgetObject)),
        ]
        // Written only when turned off, so a file without the key stays
        // unchanged.
        if !addWidgetTile { members.append((key: "addWidgetTile", value: .bool(false))) }
        // Written only when set, so a file without labels stays unchanged.
        if !appLabels.isEmpty {
            var labelObject = JSONObject()
            for a in appLabels { labelObject[a.bundleId] = .string(a.label) }
            members.append((key: "appLabels", value: .object(labelObject)))
        }
        return .object(JSONObject(members))
    }
}

extension InstanceRule {
    func json() -> JSONValue {
        var o = JSONObject()
        o["id"] = .string(id)
        o["label"] = .string(label)
        if let icon { o["icon"] = .string(icon) }
        o["bundleId"] = .string(bundleId)
        o["argumentContains"] = .string(argumentContains)
        if !startCommand.isEmpty { o["start"] = .object(JSONObject([("command", .strings(startCommand))])) }
        return .object(o)
    }
}

extension ThresholdPair {
    static func read(_ r: ObjectReader, _ key: String, default d: ThresholdPair) -> ThresholdPair {
        let list = r.intList(key, default: [d.amber, d.red])
        guard list.count == 2 else {
            r.sink.add(r.path.appending(key), "expected two numbers [amber, red], found \(list.count)")
            return d
        }
        return ThresholdPair(list[0], list[1])
    }

    var json: JSONValue { .array([.int(amber), .int(red)]) }
}

extension WidgetSettings {
    static func read(_ r: ObjectReader) -> WidgetSettings {
        var w = WidgetSettings()
        if let s = r.object("system") {
            w.system.cpu = ThresholdPair.read(s, "cpu", default: w.system.cpu)
            w.system.memory = s.string("memory", default: w.system.memory)
            w.system.storageFreeGB = ThresholdPair.read(s, "storageFreeGB", default: w.system.storageFreeGB)
            s.finish()
        }
        if let items = r.list("clocks") {
            w.clocks = items.compactMap { p, item in
                guard let c = ObjectReader.make(item, path: p, sink: r.sink) else { return nil }
                defer { c.finish() }
                return CityClock(city: c.string("city"), short: c.string("short", default: ""),
                                 timeZone: c.string("timeZone"))
            }
        }
        if let c = r.object("calendar") {
            w.calendar.colorsFile = c.optionalString("colorsFile")
            if let list = c.raw("calendars") {
                let p = c.path.appending("calendars")
                if case .object(let o) = list {
                    w.calendar.calendars = o.members.compactMap { title, value in
                        guard let e = ObjectReader.make(value, path: p.appending(title), sink: r.sink) else { return nil }
                        defer { e.finish() }
                        return CalendarOverride(title: title, name: e.optionalString("name"), color: e.optionalString("color"),
                                                hidden: e.bool("hidden", default: false))
                    }
                } else {
                    r.sink.add(p, "expected an object of calendar title to settings, found \(list.typeName)")
                }
            }
            c.finish()
        }
        if let s = r.object("screenshots") {
            w.screenshots.folder = s.string("folder", default: w.screenshots.folder)
            w.screenshots.copyToClipboard = s.bool("copyToClipboard", default: w.screenshots.copyToClipboard)
            w.screenshots.keep = s.int("keep", default: w.screenshots.keep)
            w.screenshots.changeMacOSSettings = s.bool("changeMacOSSettings", default: w.screenshots.changeMacOSSettings)
            s.finish()
        }
        if let q = r.object("quickNote") {
            w.quickNote.enabled = q.bool("enabled", default: w.quickNote.enabled)
            q.finish()
        }
        if let f = r.object("focus") {
            w.focus.focus = f.int("focus", default: w.focus.focus)
            w.focus.short = f.int("short", default: w.focus.short)
            w.focus.long = f.int("long", default: w.focus.long)
            w.focus.longEvery = f.int("longEvery", default: w.focus.longEvery)
            f.finish()
        }
        if let s = r.object("spotify") {
            w.spotify.showLyrics = s.bool("showLyrics", default: w.spotify.showLyrics)
            s.finish()
        }
        if let items = r.list("custom") {
            w.custom = items.compactMap { p, item in
                guard let c = ObjectReader.make(item, path: p, sink: r.sink) else { return nil }
                defer { c.finish() }
                var widget = CustomWidget(id: c.string("id"), file: c.string("file"))
                let surfaceNames = c.stringList("surfaces", default: ["dock"])
                widget.surfaces = surfaceNames.enumerated().compactMap { n, name in
                    if let s = CustomWidget.Surface(rawValue: name) { return s }
                    r.sink.add(p.appending("surfaces").appending(n), "unknown surface \"\(name)\"; expected \"dock\" or \"notch\"")
                    return nil
                }
                widget.dismissUntilChanged = c.bool("dismissUntilChanged", default: false)
                if c.has("source") {
                    let name = c.string("source")
                    if let s = CustomWidget.Source(rawValue: name) {
                        widget.source = s
                    } else {
                        r.sink.add(p.appending("source"), "unknown source \"\(name)\"; expected \"file\" or \"local-list\"")
                    }
                }
                if let g = c.object("dateGroups") { widget.dateGroups = DateGroupSettings.read(g) }
                if let raw = c.raw("tagColors") {
                    let tp = p.appending("tagColors")
                    if case .object(let o) = raw {
                        widget.tagColors = o.members.compactMap { tag, value in
                            guard case .string(let color) = value else {
                                r.sink.add(tp.appending(tag), "expected a color such as \"#4d9fff\", found \(value.typeName)")
                                return nil
                            }
                            return TagColor(tag: tag, color: color)
                        }
                    } else {
                        r.sink.add(tp, "expected an object of tag to color, found \(raw.typeName)")
                    }
                }
                return widget
            }
        }
        r.finish()
        return w
    }

    func json() -> JSONValue {
        var calendarObject = JSONObject()
        if let f = calendar.colorsFile { calendarObject["colorsFile"] = .string(f) }
        if !calendar.calendars.isEmpty {
            calendarObject["calendars"] = .object(JSONObject(calendar.calendars.map { c in
                var o = JSONObject()
                if let n = c.name { o["name"] = .string(n) }
                if let k = c.color { o["color"] = .string(k) }
                if c.hidden { o["hidden"] = .bool(true) }
                return (c.title, .object(o))
            }))
        }
        return .object(JSONObject([
            ("system", .object(JSONObject([
                ("cpu", system.cpu.json), ("memory", .string(system.memory)), ("storageFreeGB", system.storageFreeGB.json),
            ]))),
            ("clocks", .array(clocks.map {
                .object(JSONObject([("city", .string($0.city)), ("short", .string($0.short)), ("timeZone", .string($0.timeZone))]))
            })),
            ("calendar", .object(calendarObject)),
            ("screenshots", .object(JSONObject([
                ("folder", .string(screenshots.folder)), ("copyToClipboard", .bool(screenshots.copyToClipboard)),
                ("keep", .int(screenshots.keep)), ("changeMacOSSettings", .bool(screenshots.changeMacOSSettings)),
            ]))),
            ("quickNote", .object(JSONObject([("enabled", .bool(quickNote.enabled))]))),
            ("focus", .object(JSONObject([
                ("focus", .int(focus.focus)), ("short", .int(focus.short)), ("long", .int(focus.long)),
                ("longEvery", .int(focus.longEvery)),
            ]))),
            ("spotify", .object(JSONObject([("showLyrics", .bool(spotify.showLyrics))]))),
            ("custom", .array(custom.map { c in
                var o = JSONObject([("id", .string(c.id)), ("file", .string(c.file)),
                                    ("surfaces", .strings(c.surfaces.map(\.rawValue)))])
                if c.dismissUntilChanged { o["dismissUntilChanged"] = .bool(true) }
                if c.source != .file { o["source"] = .string(c.source.rawValue) }
                if !c.tagColors.isEmpty {
                    o["tagColors"] = .object(JSONObject(c.tagColors.map { ($0.tag, .string($0.color)) }))
                }
                if c.dateGroups != DateGroupSettings() { o["dateGroups"] = c.dateGroups.json() }
                return .object(o)
            })),
        ]))
    }
}

extension ConfiguredAction {
    static func readAll(_ v: JSONValue, path: JSONPath, sink: IssueSink) -> [ConfiguredAction] {
        guard case .object(let o) = v else {
            sink.add(path, "expected an object (action id → { \"command\": [...] }), found \(v.typeName)")
            return []
        }
        return o.members.compactMap { m in
            guard let r = ObjectReader.make(m.value, path: path.appending(m.key), sink: sink) else { return nil }
            defer { r.finish() }
            guard r.has("command") else {
                _ = r.raw("command")
                sink.add(path.appending(m.key).appending("command"), "missing; expected a list [program, arguments…]")
                return ConfiguredAction(id: m.key, command: [])
            }
            return ConfiguredAction(id: m.key, command: r.stringList("command", default: []))
        }
    }
}

extension QuickAction {
    static let actionKeys = QuickAction.Action.Kind.allCases.map(\.rawValue)

    static func read(_ v: JSONValue, path: JSONPath, sink: IssueSink) -> QuickAction? {
        guard let r = ObjectReader.make(v, path: path, sink: sink) else { return nil }
        defer { r.finish() }
        let label = r.string("label")
        let icon = r.string("icon", default: "bolt")
        let present = actionKeys.filter { r.has($0) }
        guard present.count == 1, let key = present.first else {
            r.accept("builtIn", "command", "shell", "shortcut")
            sink.add(path, present.isEmpty
                     ? "needs one of \"builtIn\", \"command\", \"shell\" or \"shortcut\""
                     : "set only one of \(present.map { "\"\($0)\"" }.joined(separator: ", "))")
            return nil
        }
        let action: Action
        switch Action.Kind(rawValue: key)! {
        case .builtIn: action = .builtIn(r.string("builtIn"))
        case .command: action = .command(r.stringList("command", default: []))
        case .shell: action = .shell(r.string("shell"))
        case .shortcut: action = .shortcut(r.string("shortcut"))
        }
        // `workspace` and `timeout` are read for every kind; the validator
        // reports them where they do not apply, so the value is not lost.
        let workspace = r.optionalString("workspace")
        let timeout = r.has("timeout") ? r.int("timeout", default: QuickActionTiming.defaultTimeout) : nil
        return QuickAction(label: label, icon: icon, action: action, workspace: workspace, timeout: timeout)
    }

    func json() -> JSONValue {
        var o = JSONObject([("label", .string(label)), ("icon", .string(icon))])
        switch action {
        case .builtIn(let id): o["builtIn"] = .string(id)
        case .command(let argv): o["command"] = .strings(argv)
        case .shell(let line): o["shell"] = .string(line)
        case .shortcut(let name): o["shortcut"] = .string(name)
        }
        if let workspace { o["workspace"] = .string(workspace) }
        if let timeout { o["timeout"] = .int(timeout) }
        return .object(o)
    }
}

extension DictationSettings {
    static func read(_ r: ObjectReader) -> DictationSettings {
        var d = DictationSettings()
        d.pt = r.string("pt", default: d.pt)
        d.en = r.string("en", default: d.en)
        d.command = r.stringList("command", default: d.command)
        r.finish()
        return d
    }

    func json() -> JSONValue {
        .object(JSONObject([("pt", .string(pt)), ("en", .string(en)), ("command", .strings(command))]))
    }
}
