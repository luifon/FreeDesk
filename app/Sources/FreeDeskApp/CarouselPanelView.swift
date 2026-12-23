import AppKit
import FreeDeskCore
import QuartzCore

/// A page in the expanded carousel.
enum PageContent {
    case meetings([NotchMeetingCard])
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
    static let cardH: CGFloat = 62
    static let cardGap: CGFloat = 8
    static let dotsH: CGFloat = 28
    /// Width of the left and right page-arrow zones. Every page, the
    /// meetings page included, has its header and content between them.
    static let arrowZone: CGFloat = 44
    /// Distance between page dots, and the width of each dot's click area.
    static let dotGap: CGFloat = 12

    /// The height of a page with `n` one-line cards (and of the simple pages).
    static func panelHeight(meetingCards n: Int) -> CGFloat {
        let c = max(1, min(NotchMeetings.maxCards, n))
        return headerH + CGFloat(c) * cardH + CGFloat(c - 1) * cardGap + dotsH
    }

    /// The height of the meetings page for `cards` in a panel `width` points
    /// wide: a card whose title wraps onto two lines is taller.
    static func panelHeight(cards: [NotchMeetingCard], width: CGFloat) -> CGFloat {
        let shown = cards.prefix(NotchMeetings.maxCards)
        guard !shown.isEmpty else { return panelHeight(meetingCards: 1) }
        let cardWidth = width - arrowZone * 2
        let heights = shown.map { cardLayout($0, width: cardWidth).height }
        return headerH + heights.reduce(0, +) + CGFloat(shown.count - 1) * cardGap + dotsH
    }

    // MARK: Card layout

    static let cardTitleFont = Theme.mono(12.5, .semibold)
    /// A title that does not fit on one line wraps onto two in this font.
    static let cardSmallTitleFont = Theme.mono(11, .semibold)
    static let cardSmallTitleLine: CGFloat = 14
    static let cardNameFont = Theme.mono(10)
    /// The text starts 13 points from the card's left edge and ends 10
    /// points from its right edge; 10 points between title and name.
    static let cardTextLeft: CGFloat = 13
    static let cardTextRight: CGFloat = 10
    static let cardNameGap: CGFloat = 10

    /// What a card shows on its first line and how tall it is. No text is
    /// cut with "…" (`TileTextFit.titleWithName`): a long title wraps onto
    /// two lines in the smaller font; a calendar name that does not fit is
    /// left out whole.
    struct CardLayout {
        var name: String?
        /// The name is inside its label (amber and red).
        var labelled: Bool
        var nameWidth: CGFloat
        var title: TileTextFit.TitleWithName
        var height: CGFloat
    }

    static func cardLayout(_ card: NotchMeetingCard, width: CGFloat) -> CardLayout {
        let labelled = CalendarNameLabel.shown(card.urgency)
        let inner = width - cardTextLeft - cardTextRight
        let nameW = card.calendarName.isEmpty ? nil
            : CalendarDraw.calendarNameWidth(card.calendarName, font: cardNameFont, labelled: labelled)
        let fit = TileTextFit.titleWithName(title: card.title, nameWidth: nameW, width: inner, gap: cardNameGap,
                                            measure: { PanelDrawing.width($0, cardTitleFont) },
                                            measureSmall: { PanelDrawing.width($0, cardSmallTitleFont) })
        let extra = CGFloat(fit.lines.count - 1) * cardSmallTitleLine
        return CardLayout(name: fit.showsName ? card.calendarName : nil, labelled: labelled,
                          nameWidth: fit.showsName ? (nameW ?? 0) : 0, title: fit, height: cardH + extra)
    }

    /// The height of a widget page whose panel is `width` points wide.
    static func widgetPageHeight(_ binder: WidgetPanelBinder, width: CGFloat) -> CGFloat {
        headerH + binder.view.preferredHeight(width: width - arrowZone * 2) + dotsH
    }

    /// A click on a flashing (red, not acknowledged) meeting card
    /// acknowledges it: its flash and the bar's flash stop.
    var onCardClick: ((String) -> Void)?
    private var cardHits: [(rect: NSRect, id: String)] = []
    /// Meetings acknowledged by a click; they no longer flash.
    var acknowledged = MeetingAcknowledgements() { didSet { if acknowledged != oldValue { needsDisplay = true } } }
    /// The bright step of the flash of red meeting cards. A change redraws
    /// only the flashing cards.
    var flashBright = false {
        didSet {
            guard flashBright != oldValue else { return }
            for r in flashRects { setNeedsDisplay(r.insetBy(dx: -1, dy: -1)) }
        }
    }
    /// The rectangles of the cards that flash, from the last draw.
    private var flashRects: [NSRect] = []
    private var hoveredCard: String?
    private var hoveredDot: Int?
    private var dotHits: [(rect: NSRect, index: Int)] = []
    private var pointerTA: NSTrackingArea?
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

    /// True while the meetings page is shown (the flash timer runs for its
    /// cards only then).
    var showsMeetings: Bool { if case .meetings? = currentPage { return true } else { return false } }

