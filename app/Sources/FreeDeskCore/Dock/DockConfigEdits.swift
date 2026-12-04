import Foundation

/// Changes to `config.json` that the Dock's right-click menu makes.
public enum DockConfigEdits {
    /// The app reference of an entry, or `nil` for a process without a
    /// bundle id (it cannot be kept).
    public static func appRef(for entry: DockAppEntry) -> AppRef? {
        switch entry.kind {
        case .app(let bundleId): return .bundle(bundleId)
        case .instance(let rule): return .instance(rule.id)
        case .process: return nil
        }
    }

    /// Keeps the entry at the end of the workspace's apps (after its last
    /// app or group), or removes it from the workspace (from a group too).
    public static func setPinned(_ pinned: Bool, entry: DockAppEntry, workspaceId: String,
                                 in config: FreeDeskConfig) -> FreeDeskConfig {
        guard let ref = appRef(for: entry),
              let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return config }
        var c = config
        if pinned {
            guard c.workspaces[w].location(of: ref) == nil else { return config }
            let items = c.workspaces[w].items
            let lastApp = items.lastIndex { if case .app = $0 { true } else { $0.group != nil } }
            c.workspaces[w].items.insert(.app(ref), at: lastApp.map { $0 + 1 } ?? 0)
        } else {
            c.workspaces[w].removeApp(ref)
        }
        return c
    }

    /// Adds a hide rule for the app's bundle id and removes the app from
    /// every workspace, so the app has no Dock icon anywhere.
    public static func alwaysHide(bundleId: String, in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        let same: (String) -> Bool = { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
        if !c.dock.hideApps.contains(where: { $0.kind == .bundleId && same($0.value) }) {
            c.dock.hideApps.append(HideRule(kind: .bundleId, value: bundleId))
        }
        for w in c.workspaces.indices { c.workspaces[w].removeApp(.bundle(bundleId)) }
        return c
    }

    /// Removes the folder at `index` of a workspace's `items`, if it is
    /// still that folder (the file may have changed since the menu opened).
    public static func removeFolder(at index: Int, path: String, workspaceId: String,
                                    in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        guard let w = c.workspaces.firstIndex(where: { $0.id == workspaceId }),
              c.workspaces[w].items.indices.contains(index),
              case .folder(let f) = c.workspaces[w].items[index], f.path == path
        else { return config }
        c.workspaces[w].items.remove(at: index)
        return c
    }

    /// Removes the link at `index` of a workspace's `items`, if it is still
    /// that link.
    public static func removeLink(at index: Int, url: String, workspaceId: String,
                                  in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        guard let w = c.workspaces.firstIndex(where: { $0.id == workspaceId }),
              c.workspaces[w].items.indices.contains(index),
              case .link(let l) = c.workspaces[w].items[index], l.url == url
        else { return config }
        c.workspaces[w].items.remove(at: index)
        return c
    }

    /// Takes an app out of its group and puts it directly after the group
    /// (a group left with one app becomes that app).
    public static func removeFromGroup(_ app: AppRef, workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig? {
        guard let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return nil }
        var c = config
        return c.workspaces[w].takeOutOfGroup(app) ? c : nil
    }
}
