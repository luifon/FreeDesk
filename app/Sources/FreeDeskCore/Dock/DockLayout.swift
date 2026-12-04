import CoreGraphics
import Foundation

/// Sizes of the Dock.
///
/// The height and the bottom distance are those of the macOS Dock with
/// `tilesize` 62 (the operator's setting before FreeDesk), measured on
/// macOS 27.2 on 2026-12-04 from screenshots of the built-in display
/// (`CGWindowListCopyWindowInfo` gives only the Dock's full-screen window,
/// not the bar): the bar is 82 points high (y 895 to 977 on a 982-point
/// display) and its corner radius is about 18 points. App icons are 62
/// points, as in that Dock, and widget tiles have the same height. Unlike
/// the macOS Dock (5 points above the edge), FreeDesk's Dock sits on the
/// display's bottom edge, with square bottom corners, so no wallpaper shows
/// below it.
public enum DockMetrics {
    /// Height of the Dock bar, border included.
    public static let height: CGFloat = 82
    /// Distance from the bottom edge of the display: none.
    public static let bottomMargin: CGFloat = 0
    /// The Dock is at most the display width minus this value.
    public static let sideMargin: CGFloat = 8
    /// Space between the bar's inner edge and the first or last item; with
    /// the 18-point corner radius, a widget tile's corner stays inside the
    /// bar's rounded corner.
    public static let horizontalPadding: CGFloat = 10
    public static let gap: CGFloat = 5
    /// Height of a widget tile: the app icon size.
    public static let itemSize: CGFloat = 62
    /// Height of an app, folder or link item: the bar's inner height, so
    /// the icon is as large as the bar allows (as in the macOS Dock).
    public static let appItemHeight: CGFloat = height - 2 * borderWidth
    /// Width of an app, folder or link item.
    public static let appItemWidth: CGFloat = 62
    /// Side of the icon image (the macOS Dock's `tilesize`).
    public static let appIconSize: CGFloat = 62
    /// Distance from the bar's inner top edge to the top of an icon or a
    /// widget tile; the running dot is below the icon.
    public static let itemTop: CGFloat = ((appItemHeight - itemSize) / 2).rounded(.down)
    /// Height of the line between groups.
    public static let separatorHeight: CGFloat = 52
    public static let separatorWidth: CGFloat = 1
    /// Space on each side of a separator, added to the gap.
    public static let separatorMargin: CGFloat = 2
    /// Side of the app group tile's background square, and of the four
    /// app icons in it (2 × 2) with the space around and between them.
    public static let groupTileInset: CGFloat = 6
    public static let groupTileGap: CGFloat = 4
    public static let cornerRadius: CGFloat = 18
    public static let borderWidth: CGFloat = 1
    /// Width of the fade at an edge where items are scrolled out of view.
    public static let fadeWidth: CGFloat = 40
}

/// The notification badge of an app icon, as the macOS Dock draws it at
/// `tilesize` 62.
///
/// Measured on macOS 27.2 on 2026-12-04 from a screenshot of the macOS
/// Dock on the built-in display (2 pixels per point): the WhatsApp badge
/// "2" is a red circle 47 × 47 pixels (23.5 points); its top edge is the
/// top edge of the 62-point icon tile and its right edge is 1.5 points
/// inside the tile's right edge; the digit is 18 pixels (9 points) high
/// and centered in the circle. A 13-point system font gives the same
/// digit height in FreeDesk (checked against the capture). Longer text makes the circle a capsule that grows to the left.
public enum DockBadgeMetrics {
    public static let height: CGFloat = 23.5
    public static let fontSize: CGFloat = 13
    /// Space between the text and the capsule's ends.
    public static let horizontalPadding: CGFloat = 7
    public static let rightInset: CGFloat = 1.5
    /// Upward correction of the text, measured: with it the digit's middle
    /// is the circle's middle to within half a pixel.
    public static let textRaise: CGFloat = 0.25
    /// At most this many characters are shown.
    public static let maxCharacters = 4

    /// The badge's frame in an item whose icon tile starts at `iconTop`
    /// (top-down coordinates) and is `itemWidth` wide, for text that is
    /// `textWidth` points wide.
    public static func frame(textWidth: CGFloat, itemWidth: CGFloat, iconTop: CGFloat) -> CGRect {
        let width = max(height, (textWidth + 2 * horizontalPadding).rounded(.up))
        return CGRect(x: itemWidth - rightInset - width, y: iconTop, width: width, height: height)
    }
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

    /// Which edges show a fade: an edge fades while items are past it. An
    /// item that crosses a faded edge stays visible under the fade, so the
    /// bar never shows an empty space at an edge while items are past it.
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

    /// The layout at rest of a row that is wider than the bar: no item is
    /// cut at an edge and no end of the bar is empty.
    ///
    /// `slots` are the row's items and separators, left to right (x and
    /// width inside the row); `offset` is the rest offset. The slots that
    /// lie fully inside `offset + horizontalPadding ..< offset + viewWidth -
    /// horizontalPadding` are shown; the space left over is shared equally
    /// among the gaps between them, so the first shown slot starts one
    /// padding after the left edge and the last one ends one padding before
    /// the right edge. The other slots are hidden (`shown` false) and move
    /// with the nearest shown slot. A row that fits keeps its layout.
    public static func restLayout(slots: [(minX: CGFloat, width: CGFloat)], offset: CGFloat, viewWidth: CGFloat)
        -> (minXs: [CGFloat], shown: [Bool]) {
        let original = slots.map(\.minX)
        let all = Array(repeating: true, count: slots.count)
        guard let first = slots.first, let last = slots.last else { return (original, all) }
        let pad = DockMetrics.horizontalPadding, tolerance: CGFloat = 0.5
        let rowWidth = last.minX + last.width + pad
        guard rowWidth > viewWidth + tolerance || first.minX < pad - tolerance else { return (original, all) }
        let left = offset + pad, right = offset + viewWidth - pad
        let inside = slots.indices.filter { slots[$0].minX >= left - tolerance && slots[$0].minX + slots[$0].width <= right + tolerance }
        guard let a = inside.first, let b = inside.last else { return (original, all) }
        let span = slots[b].minX + slots[b].width - slots[a].minX
        let extra = max(0, (right - left) - span)
        let step = b > a ? extra / CGFloat(b - a) : 0
        var xs = original
        let shiftA = left - slots[a].minX
        for i in slots.indices {
            if i < a { xs[i] = original[i] + shiftA }
            else if i <= b { xs[i] = original[i] + shiftA + step * CGFloat(i - a) }
            else { xs[i] = original[i] + shiftA + (b > a ? extra : 0) }
        }
        let shown = slots.indices.map { $0 >= a && $0 <= b }
        return (xs.map { $0.rounded() }, shown)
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
