import AppKit
import FreeDeskCore

/// What FreeDesk shows on an item while or after one of its actions runs.
enum WidgetItemStatus: Equatable {
    /// The command runs; the item's buttons are disabled.
    case running(actionLabel: String)
    /// The command failed; the message replaces the meta line for a while.
    case failed(String)
}

/// The `list` panel: group headers, and rows with a tag, a title, a meta
/// line, a badge and buttons. A click on a row opens its URL or runs its
/// open action (an action id from `config.json`). With `tagFilter`, a row of
/// filter tags stays above the list. The list scrolls when it is taller than
/// the panel.
final class ListPanelView: NSView, WidgetPanelContent {
    var onOpen: ((ListPanel.Item, URL) -> Void)?
    var onAction: ((ListPanel.Item, WidgetItemAction) -> Void)?
    /// A filter tag was clicked.
    var onFilter: ((String) -> Void)?
    /// True while a scroll gesture runs.
    var onScrollActivity: ((Bool) -> Void)?

    private let scrollView = NSScrollView()
    private let document = ListDocumentView()
    private let filterBar = TagFilterBar()

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = document
        scrollView.frame = bounds
        addSubview(scrollView)
        addSubview(filterBar)
        filterBar.onClick = { [weak self] in self?.onFilter?($0) }
        document.onOpen = { [weak self] in self?.onOpen?($0, $1) }
        document.onAction = { [weak self] in self?.onAction?($0, $1) }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        nc.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func liveScrollStarted() { onScrollActivity?(true) }
    @objc private func liveScrollEnded() { onScrollActivity?(false) }

    /// Sets the items (dismissed items already removed), the status of each
    /// item with a running or failed action, the color of each row tag, and
    /// the tag filter (`nil`: every item). `panel` is the whole list; the
    /// view leaves out the items the filter does not select.
    func show(_ panel: ListPanel, configured: Set<String>, dismissEnabled: Bool, status: [String: WidgetItemStatus],
              tagColors: [String: NSColor] = [:], filter: String? = nil) {
        let active = panel.activeFilter(filter)
        document.panel = panel.filtered(byTag: active)
        document.tagColumnWidth = ListDocumentView.tagColumnWidth(panel.tags)
        document.tagColors = tagColors
        document.configured = configured
        document.dismissEnabled = dismissEnabled
        document.status = status
        filterBar.tags = panel.tagFilter ? panel.tags : []
        filterBar.colors = tagColors
        filterBar.selected = active
        needsLayout = true
        layoutDocument()
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        filterBar.height(width: width) + document.contentHeight(width: width)
    }

    override func layout() {
        super.layout()
        layoutDocument()
    }

    private func layoutDocument() {
        let barH = filterBar.height(width: bounds.width)
        // Not flipped: the bar is at the top of the view.
        filterBar.frame = NSRect(x: 0, y: bounds.height - barH, width: bounds.width, height: barH)
        filterBar.isHidden = barH == 0
        filterBar.needsDisplay = true
        scrollView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - barH))
        let w = scrollView.contentSize.width
        let h = max(document.contentHeight(width: w), scrollView.contentSize.height)
        document.frame = NSRect(x: 0, y: 0, width: w, height: h)
        document.needsDisplay = true
    }
}

/// The drawn rows of a list panel (flipped: y grows downward).
private final class ListDocumentView: NSView {
    var panel = ListPanel(groups: [])
    /// Action ids that `config.json` defines.
    var configured: Set<String> = []
    var dismissEnabled = false
    var status: [String: WidgetItemStatus] = [:]
    var tagColors: [String: NSColor] = [:]
    /// The width of the tag column at the start of each row; 0 when no item
    /// has a tag. Computed from every tag of the panel, so the column does
    /// not change width when a filter is set.
    var tagColumnWidth: CGFloat = 0
    var onOpen: ((ListPanel.Item, URL) -> Void)?
    var onAction: ((ListPanel.Item, WidgetItemAction) -> Void)?

    override var isFlipped: Bool { true }

    static let tagFont = Theme.mono(9.5)
    static let tagGap: CGFloat = 8
    static let maxTagWidth: CGFloat = 110

    /// The width of the widest tag chip, at most `maxTagWidth`.
    static func tagColumnWidth(_ tags: [String]) -> CGFloat {
        let widest = tags.map { ceil(PanelDrawing.width($0, tagFont)) + 12 }.max() ?? 0
        return min(maxTagWidth, widest)
    }

    private var textX: CGFloat { tagColumnWidth > 0 ? tagColumnWidth + Self.tagGap : 0 }

