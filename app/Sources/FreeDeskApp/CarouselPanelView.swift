import AppKit
import QuartzCore

/// A page in the expanded carousel.
enum PageContent {
    case meetings([MeetingCard])
    /// A file-fed widget (`widgets.custom` with the `notch` surface). Its
    /// binder owns the content view that the carousel places between the
    /// page arrows.
    case widget(WidgetPanelBinder)
    case simple(kicker: String, title: String, meta: String)

    /// Stable short name, used to select a page by name in mock mode.
    var name: String {
        switch self {
        case .meetings: return "meetings"
        case .widget(let b): return b.widgetId
        case .simple: return "simple"
        }
    }
}

/// The panel that drops below the notch. Nucleus terminal × tiles look:
/// near-black panel, surface tiles, amber corner tag, mono type. One page at
/// a time.
final class CarouselPanelView: NSView {
    var pages: [PageContent] = [] { didSet { clampIndex(); installContent(); needsDisplay = true } }
    var index: Int = 0 {
        didSet {
            if index != oldValue { installContent() }
            needsDisplay = true
        }
    }
    var cornerRadius: CGFloat = 18

    static let headerH: CGFloat = 54   // header bar and a gap before the content
    static let cardH: CGFloat = 64
    static let cardGap: CGFloat = 10
    static let dotsH: CGFloat = 28
    static let arrowZone: CGFloat = 44

    static func panelHeight(meetingCards n: Int) -> CGFloat {
        let c = max(1, min(3, n))
        return headerH + CGFloat(c) * cardH + CGFloat(c - 1) * cardGap + dotsH
    }

    /// The height of a widget page whose panel is `width` points wide.
    static func widgetPageHeight(_ binder: WidgetPanelBinder, width: CGFloat) -> CGFloat {
        headerH + binder.view.preferredHeight(width: width - arrowZone * 2) + dotsH
    }

    var onCardClick: ((String) -> Void)?
    private var cardHits: [(rect: NSRect, id: String)] = []
    /// Fired after the visible page changed, so the panel can resize to it.
    var onPageChange: (() -> Void)?

    private enum Side { case left, right }
    private var hoveredArrow: Side?
    private var leftTA: NSTrackingArea?
    private var rightTA: NSTrackingArea?

    /// The content view of the current widget page, if any.
    private weak var contentView: NSView?

    override var isFlipped: Bool { false }

    private var currentPage: PageContent? { pages.indices.contains(index) ? pages[index] : nil }

    // MARK: Widget content

    /// Places the current widget page's content view between the arrows, and
    /// removes the view of the previous page.
    func installContent() {
        var wanted: NSView?
        if case .widget(let b)? = currentPage { wanted = b.view }
        if contentView !== wanted {
            contentView?.removeFromSuperview()
            if let v = wanted { addSubview(v) }
            // A page shown again starts at the top of its list.
            (wanted as? RankedListPanelView)?.resetScroll()
            contentView = wanted
        }
        layoutContent()
    }

    private func layoutContent() {
        contentView?.frame = NSRect(x: Self.arrowZone, y: Self.dotsH, width: max(0, bounds.width - Self.arrowZone * 2),
                                    height: max(0, bounds.height - Self.headerH - Self.dotsH))
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutContent()
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        [leftTA, rightTA].forEach { if let t = $0 { removeTrackingArea(t) } }
        let z = Self.arrowZone
        let l = NSTrackingArea(rect: NSRect(x: 0, y: 0, width: z, height: bounds.height),
                               options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: ["side": "left"])
        let r = NSTrackingArea(rect: NSRect(x: bounds.maxX - z, y: 0, width: z, height: bounds.height),
                               options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: ["side": "right"])
        addTrackingArea(l); addTrackingArea(r)
        leftTA = l; rightTA = r
    }
    override func mouseEntered(with e: NSEvent) {
        guard let s = e.trackingArea?.userInfo?["side"] as? String, pages.count > 1 else { return }
        hoveredArrow = (s == "left") ? .left : .right; NSCursor.pointingHand.set(); needsDisplay = true
    }
    override func mouseExited(with e: NSEvent) {
        guard e.trackingArea?.userInfo?["side"] != nil else { return }
        hoveredArrow = nil; NSCursor.arrow.set(); needsDisplay = true
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if pages.count > 1 && p.x < Self.arrowZone { page(-1); return }
        if pages.count > 1 && p.x > bounds.maxX - Self.arrowZone { page(1); return }
        if let hit = cardHits.first(where: { $0.rect.contains(p) }) { onCardClick?(hit.id); return }
        if case .widget(let b)? = currentPage { b.view.surroundingClicked() }
    }

