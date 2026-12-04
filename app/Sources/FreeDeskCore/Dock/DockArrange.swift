import CoreGraphics
import Foundation

/// The lists of the Dock row that a drag can reorder. An item moves only
/// inside its own list: apps among apps, folders among folders, links among
/// links, widget tiles among widget tiles.
public enum DockDragGroup: String, Equatable, Sendable {
    case apps, folders, links, widgets
}

/// Drag to arrange: where a dragged item lands, and the configuration
/// change that keeps the new order.
public enum DockArrange {
    /// Distance in points that the pointer must move with the button down
    /// before a press becomes a drag. A press that moves less is a click.
    public static let dragThreshold: CGFloat = 4

    /// True when the pointer moved far enough from `start` to start a drag.
    public static func isDrag(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= dragThreshold
    }

    /// The left edge of each item when the items are laid out in `order`
    /// (indices into `widths`) from `startX`, with `DockMetrics.gap`
    /// between them.
    public static func positions(widths: [CGFloat], order: [Int], startX: CGFloat) -> [CGFloat] {
        var xs = [CGFloat](repeating: 0, count: widths.count)
        var x = startX
        for (n, i) in order.enumerated() {
            if n > 0 { x += DockMetrics.gap }
            xs[i] = x
            x += widths[i]
        }
        return xs
    }

    /// The order of a group with item `from` moved to position `to`.
    public static func order(count: Int, moving from: Int, to: Int) -> [Int] {
        var order = Array(0..<count)
        guard order.indices.contains(from) else { return order }
        let item = order.remove(at: from)
        order.insert(item, at: min(max(0, to), order.count))
        return order
    }

    /// The position (0 ..< widths.count) at which the dragged item lands:
    /// the position whose slot center, with the item placed there, is
    /// nearest to the dragged item's center `centerX`. `startX` is the left
    /// edge of the group's first slot. On equal distance the lower position
    /// wins.
    public static func targetIndex(widths: [CGFloat], dragged: Int, centerX: CGFloat, startX: CGFloat) -> Int {
        guard widths.indices.contains(dragged) else { return 0 }
        var best = dragged
        var bestDistance = CGFloat.infinity
        for to in widths.indices {
            let xs = positions(widths: widths, order: order(count: widths.count, moving: dragged, to: to), startX: startX)
            let distance = abs(xs[dragged] + widths[dragged] / 2 - centerX)
            if distance < bestDistance - 0.01 {
                bestDistance = distance
                best = to
            }
        }
        return best
    }

    /// The x range in which the dragged item's left edge may move: from the
    /// group's first slot to the group's end minus the item's width.
    public static func dragRange(widths: [CGFloat], dragged: Int, startX: CGFloat) -> ClosedRange<CGFloat> {
        guard widths.indices.contains(dragged) else { return startX...startX }
        let total = widths.reduce(0, +) + DockMetrics.gap * CGFloat(max(0, widths.count - 1))
        return startX...max(startX, startX + total - widths[dragged])
    }

    // MARK: configuration

    /// The configuration after the app at `from` of the Dock's app row
    /// (`apps`, as shown) moved to position `to`, or `nil` when nothing
    /// changes.
    ///
    /// The workspace's `apps` list holds only pinned apps, and the Dock
    /// shows the running apps that are not pinned after them in start
    /// order, which the configuration cannot store. So a moved app is
    /// pinned: the new `apps` list is the shown pinned apps and the moved
    /// app, in their new order. A moved app that was not pinned and lands
    /// among or after the other not-pinned apps becomes the last pinned
    /// app, the place nearest to where it was dropped. An entry that the
    /// Dock does not show (a hide rule, an instance without a rule, an app
    /// shown in another workspace only) keeps its place after the shown
    /// entry that came before it. A process without a bundle id cannot be
    /// pinned and does not move.
    public static func movingApp(from: Int, to: Int, apps: [DockAppEntry], workspaceId: String,
                                 in config: FreeDeskConfig) -> FreeDeskConfig? {
        guard apps.indices.contains(from), apps.indices.contains(to),
              let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }),
              let movedValue = DockConfigEdits.pinValue(for: apps[from]) else { return nil }
        let moved = apps[from]
        if from == to { return nil }
        let newOrder = order(count: apps.count, moving: from, to: to).map { apps[$0] }
        let shown: [String] = newOrder.compactMap { entry in
            guard entry.isPinned || entry.id == moved.id else { return nil }
            return entry.id == moved.id ? movedValue : DockConfigEdits.pinValue(for: entry)
        }
        let merged = merge(old: config.workspaces[w].apps, shownInNewOrder: shown) {
            $0.caseInsensitiveCompare($1) == .orderedSame
        }
        guard merged != config.workspaces[w].apps else { return nil }
        var c = config
        c.workspaces[w].apps = merged
        return c
    }

    /// The configuration after the widget tile at `from` of the shown
    /// widget tiles (`shown`, the workspace's `widgets` without the turned
    /// off ones) moved to `to`, or `nil` when nothing changes. A widget id
    /// that the Dock does not show keeps its place after the shown id that
    /// came before it.
    public static func movingWidget(from: Int, to: Int, shown: [String], workspaceId: String,
                                    in config: FreeDeskConfig) -> FreeDeskConfig? {
        guard shown.indices.contains(from), shown.indices.contains(to), from != to,
              let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return nil }
        let newShown = order(count: shown.count, moving: from, to: to).map { shown[$0] }
        let merged = merge(old: config.workspaces[w].widgets, shownInNewOrder: newShown, same: ==)
        guard merged != config.workspaces[w].widgets else { return nil }
        var c = config
        c.workspaces[w].widgets = merged
        return c
    }

    /// The configuration after the folder at `from` of the workspace's
    /// `folders` moved to `to` (every folder is shown, in list order).
    public static func movingFolder(from: Int, to: Int, workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig? {
        guard let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return nil }
        let folders = config.workspaces[w].folders
        guard folders.indices.contains(from), folders.indices.contains(to), from != to else { return nil }
        var c = config
        c.workspaces[w].folders = order(count: folders.count, moving: from, to: to).map { folders[$0] }
        return c
    }

    /// The configuration after the link at `from` of the workspace's
    /// `links` moved to `to` (every link is shown, in list order).
    public static func movingLink(from: Int, to: Int, workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig? {
        guard let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return nil }
        let links = config.workspaces[w].links
        guard links.indices.contains(from), links.indices.contains(to), from != to else { return nil }
        var c = config
        c.workspaces[w].links = order(count: links.count, moving: from, to: to).map { links[$0] }
        return c
    }

    /// Rebuilds a configuration list from its shown values in their new
    /// order. A value of `old` that is not shown stays directly after the
    /// shown value that came before it in `old` (at the start when no shown
    /// value came before it). A shown value that `old` does not contain is
    /// added at its new place.
    static func merge(old: [String], shownInNewOrder shown: [String], same: (String, String) -> Bool) -> [String] {
        var leading: [String] = []
        var following: [[String]] = Array(repeating: [], count: shown.count)
        var used = Array(repeating: false, count: shown.count)
        var anchor: Int?
        for value in old {
            // The first unused shown value equal to this one: duplicates in
            // the list pair up in order.
            if let i = shown.indices.first(where: { !used[$0] && same(shown[$0], value) }) {
                used[i] = true
                anchor = i
            } else if let a = anchor {
                following[a].append(value)
            } else {
                leading.append(value)
            }
        }
        var result = leading
        for (i, value) in shown.enumerated() {
            result.append(value)
            result += following[i]
        }
        return result
    }
}
