import AppKit
import FreeDeskCore

/// Colors and type of the approved calendar mock
/// (`~/dock-research/mock/template.html`).
enum CalendarStyle {
    static let bg = NSColor(hex: 0x0a0a0a)
    static let panel = NSColor(hex: 0x141414)
    static let panel2 = NSColor(hex: 0x191919)
    static let button = NSColor(hex: 0x1b1b1b)
    static let line = NSColor(hex: 0x2a2a2a)
    static let line2 = NSColor(hex: 0x303030)
    static let ink = NSColor(hex: 0xe5e5e5)
    static let muted = NSColor(hex: 0xababab)
    static let faint = NSColor(hex: 0x707070)
    /// The app's one accent, shared with every other panel (`Theme.amber`):
    /// header tag, selected button, hover, today, the picked day. The
    /// approved mock used #ffca68; FreeDesk keeps one accent per app.
    static let amber = Theme.amber
    /// Urgency backgrounds: amber at 15 minutes or less, red at 5 minutes or
    /// less and while live. The amber is the warning state color
    /// (`Theme.warn`), not the accent.
    static let urgentAmber = Theme.warn
    static let red = NSColor(hex: 0xd24b3b)
    static let link = NSColor(hex: 0x62dcff)
    /// Text on the amber background, and the darker secondary text there.
    static let onAmber = NSColor(hex: 0x1a1400)
    static let onAmberSecondary = NSColor(hex: 0x3a2f00)
    /// Secondary text on the red background.
    static let onRedSecondary = NSColor(hex: 0xffd9d4)

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { Theme.mono(size, weight) }

    static func color(_ c: HexColor) -> NSColor {
        NSColor(srgbRed: CGFloat(c.red) / 255, green: CGFloat(c.green) / 255, blue: CGFloat(c.blue) / 255, alpha: 1)
    }

    /// The mock's `color-mix(in srgb, <calendar> 20%, #141414)` block fill.
    static func blockFill(_ c: NSColor, share: CGFloat = 0.20) -> NSColor {
        panel.mixed(with: c, share)
    }

    /// The flash step: the mock's `filter: brightness(1.45)`.
    static func flashed(_ c: NSColor) -> NSColor {
        let s = c.usingColorSpace(.sRGB) ?? c
        return NSColor(srgbRed: min(1, s.redComponent * 1.45), green: min(1, s.greenComponent * 1.45),
                       blue: min(1, s.blueComponent * 1.45), alpha: s.alphaComponent)
    }

    /// Background and text colors for an urgency state; `nil` for the calm
    /// look. On the amber and red backgrounds the time uses these contrast
    /// colors in place of the calendar's color, as in the approved mock (a
    /// calendar color on amber or red can be unreadable); the calendar's
    /// color stays in the 3-point line at the left and in the calendar name,
    /// which is drawn inside a near-black label (`CalendarDraw.calendarName`).
    static func urgent(_ state: EventTimeState) -> (fill: NSColor, ink: NSColor, secondary: NSColor)? {
        switch state {
        case .soon: return (urgentAmber, onAmber, onAmberSecondary)
        case .now: return (red, .white, onRedSecondary)
        case .later, .past: return nil
        }
    }
}

/// Text drawing in flipped views (y grows downward).
enum CalendarDraw {
    /// Draws `s` with its top-left at `p`; returns the drawn width.
    @discardableResult
    static func text(_ s: String, at p: NSPoint, font: NSFont, color: NSColor, kern: CGFloat = 0,
                     maxWidth: CGFloat? = nil) -> CGFloat {
        let shown = maxWidth.map { PanelDrawing.truncate(s, $0, font) } ?? s
        let a = NSAttributedString(string: shown, attributes: [.font: font, .foregroundColor: color, .kern: kern])
        a.draw(at: p)
        return a.size().width
    }

    static func width(_ s: String, _ font: NSFont, kern: CGFloat = 0) -> CGFloat {
        NSAttributedString(string: s, attributes: [.font: font, .kern: kern]).size().width
    }

    // MARK: The calendar name

    /// The font of the calendar name inside its label: the SemiBold face of
    /// JetBrains Mono at `font`'s size (`Theme.monoFace`).
    static func labelFont(_ font: NSFont) -> NSFont { Theme.monoFace(font.pointSize, .semibold) }

