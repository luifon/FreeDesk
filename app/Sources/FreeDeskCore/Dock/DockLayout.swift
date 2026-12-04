import CoreGraphics
import Foundation

/// Sizes of the Dock, from the approved mock (`freedesk-template.html`).
public enum DockMetrics {
    /// Height of the Dock bar, border included.
    public static let height: CGFloat = 62
    /// Distance from the bottom edge of the display.
    public static let bottomMargin: CGFloat = 6
    /// The Dock is at most the display width minus this value.
    public static let sideMargin: CGFloat = 8
    public static let horizontalPadding: CGFloat = 7
    public static let gap: CGFloat = 5
    public static let itemSize: CGFloat = 46
    public static let separatorWidth: CGFloat = 1
    /// Space on each side of a separator, added to the gap.
    public static let separatorMargin: CGFloat = 2
    public static let cornerRadius: CGFloat = 12
    public static let borderWidth: CGFloat = 1
    /// Width of the fade at an edge where items are scrolled out of view.
    public static let fadeWidth: CGFloat = 40
}

/// One element of the Dock row, with its width.
public enum DockSlot: Equatable, Sendable {
    case item(id: String, width: CGFloat)
    case separator
}

public enum DockLayout {
    /// The x position of every slot inside the row and the row's total
    /// width (padding and border included).
    public static func positions(_ slots: [DockSlot]) -> (xs: [CGFloat], width: CGFloat) {
        var x = DockMetrics.borderWidth + DockMetrics.horizontalPadding
        var xs: [CGFloat] = []
        for (i, slot) in slots.enumerated() {
            if i > 0 { x += DockMetrics.gap }
            switch slot {
            case .item(_, let w):
                xs.append(x)
                x += w
            case .separator:
                x += DockMetrics.separatorMargin
                xs.append(x)
                x += DockMetrics.separatorWidth + DockMetrics.separatorMargin
            }
        }
        return (xs, x + DockMetrics.horizontalPadding + DockMetrics.borderWidth)
    }

    /// The row's slots: apps, a separator, folders and links, a separator,
    /// widget tiles; separators only between non-empty groups.
    public static func slots(groups: [[(id: String, width: CGFloat)]]) -> [DockSlot] {
        var slots: [DockSlot] = []
        for group in groups where !group.isEmpty {
            if !slots.isEmpty { slots.append(.separator) }
            slots += group.map { .item(id: $0.id, width: $0.width) }
        }
        return slots
    }

    /// The Dock window's frame on a display (AppKit coordinates, origin at
    /// the bottom-left): centered, at most the display width minus the side
    /// margins, at the bottom margin.
    public static func windowFrame(contentWidth: CGFloat, screen: CGRect) -> CGRect {
        let maxWidth = screen.width - 2 * DockMetrics.sideMargin
        let width = min(contentWidth, maxWidth).rounded()
        return CGRect(x: (screen.midX - width / 2).rounded(), y: screen.minY + DockMetrics.bottomMargin,
                      width: width, height: DockMetrics.height)
    }
}

/// Sideways scrolling of a Dock that is wider than its display.
public enum DockScroll {
    /// Points per line for a mouse wheel that reports lines instead of points.
    public static let lineHeight: CGFloat = 12

    /// The new scroll offset (0 is the left end) after one scroll event.
    ///
    /// The larger of the two deltas decides: a sideways two-finger swipe
    /// uses its horizontal delta; a vertical mouse wheel or a vertical swipe
    /// scrolls sideways. A positive delta (wheel up, or a swipe to the right)
    /// moves toward the left end, as in a horizontal `NSScrollView`.
    public static func offset(current: CGFloat, contentWidth: CGFloat, viewWidth: CGFloat,
                              deltaX: CGFloat, deltaY: CGFloat, precise: Bool) -> CGFloat {
        let maxOffset = max(0, contentWidth - viewWidth)
        guard maxOffset > 0 else { return 0 }
        var delta = abs(deltaX) >= abs(deltaY) ? deltaX : deltaY
        if !precise { delta *= lineHeight }
        return min(maxOffset, max(0, current - delta))
    }

    /// Which edges show a fade: an edge fades while items are hidden past it.
    public static func fadedEdges(offset: CGFloat, contentWidth: CGFloat, viewWidth: CGFloat)
        -> (left: Bool, right: Bool) {
        guard contentWidth > viewWidth + 1 else { return (false, false) }
        return (offset > 2, offset < contentWidth - viewWidth - 2)
    }

