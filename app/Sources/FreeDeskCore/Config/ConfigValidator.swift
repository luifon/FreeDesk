import Foundation

/// Rules about configuration values: ranges, formats, and references between
/// sections (a workspace that names an instance rule or a widget that does not
/// exist). Type errors are found while reading (`FreeDeskConfig.read`);
/// this runs on the result. Unknown keys are kept, not checked.
///
/// Every message says what is wrong and, where it helps, what is allowed.
public enum ConfigValidator {
    public static func validate(_ c: FreeDeskConfig) -> [ConfigIssue] {
        var v = Collector()
        validateWorkspaces(c, &v)
        validateWindowRules(c, &v)
        validateDock(c, &v)
        validateWidgets(c, &v)
        validateActions(c, &v)
        validateQuickActions(c, &v)
        validateDictation(c, &v)
        validateNotch(c, &v)
        validateHotkeysUnique(c, &v)
        return v.issues
    }

    struct Collector {
        var issues: [ConfigIssue] = []
        /// `path` in written form; only for paths whose keys contain no `.`.
        mutating func add(_ path: String, _ message: String) {
            issues.append(ConfigIssue(path: JSONPath(path), message: message))
        }
        mutating func add(_ path: JSONPath, _ message: String) {
            issues.append(ConfigIssue(path: path, message: message))
        }
    }

    static let idPattern = "a-z, 0-9 and - (starting with a letter or digit)"

    /// Ids are lower-case letters, digits and `-`, starting with a letter or digit.
    public static func isValidId(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, !s.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        return s.unicodeScalars.allSatisfy { allowed.contains($0) } && first != "-"
    }

    static func isBlank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The widget ids a workspace or app entry may name.
    public static func knownWidgetIds(_ c: FreeDeskConfig) -> [String] {
        BuiltInWidget.allCases.map(\.rawValue) + c.widgets.custom.map(\.id)
    }

    // MARK: Workspaces

    static func validateWorkspaces(_ c: FreeDeskConfig, _ v: inout Collector) {
        if c.workspaces.isEmpty { v.add("workspaces", "needs at least one workspace") }
        var ids: [String: Int] = [:], names: [String: Int] = [:]
        let instanceIds = Set(c.dock.instances.map(\.id))
        let widgetIds = Set(knownWidgetIds(c))
        for (n, w) in c.workspaces.enumerated() {
            let p = "workspaces[\(n)]"
            if !isValidId(w.id) {
                v.add("\(p).id", w.id.isEmpty ? "must not be empty" : "\"\(w.id)\" may use only \(idPattern)")
            } else if let first = ids[w.id] {
                v.add("\(p).id", "\"\(w.id)\" is already the id of workspaces[\(first)]")
            } else { ids[w.id] = n }

            let name = w.name.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { v.add("\(p).name", "must not be empty") }
            else if let first = names[name.lowercased()] {
                v.add("\(p).name", "\"\(name)\" is already the name of workspaces[\(first)]")
            } else { names[name.lowercased()] = n }

            if !w.shortcut.isEmpty {
                do { _ = try Hotkey.parse(w.shortcut) } catch { v.add("\(p).shortcut", "\"\(w.shortcut)\" \(error)") }
            }

            validateItems(w, path: JSONPath("workspaces").appending(n).appending("items"),
                          instanceIds: instanceIds, widgetIds: widgetIds, c, &v)
        }
    }

