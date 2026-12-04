import Foundation

/// "Dismiss until changed": the items a person dismissed, per widget, with the
/// time of the dismissal.
///
/// An item stays hidden while its `changedAt` is not later than its
/// dismissal. When the producer reports a later `changedAt`, the item shows
/// again and its dismissal is forgotten. An item without `changedAt` stays
/// hidden while it is listed.
///
/// FreeDesk keeps the value in `widget-dismissals.json` (`FreeDeskPaths`),
/// written only by FreeDesk.
public struct WidgetDismissals: Equatable, Sendable {
    /// widget id → item id → time of the dismissal.
    public private(set) var entries: [String: [String: Date]]

    /// A dismissal older than this is removed when its item is no longer
    /// listed, so the file does not grow without limit.
    public static let retention: TimeInterval = 30 * 24 * 3600

    public init(entries: [String: [String: Date]] = [:]) {
        self.entries = entries
    }

    public mutating func dismiss(widget: String, item: String, at time: Date) {
        entries[widget, default: [:]][item] = time
    }

    /// Forgets a dismissal (its action failed, so the item shows again).
    public mutating func undo(widget: String, item: String) {
        entries[widget]?[item] = nil
        if entries[widget]?.isEmpty == true { entries[widget] = nil }
    }

    public func dismissedAt(widget: String, item: String) -> Date? {
        entries[widget]?[item]
    }

    /// True when the item must be hidden.
    public func hides(widget: String, item: String, changedAt: Date?) -> Bool {
        guard let at = dismissedAt(widget: widget, item: item) else { return false }
        guard let changedAt else { return true }
        return changedAt <= at
    }

    /// The items of `panel` that are not hidden, in their groups. Groups keep
    /// their place even when every item is hidden (the panel then shows
    /// `empty`).
    public func visible(_ panel: ListPanel, widget: String) -> ListPanel {
        var out = panel
        out.groups = panel.groups.map { g in
            var g = g
            g.items = g.items.filter { !hides(widget: widget, item: $0.id, changedAt: $0.changedAt) }
            return g
        }
        return out
    }

    /// Removes the dismissals that no longer hide anything: an item that
    /// changed after its dismissal, and an item that is no longer listed and
    /// was dismissed more than `retention` ago. Returns true when something
    /// was removed.
    @discardableResult
    public mutating func prune(widget: String, listed panel: ListPanel, now: Date) -> Bool {
        guard var mine = entries[widget], !mine.isEmpty else { return false }
        let items = Dictionary(panel.allItems.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let before = mine.count
        mine = mine.filter { id, at in
            if let item = items[id] {
                if let changed = item.changedAt, changed > at { return false }
                return true
            }
            return now.timeIntervalSince(at) <= Self.retention
        }
        guard mine.count != before else { return false }
        entries[widget] = mine.isEmpty ? nil : mine
        return true
    }

    // MARK: File

    public static let fileName = "widget-dismissals.json"

    /// `{"<widget>": {"<item>": "<ISO 8601 time>"}}`. An unreadable file is
    /// read as empty: the worst outcome is that dismissed items show again.
    public static func decode(_ data: Data) -> WidgetDismissals {
        guard let (value, _) = try? JSONParser.parse(data), case .object(let widgets) = value else { return .init() }
        var entries: [String: [String: Date]] = [:]
        for w in widgets.members {
            guard case .object(let items) = w.value else { continue }
            for i in items.members {
                if case .string(let s) = i.value, let d = WidgetDate.parse(s) { entries[w.key, default: [:]][i.key] = d }
            }
        }
        return WidgetDismissals(entries: entries)
    }

    public func encoded() -> Data {
        var root = JSONObject()
        for widget in entries.keys.sorted() {
            var items = JSONObject()
            for (item, at) in entries[widget]!.sorted(by: { $0.key < $1.key }) {
                items[item] = .string(WidgetDate.string(at, timeZone: TimeZone(identifier: "UTC")!))
            }
            root[widget] = .object(items)
        }
        return Data(JSONPrinter.print(.object(root)).utf8)
    }
}
