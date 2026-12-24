import Foundation
import FreeDeskCore

/// Remembers which groups of a list the person folded or opened
/// (`GroupFolding`), per widget, in FreeDesk's preferences. Mock and demo
/// mode use their own entry.
enum GroupFoldingStore {
    private static func prefix(_ widgetId: String) -> String { (RunMode.usesSyntheticData ? "demo." : "") + widgetId }
    private static func key(_ widgetId: String) -> String { prefix(widgetId) + ".groupFolding" }

    static func load(_ widgetId: String) -> GroupFolding {
        let defaults = UserDefaults.standard
        if let clicked = defaults.dictionary(forKey: key(widgetId)) as? [String: Bool] { return GroupFolding(clicked: clicked) }
        // The titles stored before the date groups had settings.
        return GroupFolding(foldedTitles: defaults.stringArray(forKey: prefix(widgetId) + ".collapsedGroups") ?? [])
    }

    /// Posted after a change, with the widget id as the object: the Dock
    /// panel and the notch page show the same folded groups.
    static let changed = Notification.Name("FreeDeskGroupFoldingChanged")

    /// Applies `change` to the stored state, never to a view's older copy.
    static func update(_ widgetId: String, notify: Bool = true, _ change: (inout GroupFolding) -> Void) {
        let old = load(widgetId)
        var folding = old
        change(&folding)
        guard folding != old else { return }
        UserDefaults.standard.set(folding.clicked, forKey: key(widgetId))
        if notify { NotificationCenter.default.post(name: changed, object: widgetId) }
    }

    /// Applies the default state of the groups, at the start and after a
    /// change in Settings. Without the notification: the views still have
    /// the old defaults, and the library's change follows with the new ones.
    static func applyDefaults(_ widgetId: String, _ settings: DateGroupSettings) {
        update(widgetId, notify: false) { $0.defaultsChanged(to: settings.collapsedKeys) }
    }
}

extension DateGroupSettings {
    /// `collapsed` as group keys (`ListPanel.Group.key`).
    var collapsedKeys: Set<String> { Set(collapsed.map(\.rawValue)) }
}
