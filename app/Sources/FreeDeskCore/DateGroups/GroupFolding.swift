import Foundation

/// Which groups of a list are folded: the default of each group
/// (`dateGroups.collapsed`), and the groups the person folded or opened by a
/// click on the heading. A click is remembered until the default of that
/// group changes to the same state; the group then follows its default.
public struct GroupFolding: Equatable, Sendable {
    /// Folded (true) or open (false), by group key (`ListPanel.Group.key`).
    public private(set) var clicked: [String: Bool]

    public init(clicked: [String: Bool] = [:]) { self.clicked = clicked }

    public func isFolded(_ key: String, defaults: Set<String>) -> Bool { clicked[key] ?? defaults.contains(key) }

    public mutating func toggle(_ key: String, defaults: Set<String>) {
        set(key, !isFolded(key, defaults: defaults), defaults: defaults)
    }

    /// Opens every group in `keys`.
    public mutating func open(_ keys: [String], defaults: Set<String>) {
        for k in keys { set(k, false, defaults: defaults) }
    }

    private mutating func set(_ key: String, _ folded: Bool, defaults: Set<String>) {
        clicked[key] = folded == defaults.contains(key) ? nil : folded
    }

    /// Forgets the clicks that are the same as the new defaults, so a later
    /// change of a default shows.
    public mutating func defaultsChanged(to defaults: Set<String>) {
        clicked = clicked.filter { $0.value != defaults.contains($0.key) }
    }

    /// The folded group titles that FreeDesk stored before the date groups
    /// had settings. A list with its own groups still has these titles; in a
    /// list that FreeDesk groups, "This week" and "Later" no longer exist.
    public init(foldedTitles: [String]) {
        let ids = ["Overdue": "overdue", "Today": "today", "Tomorrow": "tomorrow", "No date": "no-date",
                   "Waiting": "waiting", "Deferred": "deferred", "Done": "done"]
        var c: [String: Bool] = [:]
        for t in foldedTitles {
            c[ListPanel.Group.fileKey(t)] = true
            if let id = ids[t] { c[id] = true }
        }
        clicked = c
    }
}
