import CoreGraphics
import Foundation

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

    /// The share of a target item's width, around its center, in which a
    /// dragged app's center drops the app onto the item (a new group, or
    /// into the group) instead of next to it.
    public static let ontoZone: CGFloat = 0.5

    /// The item (index into `widths`) onto which the dragged item drops, or
    /// `nil` when it lands between items. `target` is the position at
    /// which the dragged item is shown now; the other items are at the
    /// places of that order. `candidates` are the items that accept a drop
    /// (apps and groups, when an app is dragged).
    public static func ontoTarget(widths: [CGFloat], dragged: Int, target: Int, centerX: CGFloat, startX: CGFloat,
                                  candidates: Set<Int>) -> Int? {
        guard widths.indices.contains(dragged) else { return nil }
        let xs = positions(widths: widths, order: order(count: widths.count, moving: dragged, to: target), startX: startX)
        for i in widths.indices where i != dragged && candidates.contains(i) {
            let center = xs[i] + widths[i] / 2
            if abs(centerX - center) <= widths[i] * ontoZone / 2 { return i }
        }
        return nil
    }

    /// One pointer move of a drag: the position at which the dragged item
    /// is shown, and the item it drops onto (if any).
    ///
    /// `target` is the current position. A dragged app over the middle zone
    /// of a candidate (an app or a group) drops onto it and the position
    /// stays. Otherwise the position moves toward `targetIndex`, one item at
    /// a time; a candidate moves aside only after the dragged item's center
    /// has passed the candidate's middle zone, so the pointer always reaches
    /// that zone first. Other items move aside at the usual point.
    public static func dragStep(widths: [CGFloat], dragged: Int, target: Int, centerX: CGFloat, startX: CGFloat,
                                candidates: Set<Int>) -> (target: Int, onto: Int?) {
        guard widths.indices.contains(dragged) else { return (target, nil) }
        if let onto = ontoTarget(widths: widths, dragged: dragged, target: target, centerX: centerX, startX: startX,
                                 candidates: candidates) {
            return (target, onto)
        }
        let wanted = targetIndex(widths: widths, dragged: dragged, centerX: centerX, startX: startX)
        var current = target
        while current != wanted {
            let step = wanted > current ? 1 : -1
            let ord = order(count: widths.count, moving: dragged, to: current)
            let xs = positions(widths: widths, order: ord, startX: startX)
            // The item that moves aside: the neighbor in the direction of travel.
            let neighbor = ord[current + step]
            if candidates.contains(neighbor) {
                let center = xs[neighbor] + widths[neighbor] / 2
                let edge = center + CGFloat(step) * widths[neighbor] * ontoZone / 2
                if (step > 0 && centerX <= edge) || (step < 0 && centerX >= edge) { break }
            }
            current += step
        }
        return (current, nil)
    }

    // MARK: configuration

    /// Where a dragged app or item comes from.
    public enum Source: Equatable, Sendable {
        /// The row item at this index of `DockContent.items`.
        case row(Int)
        /// An app of a group (dragged from the group's panel).
        case member(groupId: String, app: AppRef)
    }

    /// Where it is dropped.
    public enum Destination: Equatable, Sendable {
        /// At this position of the row. For a `row` source, the position
        /// after the item is taken out (`order(count:moving:to:)`); for a
        /// `member` source, the index in the row at which it is inserted.
        case position(Int)
        /// Onto the row item at this index: onto an app, a new group with
        /// both apps takes the app's place; onto a group, the app joins it
        /// at the end.
        case onto(Int)
        /// Into a group at this position of its shown apps (`nil`: at the
        /// end).
        case group(id: String, at: Int?)
    }

    /// The configuration after a drag in the Dock or in a group's panel, or
    /// `nil` when nothing changes or the drop is not allowed.
    ///
    /// The row (`row`, as shown) is turned into the list of configuration
    /// items it shows; the drop changes that list; then items of the
    /// workspace that the row does not show (a hidden app, a turned off
    /// widget, an instance without a rule) are put back after the shown
    /// item that came before them (`merge`). A running app that the
    /// workspace does not keep is kept from the moment it is dragged: it
    /// is added at the place where it is dropped. A process without a
    /// bundle id cannot be kept and does not move. Only apps go into
    /// groups. A group left with one app becomes that app, at the group's
    /// place.
    public static func dropping(_ source: Source, at destination: Destination, row: [DockRowItem],
                                workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig? {
        guard let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }) else { return nil }
        let workspace = config.workspaces[w]
        let shownBefore = configItems(row: row, workspace: workspace)
        var slots: [DockItem?] = shownBefore
        // For each slot of a running app that the workspace does not keep,
        // the item that keeps it; moved along with `slots`.
        var unkept: [DockItem?] = zip(row, shownBefore).map { item, shown in
            guard shown == nil, case .app(let e) = item else { return nil }
            return DockConfigEdits.appRef(for: e).map(DockItem.app)
        }
        let moved: DockItem
        switch source {
        case .row(let i):
            guard row.indices.contains(i) else { return nil }
            guard let item = shownBefore[i] ?? row[i].app.flatMap(DockConfigEdits.appRef).map(DockItem.app) else { return nil }
            moved = item
        case .member(let groupId, let app):
            guard let g = slots.firstIndex(where: { $0?.group?.id == groupId }), case .group(var group)? = slots[g],
                  group.apps.contains(where: { $0.same(app) }) else { return nil }
            moved = .app(app)
            group.apps.removeAll { $0.same(app) }
            slots[g] = .group(group)
        }

        switch destination {
        case .position(let p):
            if case .row(let i) = source {
                guard p != i, row.indices.contains(p) else { return nil }
                let item = slots.remove(at: i)
                unkept.remove(at: i)
                slots.insert(item == nil ? moved : item, at: min(max(0, p), slots.count))
                unkept.insert(nil, at: min(max(0, p), unkept.count))
            } else {
                slots.insert(moved, at: min(max(0, p), slots.count))
                unkept.insert(nil, at: min(max(0, p), unkept.count))
            }
        case .onto(let t):
            guard row.indices.contains(t), case .app(let movedRef) = moved else { return nil }
            if case .row(let i) = source, i == t { return nil }
            switch row[t] {
            case .group(let entry):
                guard case .group(var group)? = slots[t] ?? .group(entry.group) else { return nil }
                group.apps.append(movedRef)
                slots[t] = .group(group)
            case .app(let entry):
                guard let targetRef = (slots[t]?.appRef) ?? DockConfigEdits.appRef(for: entry) else { return nil }
                let id = DockGroups.newGroupId(in: workspace)
                slots[t] = .group(AppGroup(id: id, name: DockGroups.defaultName(id: id), apps: [targetRef, movedRef]))
            default:
                return nil
            }
            if case .row(let i) = source { slots.remove(at: i); unkept.remove(at: i) }
        case .group(let groupId, let at):
            guard case .app(let movedRef) = moved,
                  let g = slots.firstIndex(where: { $0?.group?.id == groupId }), case .group(var group)? = slots[g],
                  case .group(let entry) = row[g] else { return nil }
            if case .member(let from, _) = source, from == groupId {
                // A move inside one group: the position counts the shown
                // apps without the moved one.
                let shown = entry.members.compactMap(DockConfigEdits.appRef).filter { !$0.same(movedRef) }
                var newShown = shown
                newShown.insert(movedRef, at: min(max(0, at ?? shown.count), shown.count))
                let merged = merge(old: group.apps + [movedRef], shownBefore: shown + [movedRef], shownAfter: newShown,
                                   same: { $0.same($1) })
                group.apps = merged
            } else {
                let shown = entry.members.compactMap(DockConfigEdits.appRef)
                if let at, shown.indices.contains(at), let before = group.apps.firstIndex(where: { $0.same(shown[at]) }) {
                    group.apps.insert(movedRef, at: before)
                } else {
                    group.apps.append(movedRef)
                }
            }
            slots[g] = .group(group)
            if case .row(let i) = source { slots.remove(at: i); unkept.remove(at: i) }
        }

        keepRunningInPlace(&slots, unkept: unkept)
        let shownAfter = slots.compactMap { $0 }.map(DockGroups.normalized)
        let merged = merge(old: workspace.items, shownBefore: shownBefore.compactMap { $0 }, shownAfter: shownAfter,
                           same: { $0.same($1) })
        guard merged != workspace.items else { return nil }
        var c = config
        c.workspaces[w].items = merged
        return c
    }

    /// Running apps that the workspace does not keep are shown after its
    /// last app or group (`DockModel.build`). When `slots` puts them
    /// elsewhere (an item was dropped among them), the Dock would show
    /// them at another place after the save. Such apps are kept at their
    /// place, the leftmost first, until the remaining ones follow the
    /// last app or group directly.
    static func keepRunningInPlace(_ slots: inout [DockItem?], unkept: [DockItem?]) {
        while true {
            let lastKept = slots.lastIndex { $0?.appRef != nil || $0?.group != nil }
            let start = lastKept.map { $0 + 1 } ?? 0
            let open = slots.indices.filter { slots[$0] == nil && unkept[$0] != nil }
            if open == Array(start..<(start + open.count)) { return }
            slots[open[0]] = unkept[open[0]]
        }
    }

    /// The configuration item that each row item shows; `nil` for a
    /// running app that the workspace does not keep. A group is taken
    /// from the configuration, so its hidden apps stay in it.
    static func configItems(row: [DockRowItem], workspace: Workspace) -> [DockItem?] {
        row.map { item in
            switch item {
            case .app(let a):
                guard a.isPinned, let ref = DockConfigEdits.appRef(for: a) else { return nil }
                // The configuration's own value, which may differ in case.
                return workspace.items.first { $0.appRef?.same(ref) == true } ?? .app(ref)
            case .group(let g):
                return workspace.items.first { $0.group?.id == g.group.id } ?? .group(g.group)
            case .widget(let id):
                return .widget(id)
            case .folder(let f):
                if workspace.items.indices.contains(f.index), case .folder(let e) = workspace.items[f.index], e.path == f.path {
                    return .folder(e)
                }
                return .folder(FolderEntry(path: f.path, label: f.label))
            case .link(let l):
                if workspace.items.indices.contains(l.index), case .link(let e) = workspace.items[l.index], e.url == l.url {
                    return .link(e)
                }
                return .link(LinkEntry(url: l.url, label: l.label))
            }
        }
    }

    /// Rebuilds a configuration list after a change to its shown values.
    ///
    /// `shownBefore` are the values that were shown, `shownAfter` the shown
    /// values after the change. A value of `old` that is in `shownAfter`
    /// takes that value and place; a value that was shown and is not in
    /// `shownAfter` is removed; a value that was not shown stays directly
    /// after the shown value that came before it in `old` (at the start
    /// when no shown value came before it). Values are matched in order,
    /// so repeated values pair up.
    static func merge<T>(old: [T], shownBefore: [T], shownAfter: [T], same: (T, T) -> Bool) -> [T] {
        var leading: [T] = []
        var following: [[T]] = Array(repeating: [], count: shownAfter.count)
        var usedAfter = Array(repeating: false, count: shownAfter.count)
        var usedBefore = Array(repeating: false, count: shownBefore.count)
        var anchor: Int?
        for value in old {
            if let i = shownAfter.indices.first(where: { !usedAfter[$0] && same(shownAfter[$0], value) }) {
                usedAfter[i] = true
                if let b = shownBefore.indices.first(where: { !usedBefore[$0] && same(shownBefore[$0], value) }) { usedBefore[b] = true }
                anchor = i
            } else if let b = shownBefore.indices.first(where: { !usedBefore[$0] && same(shownBefore[$0], value) }) {
                usedBefore[b] = true
            } else if let a = anchor {
                following[a].append(value)
            } else {
                leading.append(value)
            }
        }
        var result = leading
        for (i, value) in shownAfter.enumerated() {
            result.append(value)
            result += following[i]
        }
        return result
    }
}
