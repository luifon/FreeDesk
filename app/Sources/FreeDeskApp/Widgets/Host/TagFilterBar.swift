import AppKit
import FreeDeskCore

/// The panel's buttons and the filter badges above a list (flipped): "All",
/// then one badge per tag with its number of items, in the tag's color, over
/// as many rows as they need. A selected badge is filled with its color; the
/// others have a colored border and text. The colors are first made readable
/// on the panel (`HexColor.readable`), so this also holds for a dark color.
final class TagFilterBar: NSView {
    var badges: [ListPanel.FilterBadge] = [] {
        didSet {
            guard badges != oldValue else { return }
            badgeLayout = nil
            needsDisplay = true
            updateAccessibility(old: oldValue)
        }
    }
    var colors: [String: NSColor] = [:] { didSet { needsDisplay = true } }
    /// A tag, or `nil` for "All".
    var onClick: ((String?) -> Void)?
    /// The panel's own buttons (version 1.4 `actions`), before the badges.
    var buttons: [WidgetItemAction] = [] { didSet { if buttons != oldValue { badgeLayout = nil; needsDisplay = true } } }
    var onButton: ((WidgetItemAction) -> Void)?
    private var buttonHits: [(rect: NSRect, action: WidgetItemAction)] = []
    private var hoverButton: String?

    override var isFlipped: Bool { true }

    static let font = Theme.mono(11)
    /// The height of a button and of a badge with one line.
    static let chipH: CGFloat = 22
    static let textLine: CGFloat = 14
    static let padX: CGFloat = 9
    static let gap: CGFloat = 6
    static let rowGap: CGFloat = 6
    /// Space between the last badge row and the list.
    static let bottom: CGFloat = 8

    /// The id of the badge under the pointer.
    private var hover: String?
    private var trackingArea: NSTrackingArea?

    // MARK: Layout

    private static func buttonWidth(_ label: String) -> CGFloat { ceil(PanelDrawing.width(label, font)) + 20 }

    /// The panel buttons, on the first row from the left.
    private func layoutButtons(width: CGFloat) -> [(rect: NSRect, action: WidgetItemAction)] {
        var x: CGFloat = 0
        return buttons.map { a in
            let w = min(Self.buttonWidth(a.label), width)
            defer { x += w + Self.gap }
            return (NSRect(x: x, y: 0, width: w, height: Self.chipH), a)
        }
    }

    /// The lines of a badge: one, or more when its text is wider than a row.
    private static func lines(_ label: String, width: CGFloat) -> [String] {
        if ceil(PanelDrawing.width(label, font)) + padX * 2 <= width { return [label] }
        return PanelDrawing.wrapped(label, width: width - padX * 2, font: font, maxLines: .max)
    }

    private typealias PlacedBadge = (rect: NSRect, badge: ListPanel.FilterBadge, lines: [String])
    /// The last layout: a pointer movement does not measure the texts again.
    private var badgeLayout: (width: CGFloat, badges: [PlacedBadge])?

    private func layoutBadges(width: CGFloat) -> [PlacedBadge] {
        if let l = badgeLayout, l.width == width { return l.badges }
        let badges = placeBadges(width: width)
        badgeLayout = (width, badges)
        return badges
    }

    private func placeBadges(width: CGFloat) -> [PlacedBadge] {
        guard width > Self.padX * 2 else { return [] }
        let lines = badges.map { Self.lines($0.label, width: width) }
        let sizes = lines.map { l in
            let text = l.map { ceil(PanelDrawing.width($0, Self.font)) }.max() ?? 0
            return CGSize(width: min(width, text + Self.padX * 2),
                          height: Self.chipH + CGFloat(max(0, l.count - 1)) * Self.textLine)
        }
        let firstX = layoutButtons(width: width).last.map { $0.rect.maxX + Self.gap * 2 } ?? 0
        let rects = FilterBadgeLayout.place(sizes, firstX: firstX, width: width, gap: Self.gap, rowGap: Self.rowGap,
                                            firstRowHeight: Self.chipH)
        return zip(rects, zip(badges, lines)).map { ($0, $1.0, $1.1) }
    }

    func height(width: CGFloat) -> CGFloat {
        let bottom = max(layoutBadges(width: width).map(\.rect.maxY).max() ?? 0,
                         layoutButtons(width: width).last?.rect.maxY ?? 0)
        return bottom > 0 ? bottom + Self.bottom : 0
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        buttonHits = layoutButtons(width: bounds.width)
        for (r, a) in buttonHits {
            let hovering = hoverButton == a.id
            let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
            (hovering ? Theme.amber.withAlphaComponent(0.12) : NSColor(hex: 0x1b1b1b)).setFill()
            path.fill()
            path.lineWidth = 1
            (hovering ? Theme.amber : Theme.amber.withAlphaComponent(0.5)).setStroke()
            path.stroke()
            let s = NSAttributedString(string: a.label, attributes: [.font: Self.font, .foregroundColor: Theme.amber])
            let size = s.size()
            s.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
        }
        for (r, badge, lines) in layoutBadges(width: bounds.width) { draw(badge, lines, in: r) }
    }

