import AppKit
import FreeDeskCore

/// What FreeDesk shows on an item while or after one of its actions runs.
enum WidgetItemStatus: Equatable {
    /// The command runs; the item's buttons are disabled.
    case running(actionLabel: String)
    /// The command failed; the message replaces the meta line for a while.
    case failed(String)
}

/// The `list` panel: group headers, and rows with a title, a meta line, a
/// badge and buttons. A click on a row opens its URL or runs its open action
/// (an action id from `config.json`). The list scrolls when it is taller than
/// the panel.
final class ListPanelView: NSView, WidgetPanelContent {
    var onOpen: ((ListPanel.Item, URL) -> Void)?
    var onAction: ((ListPanel.Item, WidgetItemAction) -> Void)?
    /// True while a scroll gesture runs.
    var onScrollActivity: ((Bool) -> Void)?

    private let scrollView = NSScrollView()
    private let document = ListDocumentView()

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
        scrollView.autoresizingMask = [.width, .height]
        scrollView.frame = bounds
        addSubview(scrollView)
        document.onOpen = { [weak self] in self?.onOpen?($0, $1) }
        document.onAction = { [weak self] in self?.onAction?($0, $1) }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        nc.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func liveScrollStarted() { onScrollActivity?(true) }
    @objc private func liveScrollEnded() { onScrollActivity?(false) }

    /// Sets the items (dismissed items already removed) and the status of
    /// each item with a running or failed action.
    func show(_ panel: ListPanel, configured: Set<String>, dismissEnabled: Bool, status: [String: WidgetItemStatus]) {
        document.panel = panel
        document.configured = configured
        document.dismissEnabled = dismissEnabled
        document.status = status
        layoutDocument()
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        document.contentHeight(width: width)
    }

    override func layout() {
        super.layout()
        layoutDocument()
    }

    private func layoutDocument() {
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
    var onOpen: ((ListPanel.Item, URL) -> Void)?
    var onAction: ((ListPanel.Item, WidgetItemAction) -> Void)?

    override var isFlipped: Bool { true }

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
                let titleW = max(80, width - right - 8)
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
        for line in row.titleLines {
            PanelDrawing.text(line, NSPoint(x: r.minX, y: ty), Self.titleFont, Theme.ink)
            ty += Self.titleLine
        }
        let st = status[item.id]
        let metaW = r.width - row.buttonsWidth - 8
        switch st {
        case .failed(let message)?:
            PanelDrawing.text(PanelDrawing.truncate(message, metaW, Self.metaFont), NSPoint(x: r.minX, y: ty + 1), Self.metaFont, Theme.down)
        case .running(let label)?:
            PanelDrawing.text(PanelDrawing.truncate("\(label)…", metaW, Self.metaFont), NSPoint(x: r.minX, y: ty + 1), Self.metaFont, Theme.amber)
        case nil:
            if let meta = item.meta, !meta.isEmpty {
                PanelDrawing.text(PanelDrawing.truncate(meta, metaW, Self.metaFont), NSPoint(x: r.minX, y: ty + 1), Self.metaFont, Theme.faint)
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
