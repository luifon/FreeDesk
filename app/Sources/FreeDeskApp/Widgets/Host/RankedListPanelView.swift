import AppKit
import FreeDeskCore

/// The `ranked-list` panel: an optional brief, a caption, and a scrolling list
/// of items with up and down votes, a reason strip for down votes, the
/// opened mark and the item's meta line. This is the notch news page; the
/// drawing is the same as before the widget format.
///
/// The view only reports what the person clicked; `WidgetPanelBinder`
/// records it and sets the new state.
final class RankedListPanelView: NSView, WidgetPanelContent {
    // MARK: Data

    private(set) var widgetId: String = ""
    private(set) var panel = RankedListPanel(items: [])
    private var asOf: Date?
    private(set) var votes: [String: RankedVote] = [:]
    private var opened: Set<String> = []

    /// Sets the data. The scroll position stays unless the producer published
    /// a different document (another `asOf`).
    func show(widgetId: String, panel: RankedListPanel, asOf: Date?, votes: [String: RankedVote], opened: Set<String>) {
        if widgetId != self.widgetId || asOf != self.asOf { scroll = 0 }
        self.widgetId = widgetId
        self.panel = panel
        self.asOf = asOf
        self.votes = votes
        self.opened = opened
        if let r = reasonRowID, !panel.items.contains(where: { $0.id == r }) { reasonRowID = nil }
        needsDisplay = true
    }

    /// Back to the top of the list (the notch does this when its page is
    /// shown again).
    func resetScroll() {
        scroll = 0
        needsDisplay = true
    }

    /// The one row showing the reason chips instead of its meta line.
    var reasonRowID: String? { didSet { if reasonRowID != oldValue { hoveredReasonKey = nil; needsDisplay = true } } }

    // MARK: Callbacks

    /// `(itemId, direction)`: 1 up, -1 down.
    var onVote: ((String, Int) -> Void)?
    /// `(itemId, reasonKey)`: a chip in the reason strip was picked.
    var onReason: ((String, String) -> Void)?
    /// The person clicked the reason shown in a row, to change it.
    var onReasonEdit: ((String) -> Void)?
    /// A click on nothing while the reason strip is open.
    var onReasonDismiss: (() -> Void)?
    /// A headline was clicked.
    var onOpen: ((String, URL) -> Void)?
    /// True while a scroll gesture (or its momentum) runs.
    var onScrollActivity: ((Bool) -> Void)?

    // MARK: Metrics (unchanged from the notch news page)

    static let briefPadX: CGFloat = 12
    static let briefPadY: CGFloat = 10
    static let briefLine: CGFloat = 16
    /// A line holds about 49 characters at 12-point mono in a 358-point tile,
    /// so this cap is about 80 words; past it the brief ends with `…`.
    static let briefMaxLines = 12
    static let briefMinLines = 3
    static let labelH: CGFloat = 24        // caption and its divider
    static let viewportH: CGFloat = 292    // about 5 rows before scrolling
    static let minViewportH: CGFloat = 208 // at least 4 rows, whatever the brief takes
    static let padY: CGFloat = 9
    static let titleLine: CGFloat = 17
    static let titleMaxLines = 2
    static let rankW: CGFloat = 22
    static let sublineH: CGFloat = 14
    static let voteSize: CGFloat = 28
    static let voteGap: CGFloat = 2
    static let reasonFont: CGFloat = 9
    static let reasonPadX: CGFloat = 5
    static let reasonGap: CGFloat = 4
    static let readDotSize: CGFloat = 4
    /// Space below the list (above the page dots in the notch).
    static let bottomGap: CGFloat = 4

    func preferredHeight(width: CGFloat) -> CGFloat {
        let brief = Self.briefTileHeight(panel.brief, width: width)
        return brief + (brief > 0 ? 12 : 0) + Self.labelH + Self.viewportH
    }

    static func briefTileHeight(_ brief: String?, width: CGFloat) -> CGFloat {
        guard let brief, !brief.isEmpty else { return 0 }
        let lines = PanelDrawing.wrapped(brief, width: width - briefPadX * 2, font: Theme.mono(12), maxLines: briefMaxLines)
        return briefPadY * 2 + CGFloat(max(1, lines.count)) * briefLine
    }

    // MARK: State