    /// Window rules: a valid unique id, an app that is a bundle id or a known
    /// instance rule, a title text that is not blank when present, and an
    /// existing workspace.
    static func validateWindowRules(_ c: FreeDeskConfig, _ v: inout Collector) {
        var ids: [String: Int] = [:]
        let instanceIds = Set(c.dock.instances.map(\.id))
        let workspaceIds = c.workspaces.map(\.id)
        for (n, rule) in c.windowRules.enumerated() {
            let p = JSONPath("windowRules").appending(n)
            if !isValidId(rule.id) {
                v.add(p.appending("id"), rule.id.isEmpty ? "must not be empty" : "\"\(rule.id)\" may use only \(idPattern)")
            } else if let first = ids[rule.id] {
                v.add(p.appending("id"), "\"\(rule.id)\" is already the id of windowRules[\(first)]")
            } else { ids[rule.id] = n }
            switch rule.app {
            case .bundle(let id):
                if isBlank(id) { v.add(p.appending("app"), "must not be empty") }
                else if id.hasPrefix(Workspace.instancePrefix) {
                    // `app` is a bundle id; the written form of an instance
                    // would name an instance rule without checking it.
                    let name = String(id.dropFirst(Workspace.instancePrefix.count))
                    v.add(p.appending("app"), instanceIds.contains(name)
                          ? "use \"instance\": \"\(name)\" for an instance rule; \"app\" takes a bundle id"
                          : "there is no instance rule \"\(name)\" in dock.instances, and \"app\" takes a bundle id")
                } else if id.contains(" ") || id.contains("/") {
                    v.add(p.appending("app"), "\"\(id)\" is not a bundle id (for example com.example.mail)")
                }
            case .instance(let id):
                if !instanceIds.contains(id) {
                    v.add(p.appending("instance"), "there is no instance rule \"\(id)\" in dock.instances")
                }
            }
            if let t = rule.titleContains, isBlank(t) {
                v.add(p.appending("titleContains"), "must not be empty; remove the key to match every window of the app")
            }
            if !workspaceIds.contains(rule.workspace) {
                v.add(p.appending("workspace"), rule.workspace.isEmpty ? "must not be empty"
                      : "no workspace has the id \"\(rule.workspace)\"; expected one of \(workspaceIds.joined(separator: ", "))")
            }
        }
    }

    /// The rules of a workspace's `items`: every app at most once in the
    /// workspace (in the list or in a group), every widget at most once,
    /// known instance rules and widgets, groups with a valid id unique in
    /// the workspace, a name and at least two apps.
    static func validateItems(_ w: Workspace, path: JSONPath, instanceIds: Set<String>, widgetIds: Set<String>,
                              _ c: FreeDeskConfig, _ v: inout Collector) {
        var seenApps: [(AppRef, JSONPath)] = []
        var seenWidgets: [String: JSONPath] = [:]
        var groupIds: [String: JSONPath] = [:]
        func checkApp(_ app: AppRef, _ p: JSONPath) {
            switch app {
            case .bundle(let id):
                let key = p.appending("app")
                if isBlank(id) { v.add(key, "must not be empty"); return }
                if id.contains(" ") || id.contains("/") {
                    v.add(key, "\"\(id)\" is not a bundle id (for example com.example.mail)")
                    return
                }
            case .instance(let id):
                if !instanceIds.contains(id) {
                    v.add(p.appending("instance"), "there is no instance rule \"\(id)\" in dock.instances")
                    return
                }
            }
            if let first = seenApps.first(where: { $0.0.same(app) }) {
                v.add(p, "\"\(app.value)\" is already in this workspace at \(first.1)")
                return
            }
            seenApps.append((app, p))
        }
        for (i, item) in w.items.enumerated() {
            let p = path.appending(i)
            switch item {
            case .app(let app):
                checkApp(app, p)
            case .group(let g):
                if !isValidId(g.id) {
                    v.add(p.appending("group"), g.id.isEmpty ? "must not be empty" : "\"\(g.id)\" may use only \(idPattern)")
                } else if let first = groupIds[g.id] {
                    v.add(p.appending("group"), "\"\(g.id)\" is already the id of the group at \(first)")
                } else {
                    groupIds[g.id] = p
                }
                if isBlank(g.name) { v.add(p.appending("name"), "must not be empty") }
                if g.apps.count < AppGroup.minimumApps {
                    v.add(p.appending("apps"), "a group needs at least \(AppGroup.minimumApps) apps; use a plain app item for one app")
                }
                for (m, app) in g.apps.enumerated() { checkApp(app, p.appending("apps").appending(m)) }
            case .widget(let id):
                let wp = p.appending("widget")
                if let first = seenWidgets[id] { v.add(wp, "\"\(id)\" is already in this workspace at \(first)"); continue }
                seenWidgets[id] = p
                if !widgetIds.contains(id) { v.add(wp, unknownWidgetMessage(id, c)) }
            case .folder(let f):
                if isBlank(f.path) { v.add(p.appending("folder"), "must not be empty") }
            case .link(let l):
                if let u = URL(string: l.url), let scheme = u.scheme, !scheme.isEmpty, !l.url.contains(" ") { continue }
                v.add(p.appending("link"), l.url.isEmpty ? "must not be empty"
                      : "\"\(l.url)\" is not a URL with a scheme (for example https://example.com)")
            }
        }
    }

