import Foundation

/// One step that changes a configuration document from schema version `from`
/// to `from + 1`. Steps work on the JSON document before it is read, so a step
/// can rename, move or drop keys that the current model no longer has.
public struct ConfigMigration: Sendable {
    public let from: Int
    public let summary: String
    public let apply: @Sendable (inout JSONObject) throws -> Void

    public init(from: Int, summary: String, apply: @escaping @Sendable (inout JSONObject) throws -> Void) {
        self.from = from
        self.summary = summary
        self.apply = apply
    }
}

/// Brings a document of an older schema version to `targetVersion`, one step
/// at a time.
public struct ConfigMigrator: Sendable {
    public let targetVersion: Int
    public let steps: [ConfigMigration]

    public init(targetVersion: Int, steps: [ConfigMigration]) {
        self.targetVersion = targetVersion
        self.steps = steps
    }

    /// The migrator for this FreeDesk. A change to the schema adds a step here
    /// and raises `FreeDeskConfig.currentSchemaVersion`.
    public static let standard = ConfigMigrator(targetVersion: FreeDeskConfig.currentSchemaVersion,
                                                steps: [.notchPagesBecomeWidgets, .workspaceItemsList, .retireDictation])

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notAnObject
        case missingVersion
        case versionNotANumber
        case newerVersion(found: Int, supported: Int)
        case invalidVersion(Int)
        case missingStep(from: Int)
        case stepFailed(from: Int, message: String)

        public var description: String {
            switch self {
            case .notAnObject: return "the document must be an object { … }"
            case .missingVersion: return "missing; expected a whole number (the schema version)"
            case .versionNotANumber: return "expected a whole number"
            case .newerVersion(let found, let supported):
                return "version \(found) was written by a newer FreeDesk; this FreeDesk reads versions up to \(supported)"
            case .invalidVersion(let v): return "\(v) is not a schema version (versions start at 1)"
            case .missingStep(let from): return "no migration from version \(from) to \(from + 1)"
            case .stepFailed(let from, let message): return "migration from version \(from) failed: \(message)"
            }
        }
    }

    public struct Result: Equatable, Sendable {
        public var document: JSONValue
        /// The version of the document before migration.
        public var fromVersion: Int
        public var migrated: Bool { fromVersion != documentVersion }
        public var documentVersion: Int
    }

    /// Runs the steps from the document's `schemaVersion` up to
    /// `targetVersion` and sets `schemaVersion` to the target. A document
    /// already at the target is returned unchanged.
    public func migrate(_ document: JSONValue) throws(Failure) -> Result {
        guard case .object(var o) = document else { throw .notAnObject }
        guard let raw = o["schemaVersion"] else { throw .missingVersion }
        guard let version = ObjectReader.intValue(raw) else { throw .versionNotANumber }
        guard version >= 1 else { throw .invalidVersion(version) }
        guard version <= targetVersion else { throw .newerVersion(found: version, supported: targetVersion) }
        var current = version
        while current < targetVersion {
            guard let step = steps.first(where: { $0.from == current }) else { throw .missingStep(from: current) }
            do { try step.apply(&o) } catch { throw .stepFailed(from: current, message: "\(error)") }
            current += 1
            o["schemaVersion"] = .int(current)
        }
        return Result(document: .object(o), fromVersion: version, documentVersion: current)
    }
}

extension ConfigMigration {
    /// Version 1 → 2. In version 1 the notch pages `news`, `weather` and
    /// `finance` were fixed pages that read their own files. From version 2
    /// they are file-fed widgets. For each of those pages that version 1
    /// listed:
    ///
    /// - an existing `widgets.custom` entry with the page's id and the file
    ///   `<page>.widget.json` is the same widget: `notch` is added to its
    ///   surfaces;
    /// - an existing entry with the page's id and another file is a different
    ///   widget: the page gets a new entry `<page>-page` (and `notch.pages`
    ///   names that id);
    /// - otherwise a new entry `{ "id": "<page>", "file": "<page>.widget.json",
    ///   "surfaces": ["notch"] }` is added; when another entry already uses
    ///   that file name, the new entry gets a free file name.
    ///
    /// `notch.pages` is written out, because the default list changed
    /// (version 1: all four pages; version 2: `meetings` only). An action
    /// named `dismiss` (allowed in version 1, reserved in version 2) is
    /// renamed to a free id starting with `dismiss-command`.
    public static let notchPagesBecomeWidgets = ConfigMigration(
        from: 1, summary: "notch pages news, weather and finance become file-fed widgets"
    ) { doc in
        renameReservedActions(&doc)

        let movedPages = ["news", "weather", "finance"]
        var notch: JSONObject
        switch doc["notch"] {
        case .object(let o)?: notch = o
        case nil: notch = JSONObject()
        default: return   // a wrong type is reported when the document is read
        }
        var pages: [JSONValue]
        switch notch["pages"] {
        case .array(let items)?: pages = items
        case nil: pages = (["meetings"] + movedPages).map { .string($0) }
        default: return
        }

        var widgets: JSONObject
        switch doc["widgets"] {
        case .object(let o)?: widgets = o
        case nil: widgets = JSONObject()
        default: return
        }
        var custom: [JSONValue]
        switch widgets["custom"] {
        case .array(let items)?: custom = items
        case nil: custom = []
        default: return
        }

        func ids() -> Set<String> { Set(custom.compactMap { if case .string(let s)? = $0["id"] { s } else { nil } }) }
        func files() -> Set<String> { Set(custom.compactMap { if case .string(let s)? = $0["file"] { s } else { nil } }) }
        func free(_ base: String, in taken: Set<String>, suffix: String = "") -> String {
            if !taken.contains(base + suffix) { return base + suffix }
            var n = 2
            while taken.contains("\(base)-\(n)\(suffix)") { n += 1 }
            return "\(base)-\(n)\(suffix)"
        }
        func entry(_ id: String, _ file: String) -> JSONValue {
            .object(JSONObject([("id", .string(id)), ("file", .string(file)), ("surfaces", .array([.string("notch")]))]))
        }

        for (index, value) in pages.enumerated() {
            guard case .string(let page) = value, movedPages.contains(page) else { continue }
            let standardFile = "\(page).widget.json"
            if let i = custom.firstIndex(where: { $0["id"] == .string(page) }) {
                guard case .object(var existing) = custom[i] else { continue }
                if existing["file"] == .string(standardFile) {
                    var surfaces: [JSONValue]
                    if case .array(let s)? = existing["surfaces"] { surfaces = s } else { surfaces = [.string("dock")] }
                    if !surfaces.contains(.string("notch")) { surfaces.append(.string("notch")) }
                    existing["surfaces"] = .array(surfaces)
                    custom[i] = .object(existing)
                } else {
                    let id = free("\(page)-page", in: ids())
                    let file = files().contains(standardFile) ? free(id, in: files(), suffix: ".widget.json") : standardFile
                    custom.append(entry(id, file))
                    pages[index] = .string(id)
                }
            } else {
                let file = files().contains(standardFile) ? free("\(page)-page", in: files(), suffix: ".widget.json") : standardFile
                custom.append(entry(page, file))
            }
        }
        notch["pages"] = .array(pages)
        doc["notch"] = .object(notch)
        widgets["custom"] = .array(custom)
        doc["widgets"] = .object(widgets)
    }