    /// Page arrows: on every page, the meetings page included, when there
    /// is more than one page. The dots also select pages.
    private var showsArrows: Bool { pages.count > 1 }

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
        [leftTA, rightTA, pointerTA].forEach { if let t = $0 { removeTrackingArea(t) } }
        let all = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                 owner: self, userInfo: ["cards": true])
        addTrackingArea(all)
        pointerTA = all
        let z = Self.arrowZone
        let l = NSTrackingArea(rect: NSRect(x: 0, y: 0, width: z, height: bounds.height),
                               options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: ["side": "left"])
        let r = NSTrackingArea(rect: NSRect(x: bounds.maxX - z, y: 0, width: z, height: bounds.height),
                               options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: ["side": "right"])
        addTrackingArea(l); addTrackingArea(r)
        leftTA = l; rightTA = r
    }
    override func mouseMoved(with e: NSEvent) { updatePointer(e) }

    /// Hover state of the cards and dots under the pointer. Also called
    /// when the pointer enters the view, so a pointer that lands directly on
    /// a card shows its hover state before it moves.
    private func updatePointer(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let id = cardHits.first { $0.rect.contains(p) }?.id
        let dot = dotHits.first { $0.rect.contains(p) }?.index
        guard id != hoveredCard || dot != hoveredDot else { return }
        hoveredCard = id
        hoveredDot = dot
        if hoveredArrow == nil { (id == nil && dot == nil ? NSCursor.arrow : NSCursor.pointingHand).set() }
        needsDisplay = true
    }
    override func mouseEntered(with e: NSEvent) {
        if e.trackingArea?.userInfo?["cards"] != nil { updatePointer(e); return }
        guard let s = e.trackingArea?.userInfo?["side"] as? String, showsArrows else { return }
        hoveredArrow = (s == "left") ? .left : .right; NSCursor.pointingHand.set(); needsDisplay = true
    }
    override func mouseExited(with e: NSEvent) {
        if e.trackingArea?.userInfo?["cards"] != nil {
            if hoveredCard != nil || hoveredDot != nil {
                hoveredCard = nil; hoveredDot = nil; NSCursor.arrow.set(); needsDisplay = true
            }
            return
        }
        guard e.trackingArea?.userInfo?["side"] != nil, hoveredArrow != nil else { return }
        hoveredArrow = nil; NSCursor.arrow.set(); needsDisplay = true
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let dot = dotHits.first(where: { $0.rect.contains(p) }) { select(dot.index); return }
        if showsArrows && p.x < Self.arrowZone { page(-1); return }
        if showsArrows && p.x > bounds.maxX - Self.arrowZone { page(1); return }
        if let hit = cardHits.first(where: { $0.rect.contains(p) }) { onCardClick?(hit.id); return }
        if case .widget(let b)? = currentPage { b.view.surroundingClicked() }
    }

    func page(_ delta: Int) {
        guard pages.count > 1 else { return }
        select((index + delta + pages.count) % pages.count, forward: delta > 0)
    }

    /// Shows page `i` (a click on its dot).
    func select(_ i: Int, forward: Bool? = nil) {
        guard pages.indices.contains(i), i != index else { return }
        let t = CATransition()
        t.type = .push
        t.subtype = (forward ?? (i > index)) ? .fromRight : .fromLeft
        t.duration = 0.22
        t.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(t, forKey: "page")
        hoveredArrow = nil
        hoveredDot = nil
        index = i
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
        flashRects.removeAll()
        dotHits.removeAll()

        switch page {
        case .meetings(let cards):
            tag("MEETINGS", right: cards.isEmpty ? nil : "next \(min(NotchMeetings.maxCards, cards.count))")
            drawMeetings(cards)
        case .widget(let b): tag(b.title.uppercased(), right: b.headerRight)
        case .simple(let k, let t, let m): tag(k.uppercased()); drawSimple(t, m)
        }
        if showsArrows {
            drawArrow("‹", side: .left, cx: Self.arrowZone / 2)
            drawArrow("›", side: .right, cx: bounds.maxX - Self.arrowZone / 2)
        }
        if pages.count > 1 { drawDots() }
    }

    /// The left and right inset of the header and the content.
    private var sideInset: CGFloat { Self.arrowZone }

    private func content() -> NSRect {
        NSRect(x: sideInset, y: Self.dotsH,
               width: bounds.width - sideInset * 2, height: bounds.height - Self.dotsH - 36)
    }

    // MARK: Pages

    private func drawMeetings(_ cards: [NotchMeetingCard]) {
        let c = content()
        if cards.isEmpty {
            PanelDrawing.text("No meetings in the next 18h", NSPoint(x: c.minX, y: bounds.maxY - 60), Theme.mono(13), Theme.faint)
            return
        }
        var top = bounds.maxY - Self.headerH
        for card in cards.prefix(NotchMeetings.maxCards) {
            let layout = Self.cardLayout(card, width: c.width)
            let r = NSRect(x: c.minX, y: top - layout.height, width: c.width, height: layout.height)
            drawMeetingCard(card, r, layout)
            // Only a flashing card reacts to a click (it acknowledges it).
            if acknowledged.flashes(card) {
                cardHits.append((r, card.id))
                flashRects.append(r)
            }
            top -= layout.height + Self.cardGap
        }
    }

    /// A meeting card as in the approved mock: a 3-point line in the
    /// calendar's color at the left; the title, and the calendar name at the
    /// right; the time and countdown; the invited people. The time is in the
    /// calendar's color in every state (moved toward the text color only as
    /// far as contrast needs, `MeetingPalette`). The calendar name is in the
    /// calendar's color too; on amber and red it is inside a near-black
    /// label, in the calendar's own color (`CalendarNameLabel`). The
    /// urgency is the background: dark when calm, amber at 15 minutes or
    /// less, red at 5 minutes or less and while live (flashing until
    /// acknowledged).
    private func drawMeetingCard(_ card: NotchMeetingCard, _ r: NSRect, _ layout: CardLayout) {
        let u = card.urgency
        let flashing = acknowledged.flashes(card)
        let fill = MeetingColors.fill(u, on: .card, bright: flashing && flashBright)
        let shape = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        fill.setFill(); shape.fill()

        let hovered = flashing && hoveredCard == card.id
        shape.lineWidth = hovered ? 2 : 1
        (hovered ? Theme.amber : (u == .calm ? Theme.border : fill)).setStroke()
        shape.stroke()

        // The calendar line after the border, so the border does not cover
        // part of it.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).addClip()
        MeetingColors.ns(card.color).setFill()
        NSRect(x: r.minX, y: r.minY, width: 3, height: r.height).fill()
        NSGraphicsContext.restoreGraphicsState()

        let colors = MeetingColors.text(card.color, u, on: .card)
        let ink = colors.title, accent = colors.calendar
        let x = r.minX + Self.cardTextLeft, right = r.maxX - Self.cardTextRight
        // The calendar name at the right, whole or left out (`layout`):
        // plain text when calm; on amber and red inside the near-black label.
        if let name = layout.name {
            CalendarDraw.calendarName(name, at: NSPoint(x: right - layout.nameWidth, y: r.maxY - 21),
                                      font: Self.cardNameFont, color: colors.calendarName, labelled: layout.labelled)
        }
        // The title on one line, or on two lines in the smaller font.
        let title = layout.title
        if title.small {
            for (i, line) in title.lines.enumerated() {
                PanelDrawing.text(line, NSPoint(x: x, y: r.maxY - 22 - CGFloat(i) * Self.cardSmallTitleLine),
                                  Self.cardSmallTitleFont, ink)
            }
        } else {
            PanelDrawing.text(title.lines.first ?? "", NSPoint(x: x, y: r.maxY - 23), Self.cardTitleFont, ink)
        }
        let below = CGFloat(title.lines.count - 1) * Self.cardSmallTitleLine
        let timeFont = Theme.mono(11)
        PanelDrawing.text(PanelDrawing.truncate(card.timeLine, right - x, timeFont), NSPoint(x: x, y: r.maxY - 40 - below),
                          timeFont, accent)
        if let people = card.people {
            let f = Theme.mono(10)
            PanelDrawing.text(PanelDrawing.truncate(people, right - x, f), NSPoint(x: x, y: r.minY + 7), f,
                              colors.people)
        }
    }

    private func drawSimple(_ title: String, _ meta: String) {
        let c = content(); let top = bounds.maxY - Self.headerH
        PanelDrawing.text(title, NSPoint(x: c.minX, y: top - 24), Theme.mono(16, .semibold), Theme.ink)
        PanelDrawing.text(meta, NSPoint(x: c.minX, y: top - 48), Theme.mono(12), Theme.faint)
    }

    // MARK: Components

    /// The page header: the same header as the panels above the Dock
    /// (`PanelDrawing.dockHeader`), with the title at the content's left
    /// edge.
    private func tag(_ label: String, right: String? = nil) {
        PanelDrawing.dockHeader(label, right: right, in: bounds, inset: sideInset)
    }

    /// One dot per page; the current page's dot is amber. A click on a dot
    /// shows its page; a hovered dot is lighter and larger.
    private func drawDots() {
        let n = pages.count, gap = Self.dotGap
        var dx = bounds.midX - CGFloat(n - 1) * gap / 2
        for i in 0..<n {
            let hov = hoveredDot == i && i != index
            let rr: CGFloat = hov ? 3.5 : 3
            (i == index ? Theme.amber : (hov ? Theme.faint : Theme.border)).setFill()
            NSBezierPath(ovalIn: NSRect(x: dx - rr, y: 14 - rr, width: rr * 2, height: rr * 2)).fill()
            if i != index { dotHits.append((NSRect(x: dx - gap / 2, y: 2, width: gap, height: 24), i)) }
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
