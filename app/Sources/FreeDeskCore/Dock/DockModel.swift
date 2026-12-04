import Foundation

/// What a Dock entry stands for.
public enum DockAppKind: Equatable, Sendable {
    /// Every process of the app that no instance rule claims.
    case app(bundleId: String)
    /// The processes that an instance rule (`dock.instances`) matches.
    case instance(InstanceRule)
    /// A running app without a bundle id (rare: a bare executable with a
    /// regular activation policy), identified by its process.
    case process(pid: Int32)
}

/// One app icon in the Dock.
public struct DockAppEntry: Equatable, Sendable, Identifiable {
    /// Stable key: `app:<bundleId>`, `instance:<id>` or `pid:<pid>`.
    public var id: String
    public var kind: DockAppKind
    public var label: String
    /// Bundle id used to find the app when it is not running.
    public var bundleId: String?
    /// Path of the app bundle of a running process, if known.
    public var bundlePath: String?
    /// The instance rule's own icon file, if it names one.
    public var iconPath: String?
    /// Processes that belong to this entry, in start order.
    public var pids: [Int32]
    /// Kept in the current workspace's `items` (in the list or in a group).
    public var isPinned: Bool
    /// The widget whose tile replaces the icon (`dock.appWidgets`).
    public var widget: String?
    /// The name shown above the icon on hover (`DockLabels`); `label` when
    /// not set.
    public var dockLabel: String? = nil
    public var shortLabel: String { dockLabel ?? label }

    public var isRunning: Bool { !pids.isEmpty }
}

public struct DockFolderEntry: Equatable, Sendable, Identifiable {
    /// Position in the workspace's `items`; keeps two entries with the
    /// same path apart.
    public var index: Int
    public var id: String { "folder:\(index):" + path }
    /// The path as written in the configuration (`~` for the home folder).
    public var path: String
    public var label: String
}

public struct DockLinkEntry: Equatable, Sendable, Identifiable {
    /// Position in the workspace's `items`.
    public var index: Int
    public var id: String { "link:\(index):" + url }
    public var url: String
    public var label: String
}

/// An app group in the Dock: one tile, and a panel with its apps.
public struct DockGroupEntry: Equatable, Sendable, Identifiable {
    /// `group:<group id>`.
    public var id: String { DockModel.groupKey(group.id) }
    /// The group as configured, hidden apps included.
    public var group: AppGroup
    /// The group's apps that the Dock shows, in group order.
    public var members: [DockAppEntry]

    public init(group: AppGroup, members: [DockAppEntry]) {
        self.group = group
        self.members = members
    }

    /// The tile shows the running dot when any app of the group runs.
    public var isRunning: Bool { members.contains(where: \.isRunning) }
    /// The apps whose icons the tile shows (2 × 2).
    public var tileMembers: [DockAppEntry] { Array(members.prefix(4)) }
}

/// One element of the Dock row.
public enum DockRowItem: Equatable, Sendable, Identifiable {
    case app(DockAppEntry)
    case group(DockGroupEntry)
    case widget(String)
    case folder(DockFolderEntry)
    case link(DockLinkEntry)

    public var id: String {
        switch self {
        case .app(let a): return a.id
        case .group(let g): return g.id
        case .widget(let w): return DockModel.widgetKey(w)
        case .folder(let f): return f.id
        case .link(let l): return l.id
        }
    }

    public var app: DockAppEntry? { if case .app(let a) = self { a } else { nil } }
    public var groupEntry: DockGroupEntry? { if case .group(let g) = self { g } else { nil } }
}

/// The content of one Dock: the row in display order.
public struct DockContent: Equatable, Sendable {
    public var items: [DockRowItem]

    public init(items: [DockRowItem] = []) {
        self.items = items
    }

    /// Every app entry: the row's apps and the shown apps of each group, in
    /// row order.
    public var apps: [DockAppEntry] {
        items.flatMap { item -> [DockAppEntry] in
            switch item {
            case .app(let a): return [a]
            case .group(let g): return g.members
            default: return []
            }
        }
    }

    /// The row's apps without the grouped ones.
    public var rowApps: [DockAppEntry] { items.compactMap(\.app) }
    public var groups: [DockGroupEntry] { items.compactMap(\.groupEntry) }
    public var widgets: [String] { items.compactMap { if case .widget(let w) = $0 { w } else { nil } } }
    public var folders: [DockFolderEntry] { items.compactMap { if case .folder(let f) = $0 { f } else { nil } } }
    public var links: [DockLinkEntry] { items.compactMap { if case .link(let l) = $0 { l } else { nil } } }