    func page(_ delta: Int) {
        guard pages.count > 1 else { return }
        let t = CATransition()
        t.type = .push
        t.subtype = delta > 0 ? .fromRight : .fromLeft
        t.duration = 0.22
        t.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(t, forKey: "page")
        index = (index + delta + pages.count) % pages.count
        onPageChange?()
    }

    private func clampIndex() {
        if pages.isEmpty { index = 0 } else if index >= pages.count { index = pages.count - 1 }
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        Theme.bg.setFill()
        bottomRounded(bounds, radius: cornerRadius).fill()
        guard let page = currentPage else { return }
        cardHits.removeAll()

        switch page {
        case .meetings(let cards): tag("NEXT MEETINGS"); drawMeetings(cards)
        case .widget(let b): tag(b.title.uppercased(), right: b.headerRight)
        case .simple(let k, let t, let m): tag(k.uppercased()); drawSimple(t, m)
        }
        if pages.count > 1 { drawArrowsAndDots() }
    }

    private func content() -> NSRect {
        NSRect(x: Self.arrowZone, y: Self.dotsH,
               width: bounds.width - Self.arrowZone * 2, height: bounds.height - Self.dotsH - 36)
    }

    // MARK: Pages

    private func drawMeetings(_ cards: [MeetingCard]) {
        let c = content()
        if cards.isEmpty {
            PanelDrawing.text("No meetings in the next 18h", NSPoint(x: c.minX, y: bounds.maxY - 60), Theme.mono(13), Theme.faint)
            return
        }
        var top = bounds.maxY - Self.headerH
        for card in cards.prefix(3) {
            let r = NSRect(x: c.minX, y: top - Self.cardH, width: c.width, height: Self.cardH)
            drawMeetingCard(card, r); cardHits.append((r, card.id))
            top -= Self.cardH + Self.cardGap
        }
    }

