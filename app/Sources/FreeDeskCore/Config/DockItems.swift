import Foundation

// The items of a workspace's Dock: one ordered list of apps, instances,
// app groups, widget tiles, folders and links (`Workspace.items`, schema
// version 3). The Dock shows them in this order, without separators.

/// An app that a workspace can keep in its Dock: an app by bundle id, or
/// an instance rule of `dock.instances` by id.
public enum AppRef: Hashable, Sendable {
    case bundle(String)
    case instance(String)

    /// The written form of schema version 2 and of the Settings chips: the
    /// bundle id, or `instance:<id>`.
    public var value: String {
        switch self {
        case .bundle(let id): return id
        case .instance(let id): return Workspace.instancePrefix + id
        }
    }

    public init(value: String) {
        if value.hasPrefix(Workspace.instancePrefix) {
            self = .instance(String(value.dropFirst(Workspace.instancePrefix.count)))
        } else {
            self = .bundle(value)
        }
    }

    /// Two references name the same app. Bundle ids are compared without
    /// case, as macOS does.
    public func same(_ other: AppRef) -> Bool {
        switch (self, other) {
        case let (.bundle(a), .bundle(b)): return a.caseInsensitiveCompare(b) == .orderedSame
        case let (.instance(a), .instance(b)): return a == b
        default: return false
        }
    }
}

/// A group of apps in the Dock (`{ "group": "<id>", "name": …, "apps": […] }`).
/// The Dock shows one tile with the first four app icons; a click opens a
/// panel with all of them.
public struct AppGroup: Equatable, Sendable, Identifiable {
    /// Unique in its workspace (`a-z`, `0-9`, `-`).
    public var id: String
    public var name: String
    /// The group's apps in order; at least two.
    public var apps: [AppRef]

    public init(id: String, name: String, apps: [AppRef]) {
        self.id = id
        self.name = name
        self.apps = apps
    }

    /// A group holds at least this many apps; with fewer it becomes a plain
    /// app (`DockGroups`).
    public static let minimumApps = 2
}

/// One item of a workspace's Dock list.
public enum DockItem: Equatable, Sendable {
    case app(AppRef)
    case group(AppGroup)
    /// A built-in widget id (`BuiltInWidget`) or the id of a `widgets.custom` entry.
    case widget(String)
    case folder(FolderEntry)
    case link(LinkEntry)

    public var appRef: AppRef? { if case .app(let r) = self { r } else { nil } }
    public var group: AppGroup? { if case .group(let g) = self { g } else { nil } }
    public var widgetId: String? { if case .widget(let w) = self { w } else { nil } }

    /// The JSON key that names the item's kind.
    public var kindName: String {
        switch self {
        case .app(.bundle): return "app"
        case .app(.instance): return "instance"
        case .group: return "group"
        case .widget: return "widget"
        case .folder: return "folder"
        case .link: return "link"
        }
    }

    /// Two list items stand for the same thing: the same app, the same
    /// group id, the same widget, or equal folder or link values.
    public func same(_ other: DockItem) -> Bool {
        switch (self, other) {
        case let (.app(a), .app(b)): return a.same(b)
        case let (.group(a), .group(b)): return a.id == b.id
        default: return self == other
        }
    }
}

extension Workspace {
    /// The workspace's apps, in Dock order, with the apps of each group in
    /// place of the group.
    public var allApps: [AppRef] {
        items.flatMap { item -> [AppRef] in
            switch item {
            case .app(let r): return [r]
            case .group(let g): return g.apps
            default: return []
            }
        }
    }

    /// The widget ids of the list, in order.
    public var widgetIds: [String] { items.compactMap(\.widgetId) }

    public var groups: [AppGroup] { items.compactMap(\.group) }

    /// The list item that holds the app: its index, and the group id when
    /// the app is in a group.
    public func location(of app: AppRef) -> (index: Int, groupId: String?)? {
        for (i, item) in items.enumerated() {
            switch item {
            case .app(let r) where r.same(app): return (i, nil)
            case .group(let g) where g.apps.contains(where: { $0.same(app) }): return (i, g.id)
            default: continue
            }
        }
        return nil
    }

    /// Removes every reference to the app: list items and group members. A
    /// group left with fewer than two apps becomes its remaining app.
    public mutating func removeApp(_ app: AppRef) {
        items.removeAll { $0.appRef?.same(app) == true }
        for i in items.indices.reversed() {
            guard var g = items[i].group else { continue }
            g.apps.removeAll { $0.same(app) }
            items[i] = DockGroups.normalized(g)
        }
        items.removeAll { if case .group(let g) = $0 { g.apps.isEmpty } else { false } }
    }

    /// Removes every widget item with this id.
    public mutating func removeWidget(_ id: String) {
        items.removeAll { $0.widgetId == id }
    }
}

// MARK: - Reading and writing

extension DockItem {
    static let kindKeys = ["app", "instance", "group", "widget", "folder", "link"]

    /// Reads one list item: an object with exactly one kind key.
    static func read(_ v: JSONValue, path: JSONPath, sink: IssueSink) -> DockItem? {
        guard let r = ObjectReader.make(v, path: path, sink: sink) else { return nil }
        defer { r.finish() }
        let present = kindKeys.filter { r.has($0) }
        guard present.count == 1, let key = present.first else {
            r.accept("app", "instance", "group", "widget", "folder", "link", "name", "apps", "label")
            sink.add(path, present.isEmpty
                     ? "needs one of \(kindKeys.map { "\"\($0)\"" }.joined(separator: ", "))"
                     : "set only one of \(present.map { "\"\($0)\"" }.joined(separator: ", "))")
            return nil
        }
        switch key {
        case "app": return .app(.bundle(r.string("app")))
        case "instance": return .app(.instance(r.string("instance")))
        case "widget": return .widget(r.string("widget"))
        case "folder": return .folder(FolderEntry(path: r.string("folder"), label: r.string("label", default: "")))
        case "link": return .link(LinkEntry(url: r.string("link"), label: r.string("label", default: "")))
        default:
            var g = AppGroup(id: r.string("group"), name: r.string("name", default: ""), apps: [])
            if let members = r.list("apps") {
                g.apps = members.compactMap { p, m in
                    guard let item = DockItem.read(m, path: p, sink: sink) else { return nil }
                    guard case .app(let ref) = item else {
                        sink.add(p, "a group holds only apps and instances, not a \(item.kindName)")
                        return nil
                    }
                    return ref
                }
            } else {
                _ = r.raw("apps")
                sink.add(path.appending("apps"), "missing; expected a list of apps")
            }
            return .group(g)
        }
    }

    func json() -> JSONValue {
        switch self {
        case .app(let r): return r.json()
        case .group(let g):
            return .object(JSONObject([("group", .string(g.id)), ("name", .string(g.name)),
                                       ("apps", .array(g.apps.map { $0.json() }))]))
        case .widget(let id): return .object(JSONObject([("widget", .string(id))]))
        case .folder(let f): return .object(JSONObject([("folder", .string(f.path)), ("label", .string(f.label))]))
        case .link(let l): return .object(JSONObject([("link", .string(l.url)), ("label", .string(l.label))]))
        }
    }
}

extension AppRef {
    func json() -> JSONValue {
        switch self {
        case .bundle(let id): return .object(JSONObject([("app", .string(id))]))
        case .instance(let id): return .object(JSONObject([("instance", .string(id))]))
        }
    }
}
