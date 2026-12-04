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
    /// Listed in the current workspace's `apps`.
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
    /// Position in the workspace's `folders`; keeps two entries with the
    /// same path apart.
    public var index: Int
    public var id: String { "folder:\(index):" + path }
    /// The path as written in the configuration (`~` for the home folder).
    public var path: String
    public var label: String
}

public struct DockLinkEntry: Equatable, Sendable, Identifiable {
    /// Position in the workspace's `links`.
    public var index: Int
    public var id: String { "link:\(index):" + url }
    public var url: String
    public var label: String
}

/// The content of one Dock, in display order: apps, then folders and links,
/// then widget tiles. The view draws a separator between non-empty groups.
public struct DockContent: Equatable, Sendable {
    public var apps: [DockAppEntry]
    public var folders: [DockFolderEntry]
    public var links: [DockLinkEntry]
    /// Widget ids from the workspace's `widgets`, in order.
    public var widgets: [String]

    public init(apps: [DockAppEntry] = [], folders: [DockFolderEntry] = [], links: [DockLinkEntry] = [],
                widgets: [String] = []) {
        self.apps = apps
        self.folders = folders
        self.links = links
        self.widgets = widgets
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
/// - Pinned apps (the workspace's `apps`) come first, in configuration order,
///   running or not.
/// - Running apps that are not pinned follow, in start order. An app that
///   quits leaves the Dock unless it is pinned.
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

        var apps: [DockAppEntry] = []
        var seen = Set<String>()
        for item in workspace.apps {
            let key: String
            let kind: DockAppKind
            if item.hasPrefix(Workspace.instancePrefix) {
                let id = String(item.dropFirst(Workspace.instancePrefix.count))
                guard let rule = rulesById[id] else { continue }
                key = instanceKey(id)
                kind = .instance(rule)
            } else {
                // A pinned entry matches the running app's key whatever the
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
                if HideRuleMatcher.hides(bundleId: item, name: name, rules: settings.hideApps) {
                    continue
                }
            }
            guard seen.insert(key).inserted else { continue }
            apps.append(entry(key: key, kind: kind, pinned: true))
        }
        for key in order where !seen.contains(key) {
            seen.insert(key)
            apps.append(entry(key: key, kind: groups[key]!.kind, pinned: false))
        }

        return DockContent(
            apps: apps,
            folders: workspace.folders.enumerated().map { DockFolderEntry(index: $0.offset, path: $0.element.path, label: $0.element.label) },
            links: workspace.links.enumerated().map { DockLinkEntry(index: $0.offset, url: $0.element.url, label: $0.element.label) },
            widgets: workspace.widgets.filter { !disabledWidgets.contains($0) })
    }

    public static func appKey(_ bundleId: String) -> String { "app:" + bundleId }
    public static func instanceKey(_ id: String) -> String { "instance:" + id }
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
