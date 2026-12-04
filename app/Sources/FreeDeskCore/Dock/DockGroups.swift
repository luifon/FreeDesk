import Foundation

/// Rules of app groups: ids and names of new groups, the smallest group,
/// the badge of a group tile, renaming and ungrouping.
public enum DockGroups {
    /// The first free id `group-<n>` in the workspace.
    public static func newGroupId(in workspace: Workspace) -> String {
        let taken = Set(workspace.groups.map(\.id))
        var n = 1
        while taken.contains("group-\(n)") { n += 1 }
        return "group-\(n)"
    }

    /// The name of a new group: "Group <n>" for the id `group-<n>`.
    public static func defaultName(id: String) -> String {
        if id.hasPrefix("group-"), let n = Int(id.dropFirst("group-".count)) { return "Group \(n)" }
        return "Group"
    }

    /// A group with fewer than `AppGroup.minimumApps` apps becomes its one
    /// app; any other item is returned unchanged. (A group with no app is
    /// returned unchanged; callers remove it.)
    public static func normalized(_ item: DockItem) -> DockItem {
        guard case .group(let g) = item else { return item }
        return normalized(g)
    }

    public static func normalized(_ g: AppGroup) -> DockItem {
        g.apps.count == 1 ? .app(g.apps[0]) : .group(g)
    }

    /// The badge of a group tile from its apps' badges. Numbers add up; a
    /// badge that is not a number (for example "!" or "•") shows only when
    /// no app has a number. No badge: `nil`.
    public static func badgeTotal(_ badges: [String?]) -> String? {
        var total = 0
        var counted = false
        var other: String?
        for b in badges {
            guard let text = b?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { continue }
            if let n = Int(text), n >= 0 {
                total += n
                counted = true
            } else if other == nil {
                other = text
            }
        }
        if counted, total > 0 { return String(total) }
        return other
    }

    /// The configuration with the group renamed, or `nil` when the name is
    /// empty or the group does not exist. Spaces at the ends are removed.
    public static func renaming(groupId: String, to name: String, workspaceId: String,
                                in config: FreeDeskConfig) -> FreeDeskConfig? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }),
              let i = config.workspaces[w].items.firstIndex(where: { $0.group?.id == groupId }),
              case .group(var g) = config.workspaces[w].items[i], g.name != trimmed else { return nil }
        g.name = trimmed
        var c = config
        c.workspaces[w].items[i] = .group(g)
        return c
    }

    /// The configuration with the group replaced by its apps, in group
    /// order, at the group's place.
    public static func ungrouping(groupId: String, workspaceId: String, in config: FreeDeskConfig) -> FreeDeskConfig? {
        guard let w = config.workspaces.firstIndex(where: { $0.id == workspaceId }),
              let i = config.workspaces[w].items.firstIndex(where: { $0.group?.id == groupId }),
              case .group(let g) = config.workspaces[w].items[i] else { return nil }
        var c = config
        c.workspaces[w].items.replaceSubrange(i...i, with: g.apps.map { .app($0) })
        return c
    }

}

// MARK: - Workspace edits (Settings)

extension Workspace {
    /// Puts `app` into a new group with `target`, at the target's place.
    /// `target` must be an app of the list (not in a group); `app` leaves
    /// its old place. Returns false when nothing changed.
    @discardableResult
    public mutating func group(_ app: AppRef, with target: AppRef) -> Bool {
        guard !app.same(target), let t = items.firstIndex(where: { $0.appRef?.same(target) == true }) else { return false }
        let id = DockGroups.newGroupId(in: self)
        items[t] = .group(AppGroup(id: id, name: DockGroups.defaultName(id: id), apps: [target, app]))
        removeApp(app, keepingGroup: id)
        return true
    }

    /// Adds `app` at the end of a group; `app` leaves its old place.
    @discardableResult
    public mutating func add(_ app: AppRef, toGroup groupId: String) -> Bool {
        guard let g = items.firstIndex(where: { $0.group?.id == groupId }), case .group(var group) = items[g],
              !group.apps.contains(where: { $0.same(app) }) else { return false }
        group.apps.append(app)
        items[g] = .group(group)
        removeApp(app, keepingGroup: groupId)
        return true
    }

    /// Takes an app out of its group and puts it directly after the group.
    /// A group left with one app becomes that app.
    @discardableResult
    public mutating func takeOutOfGroup(_ app: AppRef) -> Bool {
        guard let loc = location(of: app), loc.groupId != nil, case .group(var g) = items[loc.index] else { return false }
        g.apps.removeAll { $0.same(app) }
        items[loc.index] = DockGroups.normalized(g)
        items.insert(.app(app), at: loc.index + 1)
        return true
    }

    /// Removes the app everywhere except from the group `groupId`.
    private mutating func removeApp(_ app: AppRef, keepingGroup groupId: String) {
        items.removeAll { $0.appRef?.same(app) == true }
        for i in items.indices.reversed() {
            guard var g = items[i].group, g.id != groupId, g.apps.contains(where: { $0.same(app) }) else { continue }
            g.apps.removeAll { $0.same(app) }
            if g.apps.isEmpty { items.remove(at: i) } else { items[i] = DockGroups.normalized(g) }
        }
    }
}