    static let groupH: CGFloat = 24
    static let padY: CGFloat = 6
    static let titleLine: CGFloat = 16
    static let metaH: CGFloat = 14
    static let buttonH: CGFloat = 20
    static let titleFont = Theme.mono(12)
    static let metaFont = Theme.mono(10)
    static let buttonFont = Theme.mono(11)

    private struct ButtonHit { let rect: NSRect; let item: ListPanel.Item; let action: WidgetItemAction; let enabled: Bool; let tip: String? }
    private var buttons: [ButtonHit] = []
    private var rows: [(rect: NSRect, item: ListPanel.Item)] = []
    private var hoverButton: Int?
    private var hoverRow: String?
    private var trackingArea: NSTrackingArea?

    // MARK: Layout

    private struct Row { let item: ListPanel.Item; let titleLines: [String]; let height: CGFloat; let buttonsWidth: CGFloat }

    private func buttonWidth(_ label: String) -> CGFloat { ceil(PanelDrawing.width(label, Self.buttonFont)) + 14 }

    private func rightWidth(_ item: ListPanel.Item) -> CGFloat {
        var w: CGFloat = 0
        if let b = item.badge { w += ceil(PanelDrawing.width(b.text, Theme.mono(9.5))) + 12 + 6 }
        for a in item.actions { w += buttonWidth(a.label) + 4 }
        return w
    }

    private func layoutRows(width: CGFloat) -> [(title: String?, rows: [Row])] {
        panel.groups.map { g in
            (g.title, g.items.map { item in
                let right = rightWidth(item)
                let titleW = max(80, width - right - 8 - textX)
                let lines = PanelDrawing.wrapped(item.title, width: titleW, font: Self.titleFont, maxLines: 2)
                let hasMeta = !(item.meta ?? "").isEmpty || status[item.id] != nil
                let h = Self.padY * 2 + CGFloat(max(1, lines.count)) * Self.titleLine + (hasMeta ? Self.metaH + 1 : 0)
                return Row(item: item, titleLines: lines, height: max(h, Self.buttonH + Self.padY * 2), buttonsWidth: right)
            })
        }
    }

    func contentHeight(width: CGFloat) -> CGFloat {
        let groups = layoutRows(width: width)
        let count = groups.reduce(0) { $0 + $1.rows.count }
        var h: CGFloat = 0
        if count == 0 { h += 28 }
        for g in groups where !g.rows.isEmpty {
            if g.title != nil { h += Self.groupH }
            h += g.rows.reduce(0) { $0 + $1.height }
        }
        if let note = panel.note, !note.isEmpty {
            h += 10 + CGFloat(PanelDrawing.wrapped(note, width: width, font: Theme.mono(10), maxLines: 6).count) * 14
        }
        return h + 4
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        buttons.removeAll()
        rows.removeAll()
        let w = bounds.width
        var y: CGFloat = 0
        let groups = layoutRows(width: w)
        if groups.allSatisfy({ $0.rows.isEmpty }) {
            PanelDrawing.text(panel.empty ?? "Nothing listed", NSPoint(x: 0, y: y + 6), Theme.mono(12), Theme.faint)
            y += 28
        }
        for g in groups where !g.rows.isEmpty {
            if let title = g.title {
                PanelDrawing.text(title.uppercased(), NSPoint(x: 0, y: y + 8), Theme.mono(10), Theme.faint, kern: 0.8)
                y += Self.groupH
            }
            for (i, row) in g.rows.enumerated() {
                let r = NSRect(x: 0, y: y, width: w, height: row.height)
                drawRow(row, in: r, first: i == 0)
                y += row.height
            }
        }
        if let note = panel.note, !note.isEmpty {
            y += 10
            for line in PanelDrawing.wrapped(note, width: w, font: Theme.mono(10), maxLines: 6) {
                PanelDrawing.text(line, NSPoint(x: 0, y: y), Theme.mono(10), Theme.faint)
                y += 14
            }
        }
    }

