import AppKit
import FreeDeskCore

/// The small icon before the label of a Dock tile. Only three widgets have
/// one (decided on 2026-12-04): calendar (SF Symbol `calendar`), "Needs me"
/// (SF Symbol `checklist`) and agents (a pixel robot head drawn here; SF
/// Symbols has no robot). The icon has the label's color and is as high as
/// the capital letters of the label font, with its bottom on the label's
/// baseline.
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
    static let gap: CGFloat = 4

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

    /// The icon's width with the label font `font`, without the gap.
    func width(_ font: NSFont) -> CGFloat {
        let h = font.capHeight
        switch self {
        case .robot:
            return h / CGFloat(Self.robotRows.count) * CGFloat(Self.robotRows[0].count)
        case .symbol(let name):
            guard let image = Self.image(name, font) else { return 0 }
            return image.size.width * h / max(1, image.size.height)
        }
    }

    /// The width the icon and the gap take before the label.
    func advance(_ font: NSFont) -> CGFloat { width(font) + Self.gap }

    /// Draws the icon for a label drawn with `NSAttributedString.draw(at:)`
    /// at `labelOrigin` (a view that is not flipped). Returns the x where
    /// the label text starts.
    @discardableResult
    func draw(labelOrigin: NSPoint, font: NSFont, color: NSColor) -> CGFloat {
        let h = font.capHeight
        // `draw(at:)` puts the line's bottom (the descender) at the origin.
        let baseline = labelOrigin.y - font.descender
        let w = width(font)
        let rect = NSRect(x: labelOrigin.x, y: baseline, width: w, height: h)
        switch self {
        case .robot:
            let rows = Self.robotRows
            let px = h / CGFloat(rows.count)
            color.setFill()
            for (row, line) in rows.enumerated() {
                for (col, ch) in line.enumerated() where ch == "#" {
                    NSRect(x: rect.minX + CGFloat(col) * px, y: rect.maxY - CGFloat(row + 1) * px,
                           width: px, height: px).fill()
                }
            }
        case .symbol(let name):
            Self.image(name, font)?.tinted(color).draw(in: rect)
        }
        return labelOrigin.x + w + Self.gap
    }

    private static func image(_ name: String, _ font: NSFont) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .medium))
    }
}
