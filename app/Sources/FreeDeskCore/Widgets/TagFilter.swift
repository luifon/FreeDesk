import CoreGraphics
import Foundation

// The filter badges above a `list` panel with `tagFilter`: "All", then one
// badge per tag with its number of listed items. A selection is a set of
// tags; the empty set is "All".

extension ListPanel {
    /// One badge of the filter bar.
    public struct FilterBadge: Equatable, Sendable, Identifiable {
        /// The tag the badge selects; `nil` for "All".
        public var tag: String?
        /// The number of listed items with the tag, whatever is selected.
        public var count: Int
        public var isSelected: Bool

        public init(tag: String?, count: Int, isSelected: Bool) {
            self.tag = tag
            self.count = count
            self.isSelected = isSelected
        }

        public static let allLabel = "All"
        /// "All", or "Garden (3)".
        public var label: String { tag.map { "\($0) (\(count))" } ?? Self.allLabel }
        /// Stable while the count and the selection change.
        public var id: String { tag.map { "tag:\($0)" } ?? "all" }
    }

    /// Every tag the panel knows: the file's list (`allTags`) in its order,
    /// then the tags of items that are not in that list, in the order of
    /// their first item.
    public var knownTags: [String] {
        var seen = Set<String>()
        return (allTags + tags).filter { seen.insert($0).inserted }
    }

    /// The badges to show; none without `tagFilter` or without a tag. A
    /// selected tag that is no longer in the file keeps its badge, so the
    /// person can see and clear what the list is filtered by.
    public func filterBadges(selected: Set<String>) -> [FilterBadge] {
        guard tagFilter else { return [] }
        var names = knownTags
        names += selected.subtracting(names).sorted()
        guard !names.isEmpty else { return [] }
        let items = allItems
        let counts = Dictionary(items.compactMap { $0.tag.map { ($0, 1) } }, uniquingKeysWith: +)
        return [FilterBadge(tag: nil, count: items.count, isSelected: selected.isEmpty)]
            + names.map { FilterBadge(tag: $0, count: counts[$0] ?? 0, isSelected: selected.contains($0)) }
    }

    /// The panel with only the items of the selected tags; groups without
    /// such an item are left out. Every item when nothing is selected or
    /// the panel has no `tagFilter`.
    public func filtered(byTags selected: Set<String>) -> ListPanel {
        guard tagFilter, !selected.isEmpty else { return self }
        var p = self
        p.groups = groups.compactMap { g in
            let items = g.items.filter { $0.tag.map(selected.contains) ?? false }
            return items.isEmpty ? nil : Group(id: g.id, title: g.title, detail: g.detail, items: items)
        }
        return p
    }

    /// The text above the items: `empty` when the panel has no item at all;
    /// else the selected tags that have no item; `nil` when there is nothing
    /// to say. Called on the panel before it is filtered.
    public func emptyMessage(selected: Set<String>) -> String? {
        if allItems.isEmpty { return empty ?? "Nothing listed" }
        let without = filterBadges(selected: selected).filter { $0.isSelected && $0.count == 0 }.compactMap(\.tag)
        return without.isEmpty ? nil : "Nothing in \(without.joined(separator: ", "))"
    }

    /// The selection after a click on a badge. "All" (`nil`) clears it. A
    /// selected tag is removed; without another one that is "All" again. A
    /// tag that is not selected is added; from "All" it is then the only one.
    public static func toggledFilter(_ selected: Set<String>, clicked: String?) -> Set<String> {
        guard let clicked else { return [] }
        return selected.symmetricDifference([clicked])
    }
}

/// Places the filter badges in rows. A badge never gets narrower than its
/// size; when the rest of a row is too small, it starts the next row.
public enum FilterBadgeLayout {
    /// The rectangles (y grows downward) of badges of `sizes`, which are at
    /// most `width` wide. The first row starts at `firstX`, after the panel's
    /// buttons.
    public static func place(_ sizes: [CGSize], firstX: CGFloat, width: CGFloat, gap: CGFloat, rowGap: CGFloat,
                             firstRowHeight: CGFloat) -> [CGRect] {
        var out: [CGRect] = []
        // The buttons are `firstRowHeight` high.
        var x = firstX, y: CGFloat = 0, rowHeight = firstX > 0 ? firstRowHeight : 0
        for s in sizes {
            if x > 0, x + s.width > width {
                y += rowHeight + rowGap
                x = 0
                rowHeight = 0
            }
            out.append(CGRect(origin: CGPoint(x: x, y: y), size: s))
            x += s.width + gap
            rowHeight = max(rowHeight, s.height)
        }
        return out
    }

    /// The height the badges get in a panel of height `panel`: all rows, but
    /// at most what leaves `list` for the list (the rows then scroll), and at
    /// least one row.
    public static func visibleHeight(allRows: CGFloat, oneRow: CGFloat, panel: CGFloat, list: CGFloat) -> CGFloat {
        min(allRows, max(oneRow, panel - list))
    }
}