    static func unknownWidgetMessage(_ id: String, _ c: FreeDeskConfig) -> String {
        "unknown widget \"\(id)\"; use a built-in widget (\(BuiltInWidget.allCases.map(\.rawValue).joined(separator: ", "))) "
            + "or the id of an entry in widgets.custom"
    }

    // MARK: Dock

    static func validateDock(_ c: FreeDeskConfig, _ v: inout Collector) {
        let d = c.dock
        if !isValidDisplay(d.display) {
            v.add("dock.display", "\"\(d.display)\" is not a display; use \"built-in\", \"main\" or \"uuid:<display UUID>\"")
        }
        for (i, h) in d.hideApps.enumerated() where isBlank(h.value) {
            v.add("dock.hideApps[\(i)].\(h.kind.rawValue)", "must not be empty")
        }
        var ids: [String: Int] = [:]
        for (i, r) in d.instances.enumerated() {
            let p = "dock.instances[\(i)]"
            if !isValidId(r.id) { v.add("\(p).id", r.id.isEmpty ? "must not be empty" : "\"\(r.id)\" may use only \(idPattern)") }
            else if let first = ids[r.id] { v.add("\(p).id", "\"\(r.id)\" is already the id of dock.instances[\(first)]") }
            else { ids[r.id] = i }
            if isBlank(r.label) { v.add("\(p).label", "must not be empty") }
            if isBlank(r.bundleId) { v.add("\(p).bundleId", "must not be empty") }
            if isBlank(r.argumentContains) {
                v.add("\(p).argumentContains", "must not be empty: it is the only way to tell the instance from the app's other processes")
            }
            if let icon = r.icon, isBlank(icon) { v.add("\(p).icon", "must not be empty; remove the key to use the app's icon") }
            if let program = r.startCommand.first, isBlank(program) { v.add("\(p).start.command[0]", "the program must not be empty") }
        }
        let widgetIds = Set(knownWidgetIds(c))
        var seen = Set<String>()
        for a in d.appWidgets {
            let p = JSONPath([.key("dock"), .key("appWidgets"), .key(a.bundleId)])
            if isBlank(a.bundleId) { v.add("dock.appWidgets", "a bundle id must not be empty") }
            if !seen.insert(a.bundleId).inserted { v.add(p, "\"\(a.bundleId)\" is listed twice") }
            if !widgetIds.contains(a.widget) { v.add(p, unknownWidgetMessage(a.widget, c)) }
        }
        var seenLabels = Set<String>()
        for a in d.appLabels {
            let p = JSONPath([.key("dock"), .key("appLabels"), .key(a.bundleId)])
            if isBlank(a.bundleId) { v.add("dock.appLabels", "a bundle id must not be empty") }
            if !seenLabels.insert(a.bundleId.lowercased()).inserted { v.add(p, "\"\(a.bundleId)\" is listed twice") }
            if isBlank(a.label) { v.add(p, "the label must not be empty; remove the entry to use the default label") }
        }
    }

    public static func isValidDisplay(_ s: String) -> Bool {
        if s == "built-in" || s == "main" { return true }
        if s.hasPrefix("uuid:") { return UUID(uuidString: String(s.dropFirst(5))) != nil }
        return false
    }

    // MARK: Widgets