    private func draw(_ badge: ListPanel.FilterBadge, _ lines: [String], in r: NSRect) {
        // "All" has the accent color of a control (docs/style.md).
        let color = badge.tag.map { Self.readable(colors[$0] ?? Theme.muted) } ?? Theme.amber
        let hovering = hover == badge.id
        let shape = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        shape.lineWidth = 1
        if badge.isSelected {
            color.setFill(); shape.fill()
            color.setStroke(); shape.stroke()
            if hovering {
                // A dark line inside the edge: visible on every fill.
                let inner = NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 3.5, yRadius: 3.5)
                inner.lineWidth = 1
                Theme.bg.setStroke(); inner.stroke()
            }
        } else {
            if hovering { color.withAlphaComponent(0.18).setFill(); shape.fill() }
            (hovering ? color : color.withAlphaComponent(0.5)).setStroke(); shape.stroke()
        }
        let ink = badge.isSelected ? Theme.bg : color
        var y = r.midY - CGFloat(lines.count) * Self.textLine / 2
        for line in lines {
            let s = NSAttributedString(string: line, attributes: [.font: Self.font, .foregroundColor: ink])
            let size = s.size()
            s.draw(at: NSPoint(x: r.midX - size.width / 2, y: y + (Self.textLine - size.height) / 2))
            y += Self.textLine
        }
    }

    /// `color` with at least 4.5:1 contrast on the panel, as the text of a
    /// badge and as the fill behind dark text.
    private static func readable(_ color: NSColor) -> NSColor {
        func hex(_ c: NSColor) -> HexColor? {
            c.usingColorSpace(.sRGB).map {
                HexColor(unitRed: Double($0.redComponent), green: Double($0.greenComponent), blue: Double($0.blueComponent))
            }
        }
        guard let c = hex(color), let bg = hex(Theme.bg), let ink = hex(Theme.ink) else { return color }
        return CalendarStyle.color(c.readable(on: bg, toward: ink, minimum: 4.5))
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    private func badge(at p: NSPoint) -> ListPanel.FilterBadge? {
        layoutBadges(width: bounds.width).first { $0.rect.contains(p) }?.badge
    }

    private func button(at p: NSPoint) -> WidgetItemAction? { buttonHits.first { $0.rect.contains(p) }?.action }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let b = button(at: p)?.id
        let t = b == nil ? badge(at: p) : nil
        if t?.id != hover || b != hoverButton { hover = t?.id; hoverButton = b; needsDisplay = true }
        toolTip = t.map(tip)
        (t == nil && b == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
    }

    private func tip(_ badge: ListPanel.FilterBadge) -> String {
        guard let tag = badge.tag else { return "Show every item" }
        if badge.isSelected { return "Remove \(tag) from the selection" }
        return badges.contains { $0.tag != nil && $0.isSelected } ? "Also show \(tag)" : "Show only \(tag)"
    }

    override func mouseExited(with e: NSEvent) {
        hover = nil; hoverButton = nil; toolTip = nil; needsDisplay = true
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let b = button(at: p) { onButton?(b); return }
        if let t = badge(at: p) { onClick?(t.tag) }
    }

    // MARK: VoiceOver

    /// One checkbox per badge. An element is kept while its badge exists, so
    /// VoiceOver stays on it when the selection or a number changes.
    private var elements: [String: FilterBadgeElement] = [:]

    override func isAccessibilityElement() -> Bool { !badges.isEmpty }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Filter" }
    override func accessibilityChildren() -> [Any]? { badges.compactMap { elements[$0.id] } }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        badges.compactMap { elements[$0.id] }.first { $0.accessibilityFrame().contains(point) } ?? super.accessibilityHitTest(point)
    }

    private func updateAccessibility(old: [ListPanel.FilterBadge]) {
        let ids = Set(badges.map(\.id))
        elements = elements.filter { ids.contains($0.key) }
        for b in badges where elements[b.id] == nil { elements[b.id] = FilterBadgeElement(bar: self, id: b.id) }
        if old.map(\.id) != badges.map(\.id) {
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
        let before = Dictionary(old.map { ($0.id, $0.isSelected) }, uniquingKeysWith: { a, _ in a })
        for b in badges where before[b.id].map({ $0 != b.isSelected }) == true {
            if let e = elements[b.id] { NSAccessibility.post(element: e, notification: .valueChanged) }
        }
    }

    fileprivate func badge(id: String) -> ListPanel.FilterBadge? { badges.first { $0.id == id } }

    fileprivate func screenFrame(id: String) -> NSRect {
        guard let r = layoutBadges(width: bounds.width).first(where: { $0.badge.id == id })?.rect else { return .zero }
        return NSAccessibility.screenRect(fromView: self, rect: r)
    }
}

/// A filter badge for VoiceOver: a checkbox that is checked while the badge
/// is selected.
private final class FilterBadgeElement: NSAccessibilityElement {
    private weak var bar: TagFilterBar?
    private let id: String

    init(bar: TagFilterBar, id: String) {
        self.bar = bar
        self.id = id
        super.init()
        setAccessibilityParent(bar)
        setAccessibilityRole(.checkBox)
    }

    override func accessibilityLabel() -> String? {
        bar?.badge(id: id).map { b in b.tag.map { "\($0), \(b.count) item\(b.count == 1 ? "" : "s")" } ?? b.label }
    }

    override func accessibilityValue() -> Any? { NSNumber(value: bar?.badge(id: id)?.isSelected == true ? 1 : 0) }
    override func accessibilityFrame() -> NSRect { bar?.screenFrame(id: id) ?? .zero }

    override func accessibilityPerformPress() -> Bool {
        guard let bar, let badge = bar.badge(id: id) else { return false }
        bar.onClick?(badge.tag)
        return true
    }
}