    private var rowHits: [(rect: NSRect, id: String)] = []
    private var openHits: [(rect: NSRect, id: String, url: URL)] = []
    private var voteHits: [(rect: NSRect, id: String, direction: Int)] = []
    private var reasonHits: [(rect: NSRect, id: String, key: String)] = []
    private var reasonEditHits: [(rect: NSRect, id: String)] = []
    private var hoveredID: String?
    private var hoveredReasonKey: String?
    private var hoveredReasonEditID: String?

    private var scroll: CGFloat = 0
    private var contentH: CGFloat = 0
    private var viewport: NSRect = .zero
    private enum ScrollAxis { case vertical, horizontal }
    private var scrollAxis: ScrollAxis?
    private var scrollAnchored = false
    private var lastScrollEvent: Date = .distantPast
    private var scrollActive = false
    private var scrollEndWork: DispatchWorkItem?
    private var scrollFadeUntil: Date?
    private var fadeTimer: Timer?
    private var moveTA: NSTrackingArea?

    override var isFlipped: Bool { false }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = moveTA { removeTrackingArea(t) }
        let m = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways],
                               owner: self, userInfo: nil)
        addTrackingArea(m)
        moveTA = m
    }

    override func mouseExited(with e: NSEvent) {
        // Leaving drops row hover, not the reason strip: the person may be
        // reaching for the free-text editor.
        hoveredID = nil; hoveredReasonKey = nil; hoveredReasonEditID = nil
        NSCursor.arrow.set(); needsDisplay = true
    }

    override func mouseMoved(with e: NSEvent) { updateHover(at: convert(e.locationInWindow, from: nil)) }

    private func updateHover(at p: NSPoint) {
        let id = rowHits.first(where: { $0.rect.contains(p) })?.id
        if id != hoveredID { hoveredID = id; needsDisplay = true }
        let key = reasonHits.first(where: { $0.rect.contains(p) })?.key
        if key != hoveredReasonKey { hoveredReasonKey = key; needsDisplay = true }
        let edit = reasonEditHits.first(where: { $0.rect.contains(p) })?.id
        if edit != hoveredReasonEditID { hoveredReasonEditID = edit; needsDisplay = true }
        let clickable = key != nil || edit != nil || openHits.contains { $0.rect.contains(p) }
            || voteHits.contains { $0.rect.contains(p) }
        (clickable ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // Votes and chips sit inside a row, so they win over the row's open
        // target.
        if let v = voteHits.first(where: { $0.rect.contains(p) }) { onVote?(v.id, v.direction); return }
        if let c = reasonHits.first(where: { $0.rect.contains(p) }) { onReason?(c.id, c.key); return }
        if let e = reasonEditHits.first(where: { $0.rect.contains(p) }) { onReasonEdit?(e.id); return }
        if let hit = openHits.first(where: { $0.rect.contains(p) }) { onOpen?(hit.id, hit.url); return }
        surroundingClicked()
    }

    func surroundingClicked() {
        if reasonRowID != nil { onReasonDismiss?() }
    }

    // MARK: Scrolling

    override func scrollWheel(with e: NSEvent) {
        guard viewport.height > 0 else { super.scrollWheel(with: e); return }
        // A gesture begins on `.began`, or, for a mouse wheel (no phase), after
        // a pause long enough to count as a new gesture.
        let isNewGesture = e.phase.contains(.began)
            || (e.phase.isEmpty && e.momentumPhase.isEmpty && Date().timeIntervalSince(lastScrollEvent) > 0.25)
        if isNewGesture {
            scrollAxis = nil
            scrollAnchored = viewport.contains(convert(e.locationInWindow, from: nil))
        }
        lastScrollEvent = Date()
        guard scrollAnchored else { super.scrollWheel(with: e); return }

        var dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        if !e.hasPreciseScrollingDeltas { dx *= 10; dy *= 10 }
        if scrollAxis == nil && (abs(dx) > 1 || abs(dy) > 1) {
            scrollAxis = abs(dy) >= abs(dx) ? .vertical : .horizontal
        }
        // Sideways gestures are ignored; the axis lock keeps a diagonal swipe
        // out of the list.
        guard scrollAxis == .vertical else { return }

        beginScrollActivity()
        let maxOffset = max(0, contentH - viewport.height)
        let next = min(max(0, scroll - dy), maxOffset)
        if next != scroll {
            scroll = next
            updateHover(at: convert(e.locationInWindow, from: nil))
            needsDisplay = true
        }
        showScrollIndicator()
        scheduleScrollEnd()
    }

    private func beginScrollActivity() {
        guard !scrollActive else { return }
        scrollActive = true
        onScrollActivity?(true)
    }

    /// Momentum arrives in bursts; a short pause is the end of a gesture for
    /// trackpads and wheels alike.
    private func scheduleScrollEnd() {
        scrollEndWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.scrollActive else { return }
            self.scrollActive = false
            self.onScrollActivity?(false)
        }
        scrollEndWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    private func showScrollIndicator() {
        scrollFadeUntil = Date().addingTimeInterval(0.6)
        guard fadeTimer == nil else { return }
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if let until = self.scrollFadeUntil, Date() < until { self.needsDisplay = true; return }
            t.invalidate(); self.fadeTimer = nil; self.scrollFadeUntil = nil; self.needsDisplay = true
        }
    }

    private func scrollIndicatorAlpha() -> CGFloat {
        guard let until = scrollFadeUntil else { return 0 }
        let left = until.timeIntervalSinceNow
        return left <= 0 ? 0 : min(1, CGFloat(left / 0.25))
    }

    // MARK: Draw

    private struct Row {
        let item: RankedListPanel.Item
        let titleLines: [String]
        var height: CGFloat {
            RankedListPanelView.padY * 2 + CGFloat(titleLines.count) * RankedListPanelView.titleLine
                + 3 + RankedListPanelView.sublineH
        }
    }

    private func rows(width: CGFloat) -> [Row] {
        let titleW = width - Self.rankW - (Self.voteSize * 2 + Self.voteGap) - 12
        let font = Theme.mono(12.5, .semibold)
        return panel.items.map {
            Row(item: $0, titleLines: PanelDrawing.wrapped($0.title, width: titleW, font: font, maxLines: Self.titleMaxLines))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        rowHits.removeAll(); openHits.removeAll(); voteHits.removeAll()
        reasonHits.removeAll(); reasonEditHits.removeAll()
        let c = bounds
        var top = bounds.maxY

        // The brief is always visible and never scrolls. When the frame is
        // shorter than asked (a small screen), the brief gives up lines so
        // the list keeps its minimum height.
        if let brief = panel.brief, !brief.isEmpty {
            let headroom = top - 12 - Self.labelH - Self.bottomGap - Self.minViewportH - Self.briefPadY * 2
            let allowed = max(Self.briefMinLines, min(Self.briefMaxLines, Int(floor(headroom / Self.briefLine))))
            let lines = PanelDrawing.wrapped(brief, width: c.width - Self.briefPadX * 2, font: Theme.mono(12), maxLines: allowed)
            let h = Self.briefPadY * 2 + CGFloat(lines.count) * Self.briefLine
            let r = NSRect(x: c.minX, y: top - h, width: c.width, height: h)
            PanelDrawing.tile(r)
            var ty = r.maxY - Self.briefPadY - Self.briefLine
            for line in lines {
                PanelDrawing.text(line, NSPoint(x: r.minX + Self.briefPadX, y: ty), Theme.mono(12), Theme.ink)
                ty -= Self.briefLine
            }
            top = r.minY - 12
        }

        if let caption = panel.caption, !caption.isEmpty {
            PanelDrawing.text(caption, NSPoint(x: c.minX, y: top - 15), Theme.mono(9, .semibold), Theme.faint, kern: 1.3)
        }
        let divY = top - Self.labelH + 2
        let d = NSBezierPath()
        d.move(to: NSPoint(x: c.minX, y: divY)); d.line(to: NSPoint(x: c.maxX, y: divY)); d.lineWidth = 1
        Theme.border.setStroke(); d.stroke()

        let vp = NSRect(x: c.minX, y: Self.bottomGap, width: c.width, height: max(0, divY - 9 - Self.bottomGap))
        viewport = vp
        guard vp.height > 0 else { return }

        if panel.items.isEmpty {
            PanelDrawing.text("Nothing ranked yet", NSPoint(x: c.minX, y: vp.maxY - 22), Theme.mono(13), Theme.faint)
            contentH = 0
            return
        }

        let rows = rows(width: vp.width)
        contentH = rows.reduce(0) { $0 + $1.height }
        scroll = min(max(0, scroll), max(0, contentH - vp.height))

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: vp).setClip()
        var offset: CGFloat = 0
        for (i, row) in rows.enumerated() {
            let r = NSRect(x: vp.minX, y: vp.maxY + scroll - offset - row.height, width: vp.width, height: row.height)
            offset += row.height
            guard r.maxY > vp.minY && r.minY < vp.maxY else { continue }
            drawRow(row, r, rank: i + 1, state: votes[row.item.id] ?? .none,
                    read: opened.contains(row.item.id), last: i == rows.count - 1, clip: vp)
        }
        NSGraphicsContext.restoreGraphicsState()
        drawScrollAffordances(vp)
    }

    private func drawRow(_ row: Row, _ r: NSRect, rank: Int, state: RankedVote, read: Bool, last: Bool, clip: NSRect) {
        let id = row.item.id
        let hovered = hoveredID == id
        if hovered {
            Theme.surface2.setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 0, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        if !last {
            let sep = NSBezierPath()
            sep.move(to: NSPoint(x: r.minX, y: r.minY + 0.5)); sep.line(to: NSPoint(x: r.maxX, y: r.minY + 0.5))
            sep.lineWidth = 1; Theme.border.setStroke(); sep.stroke()
        }

        let firstLineY = r.maxY - Self.padY - Self.titleLine
        let rk = NSAttributedString(string: "\(rank)", attributes: [.font: Theme.mono(10), .foregroundColor: Theme.faint])
        rk.draw(at: NSPoint(x: r.minX + Self.rankW - 4 - rk.size().width, y: firstLineY + 2))
        // Opened: a dot left of the rank. The headline keeps its full weight.
        if read {
            let d = Self.readDotSize
            Theme.faint.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.minX, y: firstLineY + 7 - d / 2, width: d, height: d)).fill()
        }

        // A down-voted headline fades but keeps its place, so the list does not
        // move under the pointer.
        let titleInk = state.vote == -1 ? Theme.ink.withAlphaComponent(0.55) : Theme.ink
        let x = r.minX + Self.rankW
        var ty = firstLineY
        for line in row.titleLines {
            PanelDrawing.text(line, NSPoint(x: x, y: ty), Theme.mono(12.5, .semibold), titleInk)
            ty -= Self.titleLine
        }

        // Vote buttons: fixed squares at the right edge.
        let vy = r.midY - Self.voteSize / 2
        let downR = NSRect(x: r.maxX - Self.voteSize, y: vy, width: Self.voteSize, height: Self.voteSize)
        let upR = NSRect(x: downR.minX - Self.voteGap - Self.voteSize, y: vy, width: Self.voteSize, height: Self.voteSize)
        drawVote(upR, up: true, active: state.vote == 1, rowHovered: hovered)
        drawVote(downR, up: false, active: state.vote == -1, rowHovered: hovered)

        let sy = r.minY + Self.padY
        let metaMaxX = upR.minX - 4
        if reasonRowID == id && !panel.reasons.isEmpty {
            drawReasonStrip(id: id, x: x, y: sy, maxX: metaMaxX, clip: clip)
        } else {
            drawMeta(row, id: id, x: x, y: sy, maxX: metaMaxX, reason: state.reason, downvoted: state.vote == -1, clip: clip)
        }

        // Hit rects are cut to the viewport so a half-visible row cannot be
        // hit where it is not drawn. Votes count only while fully visible.
        rowHits.append((r.intersection(clip), id))
        if clip.contains(upR) { voteHits.append((upR, id, 1)) }
        if clip.contains(downR) { voteHits.append((downR, id, -1)) }
        if let url = row.item.openURL {
            let open = NSRect(x: r.minX, y: r.minY, width: upR.minX - 4 - r.minX, height: r.height)
            openHits.append((open.intersection(clip), id, url))
        }
    }

    /// Source chip · age · the person's reason, if any · why it ranked, as
    /// far as they fit.
    private func drawMeta(_ row: Row, id: String, x: CGFloat, y: CGFloat, maxX: CGFloat,
                          reason: String?, downvoted: Bool, clip: NSRect) {
        var sx = x
        if let src = row.item.source, !src.isEmpty { sx = PanelDrawing.chip(src, at: NSPoint(x: sx, y: y + 1)) + 7 }
        let age = PanelDrawing.relativeAge(row.item.publishedAt)
        if !age.isEmpty {
            PanelDrawing.text(age, NSPoint(x: sx, y: y), Theme.mono(10), Theme.faint)
            sx += PanelDrawing.width(age, Theme.mono(10)) + 10
        }
        // The reason given, or on a down vote without one, "why?". Both open
        // the chip strip again. A key the panel does not list is shown as it
        // is.
        let hasReason = !(reason ?? "").isEmpty
        if (hasReason || downvoted), !panel.reasons.isEmpty, maxX - sx > 30 {
            let font = Theme.mono(9.5)
            let hot = hoveredReasonEditID == id
            let label = hasReason
                ? PanelDrawing.truncate(panel.reasonLabel(reason!).replacingOccurrences(of: "…", with: ""), min(96, maxX - sx - 10), font)
                : "why?"
            let ink: NSColor = hasReason ? Theme.down : (hot ? Theme.ink : Theme.faint)
            let border: NSColor = hasReason
                ? Theme.down.withAlphaComponent(hot ? 0.8 : 0.45)
                : (hot ? Theme.ink : Theme.border)
            let r = PanelDrawing.chipRect(label, at: NSPoint(x: sx, y: y + 1), font: font, padX: 5)
            PanelDrawing.drawChip(label, in: r, font: font, ink: ink, border: border, fill: hot ? Theme.surface2 : nil)
            if clip.contains(r) { reasonEditHits.append((r, id)) }
            sx = r.maxX + 7
        }
        if let why = row.item.why, !why.isEmpty {
            let avail = maxX - sx
            if avail > 48 { PanelDrawing.text(PanelDrawing.truncate(why, avail, Theme.mono(10)), NSPoint(x: sx, y: y), Theme.mono(10), Theme.faint) }
        }
    }

    /// The meta line is replaced by the chip strip in place, so the row keeps
    /// its height.
    private func drawReasonStrip(id: String, x: CGFloat, y: CGFloat, maxX: CGFloat, clip: NSRect) {
        let font = Theme.mono(Self.reasonFont)
        var sx = x
        for reason in panel.reasons {
            let r = PanelDrawing.chipRect(reason.label, at: NSPoint(x: sx, y: y + 1), font: font, padX: Self.reasonPadX)
            guard r.maxX <= maxX else { break }
            let hot = hoveredReasonKey == reason.key
            PanelDrawing.drawChip(reason.label, in: r, font: font, ink: hot ? Theme.ink : Theme.faint,
                                  border: hot ? Theme.ink : Theme.border, fill: hot ? Theme.surface2 : nil)
            if clip.contains(r) { reasonHits.append((r, id, reason.key)) }
            sx = r.maxX + Self.reasonGap
        }
    }

    private func drawVote(_ r: NSRect, up: Bool, active: Bool, rowHovered: Bool) {
        let color = up ? Theme.amber : Theme.down
        if active {
            let box = r.insetBy(dx: 3, dy: 3)
            color.withAlphaComponent(0.14).setFill(); NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).fill()
            let b = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7); b.lineWidth = 1
            color.withAlphaComponent(0.4).setStroke(); b.stroke()
        }
        let ink = active ? color : Theme.faint.withAlphaComponent(rowHovered ? 1 : 0.35)
        let g = NSAttributedString(string: up ? "▲" : "▼", attributes: [.font: Theme.mono(10), .foregroundColor: ink])
        let sz = g.size()
        g.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
    }

    /// A thin scroll bar while a gesture runs, and a fade at each edge that
    /// has more list beyond it.
    private func drawScrollAffordances(_ vp: NSRect) {
        guard contentH > vp.height else { return }
        let alpha = scrollIndicatorAlpha()
        if alpha > 0 {
            let thumbH = max(24, vp.height * vp.height / contentH)
            let t = scroll / max(1, contentH - vp.height)
            let y = vp.maxY - thumbH - t * (vp.height - thumbH)
            Theme.faint.withAlphaComponent(alpha * 0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: vp.maxX - 2, y: y, width: 2, height: thumbH), xRadius: 1, yRadius: 1).fill()
        }
        guard let g = NSGradient(starting: Theme.bg.withAlphaComponent(0), ending: Theme.bg) else { return }
        if scroll < contentH - vp.height - 0.5 {
            g.draw(in: NSRect(x: vp.minX, y: vp.minY, width: vp.width, height: 12), angle: 270)
        }
        if scroll > 0.5 {
            g.draw(in: NSRect(x: vp.minX, y: vp.maxY - 12, width: vp.width, height: 12), angle: 90)
        }
    }
}
