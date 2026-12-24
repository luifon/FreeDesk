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

    static func save(_ folding: GroupFolding, _ widgetId: String) {
        UserDefaults.standard.set(folding.clicked, forKey: key(widgetId))
    }

    /// The default state of the groups changed in Settings.
    static func defaultsChanged(_ widgetId: String, to settings: DateGroupSettings) {
        var folding = load(widgetId)
        folding.defaultsChanged(to: settings.collapsedKeys)
        save(folding, widgetId)
    }
}

extension DateGroupSettings {
    /// `collapsed` as group keys (`ListPanel.Group.key`).
    var collapsedKeys: Set<String> { Set(collapsed.map(\.rawValue)) }
}