    private func drawMeetingCard(_ card: MeetingCard, _ r: NSRect) {
        let u = card.urgency
        u.cardBackground.setFill(); NSBezierPath(roundedRect: r, xRadius: 11, yRadius: 11).fill()
        if u.showsCardBorder {   // neutral: blue border
            let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
            b.lineWidth = 1; Theme.border.setStroke(); b.stroke()
            u.borderColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: r.minX + 10, y: r.minY + 12, width: 3, height: r.height - 24), xRadius: 2, yRadius: 2).fill()
        }
        let x = r.minX + (u.showsCardBorder ? 26 : 18); let w = r.width - x - 16
        let titleFont = Theme.mono(13, .semibold)
        PanelDrawing.text(PanelDrawing.truncate(card.title, w, titleFont), NSPoint(x: x, y: r.maxY - 24), titleFont, u.cardInk)
        PanelDrawing.text(card.time, NSPoint(x: x, y: r.maxY - 42), Theme.mono(11), u.cardSubtext)
        if !card.sender.isEmpty {
            PanelDrawing.text(PanelDrawing.truncate("with \(card.sender)", w, Theme.mono(10)), NSPoint(x: x, y: r.minY + 10),
                              Theme.mono(10), u.cardSubtext)
        }
    }

    private func drawSimple(_ title: String, _ meta: String) {
        let c = content(); let top = bounds.maxY - Self.headerH
        PanelDrawing.text(title, NSPoint(x: c.minX, y: top - 24), Theme.mono(16, .semibold), Theme.ink)
        PanelDrawing.text(meta, NSPoint(x: c.minX, y: top - 48), Theme.mono(12), Theme.faint)
    }

    // MARK: Components

    /// Header bar: the tag and optional text at the right, with a divider
    /// below. The tag lines up with the content between the arrows.
    private func tag(_ label: String, right: String? = nil) {
        let f = Theme.mono(9.5, .semibold)
        let a = NSAttributedString(string: label, attributes: [.font: f, .foregroundColor: Theme.amber, .kern: 1.3])
        let sz = a.size(); let padX: CGFloat = 7
        let r = NSRect(x: Self.arrowZone, y: bounds.maxY - 26, width: ceil(sz.width) + padX * 2, height: 17)
        Theme.amber.withAlphaComponent(0.09).setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let b = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5); b.lineWidth = 1; Theme.amber.withAlphaComponent(0.4).setStroke(); b.stroke()
        a.draw(at: NSPoint(x: r.minX + padX, y: r.midY - sz.height / 2))
        if let right {
            let font = Theme.mono(10)
            let avail = bounds.maxX - Self.arrowZone - r.maxX - 12
            let rs = NSAttributedString(string: PanelDrawing.truncate(right, avail, font), attributes: [.font: font, .foregroundColor: Theme.faint])
            let z = rs.size(); rs.draw(at: NSPoint(x: bounds.maxX - Self.arrowZone - z.width, y: r.midY - z.height / 2))
        }
        let divY = bounds.maxY - 36
        let d = NSBezierPath(); d.move(to: NSPoint(x: 0, y: divY)); d.line(to: NSPoint(x: bounds.width, y: divY)); d.lineWidth = 1
        Theme.border.setStroke(); d.stroke()
    }

    private func drawArrowsAndDots() {
        drawArrow("‹", side: .left, cx: Self.arrowZone / 2)
        drawArrow("›", side: .right, cx: bounds.maxX - Self.arrowZone / 2)
        let n = pages.count, gap: CGFloat = 12, rr: CGFloat = 3
        var dx = bounds.midX - CGFloat(n - 1) * gap / 2
        for i in 0..<n {
            (i == index ? Theme.amber : Theme.border).setFill()
            NSBezierPath(ovalIn: NSRect(x: dx - rr, y: 11, width: rr * 2, height: rr * 2)).fill()
            dx += gap
        }
    }

    private func drawArrow(_ g: String, side: Side, cx: CGFloat) {
        let hov = hoveredArrow == side; let cy = bounds.midY
        if hov { NSColor(white: 1, alpha: 0.12).setFill(); NSBezierPath(ovalIn: NSRect(x: cx - 15, y: cy - 15, width: 30, height: 30)).fill() }
        let a = NSAttributedString(string: g, attributes: [.font: Theme.mono(20), .foregroundColor: hov ? Theme.ink : Theme.faint])
        let sz = a.size(); a.draw(at: NSPoint(x: cx - sz.width / 2, y: cy - sz.height / 2))
    }

    private func bottomRounded(_ r: NSRect, radius: CGFloat) -> NSBezierPath {
        let rad = min(radius, r.width / 2, r.height / 2)
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r.minX, y: r.maxY))
        p.line(to: NSPoint(x: r.maxX, y: r.maxY))
        p.line(to: NSPoint(x: r.maxX, y: r.minY + rad))
        p.appendArc(withCenter: NSPoint(x: r.maxX - rad, y: r.minY + rad), radius: rad, startAngle: 0, endAngle: 270, clockwise: true)
        p.line(to: NSPoint(x: r.minX + rad, y: r.minY))
        p.appendArc(withCenter: NSPoint(x: r.minX + rad, y: r.minY + rad), radius: rad, startAngle: 270, endAngle: 180, clockwise: true)
        p.line(to: NSPoint(x: r.minX, y: r.maxY))
        p.close()
        return p
    }
}