    static func validateWidgets(_ c: FreeDeskConfig, _ v: inout Collector) {
        let w = c.widgets
        let cpu = w.system.cpu
        if !(1...100).contains(cpu.amber) || !(1...100).contains(cpu.red) {
            v.add("widgets.system.cpu", "each value must be from 1 to 100 (percent)")
        } else if cpu.amber >= cpu.red {
            v.add("widgets.system.cpu", "amber (\(cpu.amber)) must be lower than red (\(cpu.red))")
        }
        if !SystemThresholds.memorySources.contains(w.system.memory) {
            v.add("widgets.system.memory", "unknown value \"\(w.system.memory)\"; expected \"macos-pressure\"")
        }
        let disk = w.system.storageFreeGB
        if disk.amber < 0 || disk.red < 0 {
            v.add("widgets.system.storageFreeGB", "values must not be negative")
        } else if disk.amber <= disk.red {
            v.add("widgets.system.storageFreeGB", "amber (\(disk.amber)) must be higher than red (\(disk.red)): amber shows first as free space falls")
        }
        for (i, clock) in w.clocks.enumerated() {
            let p = "widgets.clocks[\(i)]"
            if isBlank(clock.city) { v.add("\(p).city", "must not be empty") }
            if clock.short.count > 4 { v.add("\(p).short", "\"\(clock.short)\" is longer than 4 characters") }
            if TimeZone(identifier: clock.timeZone) == nil {
                v.add("\(p).timeZone", clock.timeZone.isEmpty ? "must not be empty"
                      : "\"\(clock.timeZone)\" is not a time zone id (for example America/New_York)")
            }
        }
        if let f = w.calendar.colorsFile, isBlank(f) {
            v.add("widgets.calendar.colorsFile", "must not be empty; remove the key to use the calendars' own colors")
        }
        // The file keys the entries by title, so a title listed twice cannot
        // be written (the parser rejects a repeated key).
        for t in w.calendar.duplicateTitles {
            v.add(JSONPath("widgets.calendar.calendars").appending(t),
                  "\"\(t)\" is listed more than once; set its name, color and hidden in one entry")
        }
        let config = c
        for c in w.calendar.calendars {
            // Titles are often addresses with dots, so the path is built
            // from components.
            let p = JSONPath("widgets.calendar.calendars").appending(c.title)
            if isBlank(c.title) { v.add("widgets.calendar.calendars", "a calendar title must not be empty") }
            // An entry that holds only keys this version does not know is
            // kept as it is (its keys are written back).
            if c.isEmpty && !config.calendarEntryHasUnknownKeys(c.title) {
                v.add(p, "set \"name\", \"color\" or \"hidden\": true")
            }
            if let n = c.name {
                if isBlank(n) { v.add(p.appending("name"), "must not be empty; remove the key to show the calendar title") }
                if n.count > CalendarOverride.maxNameLength {
                    v.add(p.appending("name"), "\"\(n)\" is longer than \(CalendarOverride.maxNameLength) characters")
                }
            }
            if let k = c.color, HexColor(hex: k) == nil || !k.hasPrefix("#") {
                v.add(p.appending("color"), "\"\(k)\" is not a color such as \"#4d9fff\"")
            }
        }
        if isBlank(w.screenshots.folder) { v.add("widgets.screenshots.folder", "must not be empty") }
        else if !(w.screenshots.folder.hasPrefix("/") || w.screenshots.folder.hasPrefix("~/") || w.screenshots.folder == "~") {
            v.add("widgets.screenshots.folder", "\"\(w.screenshots.folder)\" must be an absolute path or start with ~/")
        }
        if !(1...100).contains(w.screenshots.keep) { v.add("widgets.screenshots.keep", "must be from 1 to 100") }
        for (key, value) in [("focus", w.focus.focus), ("short", w.focus.short), ("long", w.focus.long)] where !(1...240).contains(value) {
            v.add("widgets.focus.\(key)", "must be from 1 to 240 minutes")
        }
        if !(1...20).contains(w.focus.longEvery) { v.add("widgets.focus.longEvery", "must be from 1 to 20") }

        let builtIn = Set(BuiltInWidget.allCases.map(\.rawValue))
        var ids: [String: Int] = [:], files: [String: Int] = [:]
        for (i, cw) in w.custom.enumerated() {
            let p = "widgets.custom[\(i)]"
            if !isValidId(cw.id) { v.add("\(p).id", cw.id.isEmpty ? "must not be empty" : "\"\(cw.id)\" may use only \(idPattern)") }
            else if builtIn.contains(cw.id) { v.add("\(p).id", "\"\(cw.id)\" is the id of a built-in widget; choose another id") }
            else if let first = ids[cw.id] { v.add("\(p).id", "\"\(cw.id)\" is already the id of widgets.custom[\(first)]") }
            else { ids[cw.id] = i }
            if cw.file.isEmpty || cw.file.contains("/") || !cw.file.hasSuffix(".widget.json") || cw.file == ".widget.json" {
                v.add("\(p).file", "\"\(cw.file)\" must be a file name ending in .widget.json (the file is in the widgets folder)")
            } else if let first = files[cw.file] {
                v.add("\(p).file", "\"\(cw.file)\" is already the file of widgets.custom[\(first)]")
            } else { files[cw.file] = i }
            if cw.surfaces.isEmpty { v.add("\(p).surfaces", "needs at least one of \"dock\" and \"notch\"") }
            if Set(cw.surfaces).count != cw.surfaces.count { v.add("\(p).surfaces", "lists a surface twice") }
            for issue in cw.dateGroups.issues() {
                let gp = JSONPath("widgets.custom").appending(i).appending("dateGroups").appending(issue.key)
                v.add(issue.index.map { gp.appending($0) } ?? gp, issue.message)
            }
            var tags = Set<String>()
            for t in cw.tagColors {
                // Tags are free text (spaces, dots), so the path is built
                // from components.
                let tp = JSONPath("widgets.custom").appending(i).appending("tagColors")
                if isBlank(t.tag) { v.add(tp, "a tag must not be empty") }
                else if !tags.insert(t.tag).inserted { v.add(tp.appending(t.tag), "\"\(t.tag)\" has a color twice") }
                if HexColor(hex: t.color) == nil || !t.color.hasPrefix("#") {
                    v.add(tp.appending(t.tag), "\"\(t.color)\" is not a color such as \"#4d9fff\"")
                }
            }
        }
    }

