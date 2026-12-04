import Foundation

/// The contents of `layouts.json`: the saved window layout of each workspace.
///
/// "Save layout" records, per workspace, every window's app, display and
/// frame. FreeDesk uses the saved layout after a FreeDesk or Mac restart, after
/// a display is connected again, and for a new window that matches no window
/// record. It is a separate file from `config.json` because FreeDesk writes it
/// often and it is large.
public struct SavedLayouts: Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var workspaces: [WorkspaceLayout]
    /// Keys of `layouts.json` that this version does not know (`UnknownKeys`).
    public var unknownKeys = UnknownKeys(identityKey: "workspace")

    public init(schemaVersion: Int = SavedLayouts.currentSchemaVersion, workspaces: [WorkspaceLayout] = []) {
        self.schemaVersion = schemaVersion
        self.workspaces = workspaces
    }

    /// The saved layout of `workspace`, if any.
    public func layout(for workspace: String) -> WorkspaceLayout? {
        workspaces.first { $0.workspace == workspace }
    }

    /// Replaces the layout of `layout.workspace`, or adds it.
    public mutating func set(_ layout: WorkspaceLayout) {
        if let i = workspaces.firstIndex(where: { $0.workspace == layout.workspace }) { workspaces[i] = layout }
        else { workspaces.append(layout) }
    }

    public mutating func remove(workspace: String) {
        workspaces.removeAll { $0.workspace == workspace }
    }
}

public struct WorkspaceLayout: Equatable, Sendable {
    /// The workspace id from `config.json`.
    public var workspace: String
    /// When the layout was saved (ISO 8601 text).
    public var savedAt: String
    public var windows: [SavedWindow]

    public init(workspace: String, savedAt: String, windows: [SavedWindow]) {
        self.workspace = workspace
        self.savedAt = savedAt
        self.windows = windows
    }
}

public struct SavedWindow: Equatable, Sendable {
    /// A bundle id, or `instance:<id>` for an instance rule.
    public var app: String
    /// The window title when it was saved; used to tell an app's windows apart.
    public var title: String?
    /// The window's document (`kAXDocumentAttribute`, a file URL) when the
    /// app gives one; the first thing compared to choose an entry.
    public var document: String?
    /// The display's UUID (`CGDisplayCreateUUIDFromDisplayID`).
    public var display: String
    /// Position and size in points, in global screen coordinates with the
    /// origin at the top left of the main display (the Accessibility API's
    /// coordinates).
    public var frame: Frame
    /// The usable frame of `display` when the layout was saved. A display
    /// that is connected again in another place of the arrangement moves the
    /// frame with it. Optional: layouts saved before it existed lack it.
    public var displayFrame: Frame?

    public struct Frame: Equatable, Sendable {
        public var x: Double, y: Double, width: Double, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    public init(app: String, title: String? = nil, document: String? = nil, display: String, frame: Frame,
                displayFrame: Frame? = nil) {
        self.displayFrame = displayFrame
        self.app = app
        self.title = title
        self.document = document
        self.display = display
        self.frame = frame
    }
}

extension SavedLayouts: ConfigDocument {
    public static let fileName = "layouts.json"
    public static var migrator: ConfigMigrator { ConfigMigrator(targetVersion: currentSchemaVersion, steps: []) }
    public static var initial: SavedLayouts { SavedLayouts() }

