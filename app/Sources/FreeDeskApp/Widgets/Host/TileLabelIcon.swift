import AppKit
import FreeDeskCore

/// The vertical positions of a tile's two text lines: the label line
/// (`WidgetTileView.labelFont`) above the value line
/// (`WidgetTileView.valueFont`), 17 points apart. The block from the bottom
/// of the value line (its descender) to the top of the label's capital
/// letters, plus `below` points under it (Spotify's position bar), is
/// centered vertically in the tile, so the space above and below the block
/// is equal.
struct TileTextLayout {
    /// The distance from the value line's origin to the label line's origin.
    static let lineDistance: CGFloat = 17

    /// The origin for `NSAttributedString.draw(at:)` of the label line.
    let labelOrigin: NSPoint
    /// The origin of the value line.
    let valueOrigin: NSPoint
    /// The bottom of the block (the value line's origin minus `below`).
    let bottom: CGFloat

    /// The layout in `bounds` with the text starting at `x`.
    init(in bounds: NSRect, x: CGFloat, below: CGFloat = 0,
         labelFont: NSFont = WidgetTileView.labelFont) {
        let height = below + Self.lineDistance - labelFont.descender + labelFont.capHeight
        bottom = bounds.midY - height / 2
        valueOrigin = NSPoint(x: x, y: bottom + below)
        labelOrigin = NSPoint(x: x, y: valueOrigin.y + Self.lineDistance)
    }

    /// The vertical middle of the label's capital letters.
    func labelMiddle(_ font: NSFont = WidgetTileView.labelFont) -> CGFloat {
        labelOrigin.y - font.descender + font.capHeight / 2
    }
}

/// The small icon before the label of a Dock tile. Only three widgets have
/// one (decided on 2026-12-04): calendar (SF Symbol `calendar`), "Needs me"
/// (SF Symbol `checklist`) and agents (a pixel robot head drawn here; SF
/// Symbols has no robot). The icon has the label's color, is about 16
/// points high and is centered vertically on the label's capital letters.
enum TileLabelIcon: Equatable {
    case symbol(String)
    case robot

    /// The icon of a widget, or `nil` for every other widget.
    static func forWidget(_ widgetId: String) -> TileLabelIcon? {
        switch widgetId {
        case BuiltInWidget.calendar.rawValue: return .symbol("calendar")
        case "needs-me": return .symbol("checklist")
        case "agents": return .robot
        default: return nil
        }
    }

    /// Space between the icon and the label text.
    static let gap: CGFloat = 5
    /// The icon's height.
    static let size: CGFloat = 16
    /// The side of one robot pixel: a whole number of half points, so the
    /// pixels have sharp edges on a Retina display.
    private static var robotPixel: CGFloat { (size / CGFloat(robotRows.count) * 2).rounded(.down) / 2 }

    /// The pixel rows of the robot head, top first (`#` is a filled pixel):
    /// an antenna, the head with two eyes, side ears and a mouth.
    private static let robotRows = [
        "...#...",
        ".#####.",
        "##.#.##",
        ".#####.",
        ".#...#.",
        ".#####.",
    ]

    /// The icon's width, without the gap.
    var width: CGFloat {
        switch self {
        case .robot:
            return Self.robotPixel * CGFloat(Self.robotRows[0].count)
        case .symbol(let name):
            guard let image = Self.image(name) else { return 0 }
            return image.size.width * Self.size / max(1, image.size.height)
        }
    }

    /// The width the icon and the gap take before the label.
    var advance: CGFloat { width + Self.gap }

    /// Draws the icon at `x`, centered vertically on `middle` (the middle of
    /// the label's capital letters, `TileTextLayout.labelMiddle`). Returns
    /// the x where the label text starts.
    @discardableResult
    func draw(x: CGFloat, middle: CGFloat, color: NSColor) -> CGFloat {
        switch self {
        case .robot:
            let rows = Self.robotRows
            let px = Self.robotPixel
            let top = ((middle + px * CGFloat(rows.count) / 2) * 2).rounded() / 2
            color.setFill()
            for (row, line) in rows.enumerated() {
                for (col, ch) in line.enumerated() where ch == "#" {
                    NSRect(x: x + CGFloat(col) * px, y: top - CGFloat(row + 1) * px, width: px, height: px).fill()
                }
            }
        case .symbol(let name):
            let rect = NSRect(x: x, y: middle - Self.size / 2, width: width, height: Self.size)
            Self.image(name)?.tinted(color).draw(in: rect)
        }
        return x + advance
    }

    private static func image(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    }
}