    // MARK: Actions

    static func validateActions(_ c: FreeDeskConfig, _ v: inout Collector) {
        var seen = Set<String>()
        for a in c.actions {
            let p = JSONPath([.key("actions"), .key(a.id)])
            if a.id.isEmpty || a.id.contains(where: { $0 == " " || $0 == "/" }) {
                v.add("actions", "\"\(a.id)\" is not a valid action id; use letters, digits, - and .")
            } else if !seen.insert(a.id).inserted {
                v.add("actions", "the action id \"\(a.id)\" is used twice")
            }
            if a.id == WidgetItemAction.outboxId {
                v.add(p, "\"outbox\" is reserved: widget files name it to append to their outbox file")
            } else if a.id == WidgetItemAction.dismissId {
                v.add(p, "\"dismiss\" is reserved: widget files name it to hide an item until it changes")
            }
            if a.command.isEmpty || isBlank(a.command[0]) {
                v.add(p.appending("command"), "needs a program as the first item")
            }
            for (i, arg) in a.command.enumerated() {
                for token in ConfiguredAction.tokens(in: arg) where !ConfiguredAction.isPlaceholder(token) {
                    v.add(p.appending("command").appending(i),
                          "unknown placeholder \(token); only {itemId}, {itemVersion} and {field:<key>} (key: 1 to \(ItemEditor.maxKeyLength) of A-Z a-z 0-9 _ -) are replaced")
                }
            }
        }
    }

    // MARK: Quick actions