    /// The width the calendar name takes as drawn by `calendarName`: inside
    /// the label (`labelled`), its padding included; else the plain text.
    static func calendarNameWidth(_ s: String, font: NSFont, labelled: Bool, kern: CGFloat = 0) -> CGFloat {
        guard labelled else { return width(s, font, kern: kern) }
        return ceil(width(s, labelFont(font), kern: kern)) + CalendarNameLabel.paddingX * 2
    }

    /// Draws the calendar name with its left edge at `p.x`; `p.y` is the
    /// text's own origin (as for `text`), in a flipped or an unflipped view.
    /// With `labelled` (amber and red, `CalendarNameLabel.shown`) the name
    /// is semibold, inside a near-black label, in the calendar color `color`
    /// made readable on the label (`CalendarNameLabel.textColor`: unchanged
    /// unless it is below 4.5:1 on the fill); else plain text in `color`.
    /// Returns the drawn width, the label included. The one helper for the
    /// notch bar, the notch cards, the Dock tile and the calendar panel.
    @discardableResult
    static func calendarName(_ s: String, at p: NSPoint, font: NSFont, color: NSColor, labelled: Bool,
                             kern: CGFloat = 0) -> CGFloat {
        guard labelled else { return text(s, at: p, font: font, color: color, kern: kern) }
        let f = labelFont(font)
        let ink = CalendarStyle.color(CalendarNameLabel.textColor(calendar: hex(color)))
            .withAlphaComponent(color.alphaComponent)
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: ink, .kern: kern])
        let size = a.size()
        let padX = CalendarNameLabel.paddingX, padY = CalendarNameLabel.paddingY
        // The text box spans p.y to p.y + height in both orientations.
        let box = NSRect(x: p.x, y: p.y - padY, width: ceil(size.width) + padX * 2, height: ceil(size.height) + padY * 2)
        fill(box, CalendarStyle.color(CalendarNameLabel.fill), radius: CalendarNameLabel.cornerRadius)
        a.draw(at: NSPoint(x: p.x + padX, y: p.y))
        return box.width
    }

    /// `c` as an sRGB `HexColor` (its alpha left out).
    static func hex(_ c: NSColor) -> HexColor {
        let s = c.usingColorSpace(.sRGB) ?? c
        return HexColor(unitRed: Double(s.redComponent), green: Double(s.greenComponent), blue: Double(s.blueComponent))
    }

    static func fill(_ r: NSRect, _ c: NSColor, radius: CGFloat = 0) {
        c.setFill()
        if radius > 0 { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() } else { r.fill() }
    }

    static func stroke(_ r: NSRect, _ c: NSColor, radius: CGFloat, width: CGFloat = 1) {
        let p = NSBezierPath(roundedRect: r.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
        p.lineWidth = width
        c.setStroke()
        p.stroke()
    }

    static func hLine(y: CGFloat, x0: CGFloat, x1: CGFloat, _ c: NSColor) {
        fill(NSRect(x: x0, y: y, width: x1 - x0, height: 1), c)
    }

    static func vLine(x: CGFloat, y0: CGFloat, y1: CGFloat, _ c: NSColor) {
        fill(NSRect(x: x, y: y0, width: 1, height: y1 - y0), c)
    }
}

/// A flipped view with clickable regions: a pointer cursor and a hover
/// state on each region, and the region's action on a click. Subclasses
/// rebuild `regions` while they draw.
class CalendarCanvas: NSView {
    struct Region {
        let rect: NSRect
        let key: String
        let action: () -> Void
    }

    var regions: [Region] = []
    private(set) var hoverKey: String?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    private func region(at event: NSEvent) -> Region? {
        let p = convert(event.locationInWindow, from: nil)
        return regions.last { $0.rect.contains(p) }
    }

    override func mouseMoved(with event: NSEvent) { setHover(region(at: event)) }
    override func mouseEntered(with event: NSEvent) { setHover(region(at: event)) }
    override func mouseExited(with event: NSEvent) { setHover(nil) }

    private func setHover(_ r: Region?) {
        (r == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
        if r?.key != hoverKey {
            hoverKey = r?.key
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        region(at: event)?.action()
    }

    /// Keeps the pointer cursor while AppKit resets cursors.
    override func cursorUpdate(with event: NSEvent) {
        (region(at: event) == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
    }
}
