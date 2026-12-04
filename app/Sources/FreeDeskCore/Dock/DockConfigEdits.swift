import Foundation

/// Changes to `config.json` that the Dock's right-click menu makes.
public enum DockConfigEdits {
    /// The workspace `apps` value of an entry: the bundle id, or
    /// `instance:<id>`.
    public static func pinValue(for entry: DockAppEntry) -> String? {
        switch entry.kind {
        case .app(let bundleId): return bundleId
        case .instance(let rule): return Workspace.instancePrefix + rule.id
        case .process: return nil
        }
    }

    /// Pins the entry at the end of the workspace's apps, or unpins it.
    public static func setPinned(_ pinned: Bool, entry: DockAppEntry, workspaceId: String,
                                 in config: FreeDeskConfig) -> FreeDeskConfig {
        guard let value = pinValue(for: entry),
              let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return config }
        var c = config
        let same: (String) -> Bool = { $0.caseInsensitiveCompare(value) == .orderedSame }
        if pinned {
            if !c.workspaces[w].apps.contains(where: same) { c.workspaces[w].apps.append(value) }
        } else {
            c.workspaces[w].apps.removeAll(where: same)
        }
        return c
    }

    /// Adds a hide rule for the app's bundle id and unpins the app in every
    /// workspace, so the app has no Dock icon anywhere.
    public static func alwaysHide(bundleId: String, in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        let same: (String) -> Bool = { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
        if !c.dock.hideApps.contains(where: { $0.kind == .bundleId && same($0.value) }) {
            c.dock.hideApps.append(HideRule(kind: .bundleId, value: bundleId))
        }
        for w in c.workspaces.indices { c.workspaces[w].apps.removeAll(where: same) }
        return c
    }

    /// Removes a folder or link from a workspace.
    public static func removeFolder(path: String, workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        guard let w = c.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return config }
        c.workspaces[w].folders.removeAll { $0.path == path }
        return c
    }

    public static func removeLink(url: String, workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig {
        var c = config
        guard let w = c.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return config }
        c.workspaces[w].links.removeAll { $0.url == url }
        return c
    }
}