    /// The group that shows the app entry, if any.
    public func group(containing entryId: String) -> DockGroupEntry? {
        groups.first { $0.members.contains { $0.id == entryId } }
    }

    /// Removes app entries from the row and from the groups; a group with
    /// no shown app leaves the row.
    public mutating func removeApps(_ ids: Set<String>) {
        items = items.compactMap { item in
            switch item {
            case .app(let a): return ids.contains(a.id) ? nil : item
            case .group(var g):
                g.members.removeAll { ids.contains($0.id) }
                return g.members.isEmpty ? nil : .group(g)
            default: return item
            }
        }
    }

    /// The entry key of every process that has an icon, by process id.
    public var entryByPid: [Int32: String] {
        var map: [Int32: String] = [:]
        for app in apps { for pid in app.pids { map[pid] = app.id } }
        return map
    }
}

/// Builds the Dock's content from the configuration and the running apps.
///
/// Rules:
/// - The workspace's `items` are shown in their order: apps (running or
///   not), app groups, widget tiles, folders and links.
/// - An app in a group is shown only in its group, also while it runs. A
///   group whose apps are all hidden is not shown.
/// - Running apps that are not kept in the workspace follow the last app or
///   group of the list (at the start when it has none), in start order. An
///   app that quits leaves the Dock unless the workspace keeps it.
/// - An app listed twice is shown at its first place only.
/// - A process that an instance rule matches belongs to that instance's
///   entry, never to the app's plain entry. An instance that is not pinned
///   appears while it runs, like any other app.
/// - A hide rule (`dock.hideApps`) removes every matching process and every
///   matching pinned entry; for a pinned app that does not run, the rule's
///   name pattern is matched against the installed app's name. The
///   configuration's validator does not stop a pinned app from also
///   matching a hide rule, so the hide rule decides.
/// - Instance rules come before hide rules: an instance is configured on
///   purpose, so a hide rule for the same app (for example "Always hide" on
///   the plain browser icon) does not hide it. To hide an instance, remove
///   its rule.
/// - Downloads and Trash are never shown (FreeDesk has no such entries).
/// - A widget id in `disabledWidgets` (`WidgetSettings.disabledWidgets`, a
///   built-in widget turned off in Settings) gets no tile, also when the
///   workspace lists it.
public enum DockModel {
    /// `appName` gives the installed app's name for a bundle id (`nil` when
    /// it is not installed); it names pinned apps that do not run.
    public static func build(workspace: Workspace, settings: DockSettings,
                             processes: [RunningProcess], ownPid: Int32? = nil,
                             disabledWidgets: Set<String> = [],
                             appName: (String) -> String? = { _ in nil }) -> DockContent {
        let rulesById = Dictionary(settings.instances.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let widgetByBundle = Dictionary(settings.appWidgets.map { ($0.bundleId.lowercased(), $0.widget) },
                                        uniquingKeysWith: { a, _ in a })

        // Group processes by entry key, in start order.
        var groups: [String: (kind: DockAppKind, processes: [RunningProcess])] = [:]
        var order: [String] = []
        for process in processes.sorted(by: RunningProcess.startOrder) {
            if let ownPid, process.pid == ownPid { continue }
            let key: String
            let kind: DockAppKind
            if let rule = InstanceMatcher.match(process, rules: settings.instances) {
                key = instanceKey(rule.id)
                kind = .instance(rule)
            } else if HideRuleMatcher.hides(process, rules: settings.hideApps) {
                continue
            } else if let bundleId = process.bundleId {
                key = appKey(bundleId)
                kind = .app(bundleId: bundleId)
            } else {
                key = "pid:\(process.pid)"
                kind = .process(pid: process.pid)
            }
            if groups[key] == nil { order.append(key) }
            groups[key, default: (kind, [])].processes.append(process)
        }

        func entry(key: String, kind: DockAppKind, pinned: Bool) -> DockAppEntry {
            let procs = groups[key]?.processes ?? []
            let first = procs.first
            switch kind {
            case .app(let bundleId):
                let name = first?.name ?? appName(bundleId) ?? bundleId
                return DockAppEntry(id: key, kind: kind, label: name, bundleId: bundleId,
                                    bundlePath: first?.bundlePath, iconPath: nil, pids: procs.map(\.pid),
                                    isPinned: pinned, widget: widgetByBundle[bundleId.lowercased()],
                                    dockLabel: DockLabels.label(name: name, bundleId: bundleId, configured: settings.appLabels))
            case .instance(let rule):
                return DockAppEntry(id: key, kind: kind, label: rule.label, bundleId: rule.bundleId,
                                    bundlePath: first?.bundlePath, iconPath: rule.icon, pids: procs.map(\.pid),
                                    isPinned: pinned, widget: nil)
            case .process:
                return DockAppEntry(id: key, kind: kind, label: first?.name ?? key, bundleId: nil,
                                    bundlePath: first?.bundlePath, iconPath: nil, pids: procs.map(\.pid),
                                    isPinned: pinned, widget: nil)
            }
        }

        var seen = Set<String>()
        /// The Dock entry of a kept app, or `nil` when the Dock does not
        /// show it (an instance without a rule, a hidden app, a repeat).
        func keptEntry(_ ref: AppRef) -> DockAppEntry? {
            let key: String
            let kind: DockAppKind
            switch ref {
            case .instance(let id):
                guard let rule = rulesById[id] else { return nil }
                key = instanceKey(id)
                kind = .instance(rule)
            case .bundle(let item):
                // A kept entry matches the running app's key whatever the
                // case of the bundle id in the configuration.
                let running = groups.first { k, g in
                    if case .app(let b) = g.kind { return b.caseInsensitiveCompare(item) == .orderedSame && k.hasPrefix("app:") }
                    return false
                }
                if let running {
                    key = running.key
                    kind = running.value.kind
                } else {
                    key = appKey(item)
                    kind = .app(bundleId: item)
                }
                let name = groups[key]?.processes.first?.name ?? appName(item)
                if HideRuleMatcher.hides(bundleId: item, name: name, rules: settings.hideApps) { return nil }
            }
            guard seen.insert(key).inserted else { return nil }
            return entry(key: key, kind: kind, pinned: true)
        }

        var items: [DockRowItem] = []
        /// Where the running apps that are not kept go: after the last app
        /// or group of the list.
        var runningInsert = 0
        for (index, item) in workspace.items.enumerated() {
            switch item {
            case .app(let ref):
                guard let e = keptEntry(ref) else { continue }
                items.append(.app(e))
                runningInsert = items.count
            case .group(let g):
                let members = g.apps.compactMap(keptEntry)
                guard !members.isEmpty else { continue }
                items.append(.group(DockGroupEntry(group: g, members: members)))
                runningInsert = items.count
            case .widget(let id):
                if !disabledWidgets.contains(id) { items.append(.widget(id)) }
            case .folder(let f):
                items.append(.folder(DockFolderEntry(index: index, path: f.path, label: f.label)))
            case .link(let l):
                items.append(.link(DockLinkEntry(index: index, url: l.url, label: l.label)))
            }
        }
        var running: [DockRowItem] = []
        for key in order where !seen.contains(key) {
            seen.insert(key)
            running.append(.app(entry(key: key, kind: groups[key]!.kind, pinned: false)))
        }
        items.insert(contentsOf: running, at: runningInsert)
        return DockContent(items: items)
    }

    public static func appKey(_ bundleId: String) -> String { "app:" + bundleId }
    public static func instanceKey(_ id: String) -> String { "instance:" + id }
    public static func groupKey(_ id: String) -> String { "group:" + id }
    public static func widgetKey(_ id: String) -> String { "widget:" + id }
}

/// Decides whether a process belongs to an instance rule.
public enum InstanceMatcher {
    /// The first rule whose bundle id equals the process's bundle id (case
    /// does not matter) and whose `argumentContains` text appears in one of
    /// the process's start arguments. A process whose arguments cannot be
    /// read matches no rule.
    public static func match(_ process: RunningProcess, rules: [InstanceRule]) -> InstanceRule? {
        guard let bundleId = process.bundleId, let args = process.arguments else { return nil }
        return rules.first { rule in
            !rule.argumentContains.isEmpty
                && rule.bundleId.caseInsensitiveCompare(bundleId) == .orderedSame
                && args.contains { $0.contains(rule.argumentContains) }
        }
    }
}

/// Decides whether a hide rule removes an app from the Dock.
public enum HideRuleMatcher {
    public static func hides(_ process: RunningProcess, rules: [HideRule]) -> Bool {
        hides(bundleId: process.bundleId, name: process.name, rules: rules)
    }

    /// A `bundleId` rule matches the exact bundle id (case does not matter);
    /// a `namePattern` rule matches when the app's name contains the text
    /// (case does not matter).
    public static func hides(bundleId: String?, name: String?, rules: [HideRule]) -> Bool {
        rules.contains { rule in
            let value = rule.value.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { return false }
            switch rule.kind {
            case .bundleId:
                return bundleId.map { $0.caseInsensitiveCompare(value) == .orderedSame } ?? false
            case .namePattern:
                return name.map { $0.range(of: value, options: .caseInsensitive) != nil } ?? false
            }
        }
    }
}