    private func drawRow(_ row: Row, in r: NSRect, first: Bool) {
        let item = row.item
        rows.append((r, item))
        if hoverRow == item.id {
            Theme.surface2.setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: -4, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        if !first {
            let sep = NSBezierPath()
            sep.move(to: NSPoint(x: r.minX, y: r.minY + 0.5)); sep.line(to: NSPoint(x: r.maxX, y: r.minY + 0.5))
            sep.lineWidth = 1; Theme.border2.setStroke(); sep.stroke()
        }
        var ty = r.minY + Self.padY
        if let tag = item.tag {
            // The chip is centered on the first title line.
            let font = Self.tagFont
            let text = PanelDrawing.truncate(tag, tagColumnWidth - 12, font)
            let tr = NSRect(x: r.minX, y: ty + (Self.titleLine - 16) / 2, width: tagColumnWidth, height: 16)
            let color = tagColors[tag] ?? Theme.muted
            PanelDrawing.drawChip(text, in: tr, font: font, ink: color, border: color.withAlphaComponent(0.55),
                                  fill: color.withAlphaComponent(0.10))
        }
        let textLeft = r.minX + textX
        for line in row.titleLines {
            PanelDrawing.text(line, NSPoint(x: textLeft, y: ty), Self.titleFont, Theme.ink)
            ty += Self.titleLine
        }
        let st = status[item.id]
        let metaW = r.width - row.buttonsWidth - 8 - textX
        switch st {
        case .failed(let message)?:
            PanelDrawing.text(PanelDrawing.truncate(message, metaW, Self.metaFont), NSPoint(x: textLeft, y: ty + 1), Self.metaFont, Theme.down)
        case .running(let label)?:
            PanelDrawing.text(PanelDrawing.truncate("\(label)…", metaW, Self.metaFont), NSPoint(x: textLeft, y: ty + 1), Self.metaFont, Theme.amber)
        case nil:
            if let meta = item.meta, !meta.isEmpty {
                PanelDrawing.text(PanelDrawing.truncate(meta, metaW, Self.metaFont), NSPoint(x: textLeft, y: ty + 1), Self.metaFont, Theme.faint)
            }
        }

        // Right side: badge, then buttons, centred on the row.
        var x = r.maxX
        let midY = r.midY
        let running: Bool = { if case .running? = st { return true }; return false }()
        for action in item.actions.reversed() {
            let bw = buttonWidth(action.label)
            x -= bw
            let br = NSRect(x: x, y: midY - Self.buttonH / 2, width: bw, height: Self.buttonH)
            let (enabled, tip) = availability(action, running: running)
            let index = buttons.count
            buttons.append(ButtonHit(rect: br, item: item, action: action, enabled: enabled, tip: tip))
            drawButton(action.label, in: br, enabled: enabled, hover: hoverButton == index)
            x -= 4
        }
        if let b = item.badge {
            let font = Theme.mono(9.5)
            let bw = ceil(PanelDrawing.width(b.text, font)) + 12
            x -= bw + 2
            let br = NSRect(x: x, y: midY - 8, width: bw, height: 16)
            let col = PanelDrawing.color(b.level)
            let border = b.level == nil ? Theme.border2 : col.withAlphaComponent(0.6)
            PanelDrawing.drawChip(b.text, in: br, font: font, ink: b.level == nil ? Theme.muted : col, border: border)
        }
    }

    /// Whether a click on the row does something, and the tool tip when it
    /// does not.
    private func rowClick(_ item: ListPanel.Item) -> (enabled: Bool, tip: String?) {
        if item.openURL != nil { return (true, nil) }
        guard let open = item.openActionButton else { return (false, nil) }
        if case .running? = status[item.id] { return (false, "an action of this item is running") }
        return configured.contains(open.id) ? (true, nil) : (false, "\"\(open.id)\" is not defined in the actions of config.json")
    }

    private func availability(_ a: WidgetItemAction, running: Bool) -> (Bool, String?) {
        if running { return (false, "an action of this item is running") }
        switch a.id {
        case WidgetItemAction.outboxId: return (true, nil)
        case WidgetItemAction.dismissId:
            return dismissEnabled ? (true, nil) : (false, "dismissUntilChanged is off for this widget in config.json")
        default:
            return configured.contains(a.id) ? (true, nil) : (false, "\"\(a.id)\" is not defined in the actions of config.json")
        }
    }

    private func drawButton(_ label: String, in r: NSRect, enabled: Bool, hover: Bool) {
        let fill = hover && enabled ? Theme.amber.withAlphaComponent(0.08) : NSColor(hex: 0x1b1b1b)
        fill.setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5); b.lineWidth = 1
        (hover && enabled ? Theme.amber : Theme.border2).setStroke(); b.stroke()
        let ink = enabled ? (hover ? Theme.amber : Theme.ink) : Theme.faint
        let a = NSAttributedString(string: label, attributes: [.font: Self.buttonFont, .foregroundColor: ink])
        let s = a.size()
        a.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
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

    override func mouseMoved(with e: NSEvent) { updateHover(convert(e.locationInWindow, from: nil)) }

    override func mouseExited(with e: NSEvent) {
        hoverButton = nil; hoverRow = nil; toolTip = nil
        NSCursor.arrow.set(); needsDisplay = true
    }

    private func updateHover(_ p: NSPoint) {
        let b = buttons.firstIndex { $0.rect.contains(p) }
        let row = rows.first { $0.rect.contains(p) }?.item
        let click = row.map { rowClick($0) }
        let rowId = b == nil && click?.enabled == true ? row?.id : nil
        if b != hoverButton || rowId != hoverRow {
            hoverButton = b
            hoverRow = rowId
            needsDisplay = true
        }
        toolTip = b.flatMap { buttons[$0].tip } ?? (b == nil ? click?.tip : nil)
        let clickable = (b.map { buttons[$0].enabled } ?? false) || rowId != nil
        (clickable ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let hit = buttons.first(where: { $0.rect.contains(p) }) {
            if hit.enabled { onAction?(hit.item, hit.action) }
            return
        }
        guard let item = rows.first(where: { $0.rect.contains(p) })?.item, rowClick(item).enabled else { return }
        if let url = item.openURL {
            onOpen?(item, url)
        } else if let open = item.openActionButton {
            onAction?(item, open)
        }
    }
}

/// The filter tags above a list (flipped). Each tag is a chip in its color; a
/// click selects it, a click on the selected tag clears the filter. While a
/// filter is set, the other tags are dimmed.
private final class TagFilterBar: NSView {
    var tags: [String] = [] { didSet { if tags != oldValue { needsDisplay = true } } }
    var colors: [String: NSColor] = [:] { didSet { needsDisplay = true } }
    var selected: String? { didSet { if selected != oldValue { needsDisplay = true } } }
    var onClick: ((String) -> Void)?

    override var isFlipped: Bool { true }

    static let font = Theme.mono(10)
    static let chipH: CGFloat = 20
    static let gap: CGFloat = 6
    static let rowGap: CGFloat = 6
    /// Space between the last chip row and the list.
    static let bottom: CGFloat = 8

    private var hits: [(rect: NSRect, tag: String)] = []
    private var hover: String?
    private var trackingArea: NSTrackingArea?

    private static func chipWidth(_ tag: String) -> CGFloat { ceil(PanelDrawing.width(tag, font)) + 18 }

    /// The chip rectangles at `width`, wrapped onto more rows when needed.
    private func layoutChips(width: CGFloat) -> [(rect: NSRect, tag: String)] {
        var out: [(NSRect, String)] = []
        var x: CGFloat = 0, y: CGFloat = 0
        for tag in tags {
            let w = min(Self.chipWidth(tag), width)
            if x > 0 && x + w > width { x = 0; y += Self.chipH + Self.rowGap }
            out.append((NSRect(x: x, y: y, width: w, height: Self.chipH), tag))
            x += w + Self.gap
        }
        return out
    }

    func height(width: CGFloat) -> CGFloat {
        guard let last = layoutChips(width: width).last else { return 0 }
        return last.rect.maxY + Self.bottom
    }

    override func draw(_ dirtyRect: NSRect) {
        hits = layoutChips(width: bounds.width)
        for (r, tag) in hits {
            let color = colors[tag] ?? Theme.muted
            let isSelected = selected == tag
            let dimmed = selected != nil && !isSelected
            let hovering = hover == tag
            let ink = dimmed && !hovering ? color.withAlphaComponent(0.5) : color
            let border = isSelected || hovering ? color : color.withAlphaComponent(dimmed ? 0.25 : 0.5)
            let fill = isSelected ? color.withAlphaComponent(0.22) : (hovering ? color.withAlphaComponent(0.10) : nil)
            let text = PanelDrawing.truncate(tag, r.width - 12, Self.font)
            PanelDrawing.drawChip(text, in: r.insetBy(dx: 0.5, dy: 0.5), font: Self.font, ink: ink, border: border, fill: fill)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    private func tag(at p: NSPoint) -> String? { hits.first { $0.rect.contains(p) }?.tag }

    override func mouseMoved(with e: NSEvent) {
        let t = tag(at: convert(e.locationInWindow, from: nil))
        if t != hover { hover = t; needsDisplay = true }
        toolTip = t.map { selected == $0 ? "Show every item" : "Show only \($0)" }
        (t == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
    }

    override func mouseExited(with e: NSEvent) {
        hover = nil; toolTip = nil; needsDisplay = true
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        if let t = tag(at: convert(event.locationInWindow, from: nil)) { onClick?(t) }
    }
}