    public static func read(_ value: JSONValue, sink: IssueSink) -> SavedLayouts {
        var result = SavedLayouts()
        guard let r = ObjectReader.make(value, path: .root, sink: sink) else { return result }
        result.schemaVersion = r.int("schemaVersion", default: currentSchemaVersion)
        if let items = r.list("workspaces") {
            result.workspaces = items.compactMap { p, item in
                guard let w = ObjectReader.make(item, path: p, sink: sink) else { return nil }
                defer { w.finish() }
                var layout = WorkspaceLayout(workspace: w.string("workspace"), savedAt: w.string("savedAt", default: ""), windows: [])
                if let windows = w.list("windows") {
                    layout.windows = windows.compactMap { wp, wv in
                        guard let o = ObjectReader.make(wv, path: wp, sink: sink) else { return nil }
                        defer { o.finish() }
                        let app = o.string("app"), title = o.optionalString("title"), document = o.optionalString("document")
                        let display = o.string("display")
                        guard case .array(let nums)? = o.raw("frame"), nums.count == 4,
                              let values = Optional(nums.compactMap(Self.number)), values.count == 4 else {
                            sink.add(wp.appending("frame"), "expected [x, y, width, height]")
                            return nil
                        }
                        var displayFrame: SavedWindow.Frame?
                        if let raw = o.raw("displayFrame") {
                            guard case .array(let d) = raw, d.count == 4, case let v = d.compactMap(Self.number), v.count == 4 else {
                                sink.add(wp.appending("displayFrame"), "expected [x, y, width, height]")
                                return nil
                            }
                            displayFrame = .init(x: v[0], y: v[1], width: v[2], height: v[3])
                        }
                        return SavedWindow(app: app, title: title, document: document, display: display,
                                           frame: .init(x: values[0], y: values[1], width: values[2], height: values[3]),
                                           displayFrame: displayFrame)
                    }
                }
                return layout
            }
        }
        r.finish()
        result.unknownKeys = UnknownKeys(found: sink.unknown, root: value, identityKey: "workspace")
        return result
    }

    static func number(_ v: JSONValue) -> Double? {
        switch v {
        case .int(let i): return Double(i)
        case .double(let d): return d
        default: return nil
        }
    }

    public static func validate(_ document: SavedLayouts) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        var seen = Set<String>()
        for (i, layout) in document.workspaces.enumerated() {
            let p = JSONPath("workspaces").appending(i)
            if !ConfigValidator.isValidId(layout.workspace) {
                issues.append(.init(path: p.appending("workspace"), message: "\"\(layout.workspace)\" is not a workspace id"))
            } else if !seen.insert(layout.workspace).inserted {
                issues.append(.init(path: p.appending("workspace"), message: "\"\(layout.workspace)\" has two saved layouts"))
            }
            if ISO8601DateFormatter().date(from: layout.savedAt) == nil {
                issues.append(.init(path: p.appending("savedAt"), message: "\"\(layout.savedAt)\" is not an ISO 8601 date and time"))
            }
            for (n, w) in layout.windows.enumerated() {
                let wp = p.appending("windows").appending(n)
                if w.app.isEmpty { issues.append(.init(path: wp.appending("app"), message: "must not be empty")) }
                if UUID(uuidString: w.display) == nil {
                    issues.append(.init(path: wp.appending("display"), message: "\"\(w.display)\" is not a display UUID"))
                }
                if w.frame.width <= 0 || w.frame.height <= 0 {
                    issues.append(.init(path: wp.appending("frame"), message: "width and height must be greater than 0"))
                }
            }
        }
        return issues
    }

    public func json() -> JSONValue {
        func num(_ d: Double) -> JSONValue { d == d.rounded() && abs(d) < 1e15 ? .int(Int(d)) : .double(d) }
        return unknownKeys.applied(to: .object(JSONObject([
            ("schemaVersion", .int(schemaVersion)),
            ("workspaces", .array(workspaces.map { layout in
                .object(JSONObject([
                    ("workspace", .string(layout.workspace)),
                    ("savedAt", .string(layout.savedAt)),
                    ("windows", .array(layout.windows.map { w in
                        var o = JSONObject([("app", .string(w.app))])
                        if let t = w.title { o["title"] = .string(t) }
                        if let d = w.document { o["document"] = .string(d) }
                        o["display"] = .string(w.display)
                        o["frame"] = .array([num(w.frame.x), num(w.frame.y), num(w.frame.width), num(w.frame.height)])
                        if let d = w.displayFrame {
                            o["displayFrame"] = .array([num(d.x), num(d.y), num(d.width), num(d.height)])
                        }
                        return .object(o)
                    })),
                ]))
            })),
        ])))
    }
}