    /// The offset at rest. The rest positions are the start of the row, its
    /// end, and one `horizontalPadding` before the left edge of each item
    /// (`itemMinXs`: the items' left edges inside the row, separators
    /// excluded).
    ///
    /// `previous` is the offset of the last rest. After a scroll toward the
    /// end (`current > previous`) the offset moves on to the first rest
    /// position at or after `current`; after a scroll toward the start, to
    /// the last one at or before it. So every scroll step that moves the row
    /// reaches at least the next rest position, and the row's end is one of
    /// them: repeated small steps reach every item. Without movement (a
    /// relayout) the offset goes to the nearest rest position.
    public static func restingOffset(current: CGFloat, previous: CGFloat, itemMinXs: [CGFloat],
                                     contentWidth: CGFloat, viewWidth: CGFloat) -> CGFloat {
        let maxOffset = max(0, contentWidth - viewWidth)
        guard maxOffset > 0 else { return 0 }
        var candidates: [CGFloat] = [0, maxOffset]
        // The first item's position (1 point: the border) is the row start.
        for x in itemMinXs {
            let c = x - DockMetrics.horizontalPadding
            if c > DockMetrics.borderWidth + 0.5, c < maxOffset { candidates.append(c) }
        }
        candidates.sort()
        let clamped = min(maxOffset, max(0, current))
        let tolerance: CGFloat = 0.5
        if clamped > previous + tolerance {
            return candidates.first { $0 >= clamped - tolerance } ?? maxOffset
        }
        if clamped < previous - tolerance {
            return candidates.last { $0 <= clamped + tolerance } ?? 0
        }
        return candidates.min { abs($0 - clamped) < abs($1 - clamped) } ?? clamped
    }

    /// For each item (x range inside the row), whether it is hidden at rest
    /// because a part of it is outside the visible area
    /// `offset ..< offset + viewWidth`. The Dock never shows an item cut at
    /// an edge; the fade on that edge shows that more items are there.
    public static func cutItems(_ items: [(minX: CGFloat, maxX: CGFloat)], offset: CGFloat,
                                viewWidth: CGFloat) -> [Bool] {
        let tolerance: CGFloat = 0.5
        return items.map { $0.minX < offset - tolerance || $0.maxX > offset + viewWidth + tolerance }
    }

    /// The offset that shows `item` (x range inside the row) completely, or
    /// the current offset when it is already visible.
    public static func reveal(itemMinX: CGFloat, itemMaxX: CGFloat, current: CGFloat, viewWidth: CGFloat,
                              contentWidth: CGFloat) -> CGFloat {
        let maxOffset = max(0, contentWidth - viewWidth)
        let margin = DockMetrics.fadeWidth
        if itemMinX - margin < current { return max(0, itemMinX - margin) }
        if itemMaxX + margin > current + viewWidth { return min(maxOffset, itemMaxX + margin - viewWidth) }
        return current
    }
}

/// A display as the Dock sees it.
public struct DockDisplay: Equatable, Sendable {
    public var id: UInt32
    /// `uuid:<UUID>`, the value `dock.display` uses.
    public var uuidValue: String
    public var isBuiltIn: Bool
    /// The display with the menu bar.
    public var isMain: Bool

    public init(id: UInt32, uuidValue: String, isBuiltIn: Bool, isMain: Bool) {
        self.id = id
        self.uuidValue = uuidValue
        self.isBuiltIn = isBuiltIn
        self.isMain = isMain
    }
}

public enum DockDisplayChooser {
    /// The displays that show a Dock. With `one`, the configured display; if
    /// it is not connected, the built-in display, then the main display.
    public static func choose(settings: DockSettings, displays: [DockDisplay]) -> [DockDisplay] {
        guard !displays.isEmpty else { return [] }
        if settings.displays == .every { return displays }
        let wanted: DockDisplay?
        switch settings.display {
        case "built-in": wanted = displays.first(where: \.isBuiltIn)
        case "main": wanted = displays.first(where: \.isMain)
        default: wanted = displays.first { $0.uuidValue.caseInsensitiveCompare(settings.display) == .orderedSame }
        }
        if let wanted { return [wanted] }
        return [displays.first(where: \.isBuiltIn) ?? displays.first(where: \.isMain) ?? displays[0]]
    }
}
