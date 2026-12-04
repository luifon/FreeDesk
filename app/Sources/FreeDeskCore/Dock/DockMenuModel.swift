import Foundation

/// The right-click menu of a Dock app entry, as a list of items. The app
/// turns it into an `NSMenu`; with Option held the Quit item becomes Force
/// Quit and Finder gets Relaunch, as in the macOS Dock.
public enum DockMenuItem: Equatable, Sendable {
    case newWindow
    case showInFinder
    /// Pin or unpin in the named workspace; `pinned` is the current state.
    case keepInDock(workspace: String, pinned: Bool)
    case alwaysHide
    case quit
    case forceQuit
    case relaunch
    case open
    /// Moves the app's windows of the active workspace to another workspace.
    case moveWindows(workspaceId: String, workspaceName: String)
    /// Takes the app out of its group; it follows the group in the Dock.
    case removeFromGroup(groupName: String)
    case separator

    public var title: String {
        switch self {
        case .newWindow: return "New Window"
        case .showInFinder: return "Show in Finder"
        case .keepInDock(let ws, _): return "Keep in Dock (\(ws))"
        case .alwaysHide: return "Always hide this app"
        case .quit: return "Quit"
        case .forceQuit: return "Force Quit"
        case .relaunch: return "Relaunch"
        case .open: return "Open"
        case .moveWindows(_, let name): return "Move windows to \(name)"
        case .removeFromGroup(let name): return "Remove from group \(name)"
        case .separator: return "—"
        }
    }
}

public enum DockMenuModel {
    public static let finderBundleId = "com.apple.finder"

    /// The menu for an app entry. `option` is true while the Option key is
    /// held. `moveTargets` are the other workspaces (id, name); they are
    /// offered when the app has windows in the active workspace.
    /// `groupName` names the group that shows the app, if any.
    public static func items(for entry: DockAppEntry, workspaceName: String, option: Bool,
                             moveTargets: [(id: String, name: String)] = [], groupName: String? = nil) -> [DockMenuItem] {
        var items: [DockMenuItem] = []
        let isFinder = entry.bundleId?.caseInsensitiveCompare(finderBundleId) == .orderedSame
        if entry.isRunning {
            items.append(.newWindow)
        } else {
            items.append(.open)
        }
        if entry.bundlePath != nil || entry.bundleId != nil { items.append(.showInFinder) }
        items.append(.separator)
        switch entry.kind {
        case .app:
            items.append(.keepInDock(workspace: workspaceName, pinned: entry.isPinned))
            // A hide rule for Finder would leave no way to reach it.
            if !isFinder { items.append(.alwaysHide) }
        case .instance:
            // An instance is pinned as `instance:<id>`. A hide rule would
            // name the whole app, so it is not offered here.
            items.append(.keepInDock(workspace: workspaceName, pinned: entry.isPinned))
        case .process:
            break
        }
        if let groupName { items.append(.removeFromGroup(groupName: groupName)) }
        if entry.isRunning && !moveTargets.isEmpty {
            items.append(.separator)
            items += moveTargets.map { .moveWindows(workspaceId: $0.id, workspaceName: $0.name) }
        }
        if entry.isRunning {
            if isFinder {
                // Finder has no Quit in the macOS Dock; Option shows Relaunch.
                if option { items += [.separator, .relaunch] }
            } else {
                items += [.separator, option ? .forceQuit : .quit]
            }
        }
        return items
    }
}
