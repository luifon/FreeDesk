import Foundation

/// The app key of a process for workspaces: the same key as
/// `SavedWindow.app` and the Dock's pinned entries.
public enum WorkspaceAppKey {
    /// `instance:<id>` for a process that an instance rule matches, the
    /// bundle id otherwise, `pid:<n>` without a bundle id. `nil` for a
    /// process that a hide rule removes from the Dock: its windows take no
    /// part in workspaces (test browsers and similar), so nothing minimizes
    /// a window that the Dock cannot show.
    public static func key(for process: RunningProcess, settings: DockSettings) -> String? {
        if let rule = InstanceMatcher.match(process, rules: settings.instances) {
            return Workspace.instancePrefix + rule.id
        }
        if HideRuleMatcher.hides(process, rules: settings.hideApps) { return nil }
        return process.bundleId ?? "pid:\(process.pid)"
    }
}

/// What the Dock and the preview panel show of other workspaces' windows.
public enum WorkspaceVisibility {
    /// Splits an app's preview windows: the active workspace's windows and
    /// windows without a record are shown as cards; the other workspaces'
    /// windows become one entry "N in <workspace>". `names` maps workspace
    /// ids to names.
    public static func previewSplit(windows: [PreviewWindow], state: WorkspaceState,
                                    names: [String: String]) -> (shown: [PreviewWindow], other: OtherWorkspaceWindows?) {
        var shown: [PreviewWindow] = []
        var other: [String] = []
        for w in windows {
            if let id = w.windowId, let r = state.record(windowId: id, pid: w.pid), r.workspace != state.active {
                other.append(r.workspace)
            } else {
                shown.append(w)
            }
        }
        guard !other.isEmpty else { return (shown, nil) }
        var order: [String] = []
        for id in other where !order.contains(id) { order.append(id) }
        let label = order.map { names[$0] ?? $0 }.joined(separator: ", ")
        return (shown, OtherWorkspaceWindows(count: other.count, workspaceName: label))
    }

    /// Dock entries that are not shown in the active workspace: running
    /// apps that are not pinned there and whose every window belongs to
    /// another workspace (their minimized windows do not show in this
    /// workspace's Dock). An app without windows stays, as in the macOS Dock.
    /// An app in `degraded` (its accessibility answer misses on-screen
    /// windows) is never hidden: FreeDesk cannot see all its windows.
    public static func hiddenDockEntries(apps: [DockAppEntry], state: WorkspaceState,
                                         degraded: Set<Int32> = []) -> Set<String> {
        var byPid: [Int32: [WindowRecord]] = [:]
        for r in state.records where r.isAlive { byPid[r.pid, default: []].append(r) }
        var out = Set<String>()
        for app in apps where app.isRunning && !app.isPinned && !app.pids.contains(where: degraded.contains) {
            let records = app.pids.flatMap { byPid[$0] ?? [] }
            if !records.isEmpty && records.allSatisfy({ $0.workspace != state.active }) { out.insert(app.id) }
        }
        return out
    }

    /// Number of the active workspace's live windows among `pids`.
    public static func windowsInActive(pids: [Int32], state: WorkspaceState) -> (active: Int, other: Int) {
        let set = Set(pids)
        let records = state.records.filter { $0.isAlive && set.contains($0.pid) }
        let active = records.filter { $0.workspace == state.active }.count
        return (active, records.count - active)
    }
}