    /// Renames an action whose id version 2 reserves (`dismiss`).
    static func renameReservedActions(_ doc: inout JSONObject) {
        guard case .object(var actions)? = doc["actions"], actions["dismiss"] != nil else { return }
        var id = "dismiss-command"
        var n = 2
        while actions[id] != nil { id = "dismiss-command-\(n)"; n += 1 }
        actions.rename("dismiss", to: id)
        doc["actions"] = .object(actions)
    }

    /// Version 2 → 3. Each workspace's `apps`, `folders`, `links` and
    /// `widgets` lists become one `items` list in the order in which version
    /// 2 showed them in the Dock: apps, then folders, then links, then
    /// widgets, each in its own order. An app `instance:<id>` becomes
    /// `{ "instance": "<id>" }`, any other app `{ "app": "<bundle id>" }`,
    /// a folder `{ "folder": <path>, "label": … }`, a link `{ "link": <url>,
    /// "label": … }` and a widget `{ "widget": "<id>" }`. `items` takes the
    /// place of the first of the four keys; other keys keep their place. A
    /// workspace without any of the four keys is not changed. A list or
    /// entry of a wrong type, or a workspace that already has `items` next
    /// to one of the four keys, stops the migration with its path.
    public static let workspaceItemsList = ConfigMigration(
        from: 2, summary: "each workspace's apps, folders, links and widgets become one items list"
    ) { doc in
        guard case .array(let workspaces)? = doc["workspaces"] else { return }
        let oldKeys = ["apps", "folders", "links", "widgets"]
        var migrated: [JSONValue] = []
        for (n, value) in workspaces.enumerated() {
            guard case .object(let w) = value else { migrated.append(value); continue }
            let path = "workspaces[\(n)]"
            func list(_ key: String) throws -> [JSONValue] {
                switch w[key] {
                case nil: return []
                case .array(let a)?: return a
                case let v?: throw MigrationError("\(path).\(key): expected a list, found \(v.typeName)")
                }
            }
            guard oldKeys.contains(where: { w[$0] != nil }) else { migrated.append(value); continue }
            if w["items"] != nil {
                throw MigrationError("\(path): has both items and \(oldKeys.filter { w[$0] != nil }.joined(separator: ", ")); keep only items")
            }
            var items: [JSONValue] = []
            for (i, app) in try list("apps").enumerated() {
                guard case .string(let s) = app else { throw MigrationError("\(path).apps[\(i)]: expected a string, found \(app.typeName)") }
                items.append(AppRef(value: s).json())
            }
            for (key, kind, valueKey) in [("folders", "folder", "path"), ("links", "link", "url")] {
                for (i, entry) in try list(key).enumerated() {
                    guard case .object(let o) = entry else {
                        throw MigrationError("\(path).\(key)[\(i)]: expected an object, found \(entry.typeName)")
                    }
                    var out = JSONObject()
                    for m in o.members { out[m.key == valueKey ? kind : m.key] = m.value }
                    items.append(.object(out))
                }
            }
            for (i, widget) in try list("widgets").enumerated() {
                guard case .string = widget else { throw MigrationError("\(path).widgets[\(i)]: expected a string, found \(widget.typeName)") }
                items.append(.object(JSONObject([("widget", widget)])))
            }
            var out = JSONObject()
            var placed = false
            for m in w.members {
                if oldKeys.contains(m.key) {
                    if !placed { out["items"] = .array(items); placed = true }
                } else {
                    out[m.key] = m.value
                }
            }
            migrated.append(.object(out))
        }
        doc["workspaces"] = .array(migrated)
    }
}

/// A migration step cannot convert the document; the text names the path.
struct MigrationError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

extension ConfigMigration {
    /// Version 3 → 4. Remove retired dictation configuration before
    /// decoding so obsolete commands and shortcuts cannot affect loading.
    public static let retireDictation = ConfigMigration(from: 3, summary: "retire dictation") { doc in
        doc["dictation"] = nil
        if case .array(let actions)? = doc["quickActions"] {
            doc["quickActions"] = .array(actions.filter { action in
                action["builtIn"] != .string("dictate-pt") && action["builtIn"] != .string("dictate-en")
            })
        }
    }
}