    static func validateQuickActions(_ c: FreeDeskConfig, _ v: inout Collector) {
        let builtIns = BuiltInQuickAction.allCases.map(\.rawValue)
        for (i, q) in c.quickActions.enumerated() {
            let p = "quickActions[\(i)]"
            if isBlank(q.label) { v.add("\(p).label", "must not be empty") }
            if isBlank(q.icon) { v.add("\(p).icon", "must not be empty (an SF Symbols name such as mic or bolt)") }
            switch q.action {
            case .builtIn(let id) where !builtIns.contains(id):
                v.add("\(p).builtIn", "unknown built-in action \"\(id)\"; expected one of \(builtIns.joined(separator: ", "))")
            case .command(let argv) where argv.isEmpty || isBlank(argv[0]):
                v.add("\(p).command", "needs a program as the first item")
            case .shell(let line) where isBlank(line):
                v.add("\(p).shell", "must not be empty")
            case .shortcut(let name) where isBlank(name):
                v.add("\(p).shortcut", "must not be empty (the name of a shortcut in the Shortcuts app)")
            default: break
            }
            if let workspace = q.workspace {
                if q.action != .builtIn(BuiltInQuickAction.switchWorkspace.rawValue) {
                    v.add("\(p).workspace", "only the built-in action \"switch-workspace\" takes a workspace")
                } else if !c.workspaces.contains(where: { $0.id == workspace }) {
                    let ids = c.workspaces.map(\.id).joined(separator: ", ")
                    v.add("\(p).workspace", "no workspace has the id \"\(workspace)\"; expected one of \(ids)")
                }
            }
            if let timeout = q.timeout {
                if q.action.kind == .builtIn {
                    v.add("\(p).timeout", "a built-in action has no time limit; remove \"timeout\"")
                } else if !QuickActionTiming.timeoutRange.contains(timeout) {
                    let r = QuickActionTiming.timeoutRange
                    v.add("\(p).timeout", "must be from \(r.lowerBound) to \(r.upperBound) seconds")
                }
            }
        }
    }

    // MARK: Dictation, notch, hotkeys

    static func validateDictation(_ c: FreeDeskConfig, _ v: inout Collector) {
        for (key, text) in [("pt", c.dictation.pt), ("en", c.dictation.en)] where !text.isEmpty {
            do { _ = try Hotkey.parse(text) } catch { v.add("dictation.\(key)", "\"\(text)\" \(error)") }
        }
        if let program = c.dictation.command.first, isBlank(program) {
            v.add("dictation.command[0]", "the program must not be empty")
        }
    }

    static func validateNotch(_ c: FreeDeskConfig, _ v: inout Collector) {
        if c.notch.pages.isEmpty { v.add("notch.pages", "needs at least one page") }
        let available = NotchSettings.availablePages(c.widgets)
        var seen = Set<String>()
        for (i, page) in c.notch.pages.enumerated() {
            if !available.contains(page) {
                if c.widgets.custom.contains(where: { $0.id == page }) {
                    v.add("notch.pages[\(i)]", "the widget \"\(page)\" is not shown in the notch; add \"notch\" to its surfaces in widgets.custom")
                } else {
                    v.add("notch.pages[\(i)]", "unknown page \"\(page)\"; use meetings or the id of a widgets.custom entry with the surface \"notch\""
                          + " (now: \(available.joined(separator: ", ")))")
                }
            } else if !seen.insert(page).inserted {
                v.add("notch.pages[\(i)]", "\"\(page)\" is listed twice")
            }
        }
    }

    /// Two settings must not use the same hotkey.
    static func validateHotkeysUnique(_ c: FreeDeskConfig, _ v: inout Collector) {
        var entries: [(String, String)] = c.workspaces.enumerated().map { ("workspaces[\($0.offset)].shortcut", $0.element.shortcut) }
        entries += [("dictation.pt", c.dictation.pt), ("dictation.en", c.dictation.en)]
        var owner: [Hotkey: String] = [:]
        for (path, text) in entries {
            guard let key = try? Hotkey.parse(text) else { continue }
            if let first = owner[key] { v.add(path, "\(key.symbols) is already used by \(first)") }
            else { owner[key] = path }
        }
    }
}
