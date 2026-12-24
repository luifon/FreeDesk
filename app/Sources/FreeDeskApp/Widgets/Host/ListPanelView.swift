import AppKit
import FreeDeskCore

/// What FreeDesk shows on an item while or after one of its actions runs.
enum WidgetItemStatus: Equatable {
    /// The command runs; the item's buttons are disabled.
    case running(actionLabel: String)
    /// The command failed; the message replaces the meta line for a while.
    case failed(String)
}

/// The `list` panel: group headers and the items in one of two styles.
/// `rows`: rows with a tag, a title, a meta line, a badge and buttons; a
/// click on a row opens its URL or runs its open action (an action id from
/// `config.json`). `cards`: one full-width card per item (`ListCardLayout`);
/// a click on a card shows or hides its body, and an expanded card has an
/// "Open" button for the open target. Cards stay expanded while this view
/// lives (one open Dock panel) or until `panelClosed()`. With `tagFilter`, a
/// row of filter tags stays above the list. The list scrolls when it is
/// taller than the panel.
final class ListPanelView: NSView, WidgetPanelContent {
    var onOpen: ((ListPanel.Item, URL) -> Void)?
    var onAction: ((ListPanel.Item, WidgetItemAction) -> Void)?
    /// Save in an inline editor: run the action for the item (with the
    /// version the editor opened with) and the edited values.
    var onEditSave: ((ListPanel.Item, WidgetItemAction, [String: String]) -> Void)?
    /// A filter tag was clicked.
    var onFilter: ((String) -> Void)?
    /// A panel button (version 1.4 `actions`) was clicked.
    var onPanelAction: ((WidgetItemAction) -> Void)?
    /// True while a scroll gesture runs.
    var onScrollActivity: ((Bool) -> Void)?
    /// A card was expanded or collapsed: the content height changed.
    var onContentHeightChanged: (() -> Void)?

    var style: ListPanel.Style { document.panel.style }

    private let scrollView = OverlayScrollView()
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
        filterBar.onButton = { [weak self] in self?.onPanelAction?($0) }
        document.onOpen = { [weak self] in self?.onOpen?($0, $1) }
        document.onAction = { [weak self] item, action in
            guard let self else { return }
            // A button with an editor opens it; Save runs the action.
            if let session = ItemEditSession(item: item, action: action) {
                self.document.openEditor(session)
                self.layoutDocument()
                self.onContentHeightChanged?()
                return
            }
            self.onAction?(item, action)
        }
        document.onEditSave = { [weak self] item, action, fields in self?.onEditSave?(item, action, fields) }
        document.onEditorClosed = { [weak self] in
            guard let self else { return }
            self.layoutDocument()
            self.onContentHeightChanged?()
        }
        document.onGroupToggle = { [weak self] in
            guard let self else { return }
            self.layoutDocument()
            self.onContentHeightChanged?()
        }
        document.onToggle = { [weak self] id in
            guard let self else { return }
            self.document.expanded = ListPanel.toggledExpansion(self.document.expanded, clicked: id)
            self.layoutDocument()
            self.onContentHeightChanged?()
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        nc.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        nc.addObserver(self, selector: #selector(foldingChanged), name: GroupFoldingStore.changed, object: nil)
    }

    @objc private func foldingChanged(_ note: Notification) { document.reloadFolding(note.object as? String) }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func liveScrollStarted() { onScrollActivity?(true) }
    @objc private func liveScrollEnded() { onScrollActivity?(false) }

    /// Sets the items (dismissed items already removed), the status of each
    /// item with a running or failed action, the color of each row tag, and
    /// the tag filter (`nil`: every item). `panel` is the whole list; the
    /// view leaves out the items the filter does not select. `foldingId`:
    /// the widget whose folded groups are remembered (`GroupFoldingStore`);
    /// `nil`: the groups cannot be folded. `foldedByDefault`: group keys.
    func show(_ panel: ListPanel, configured: Set<String>, dismissEnabled: Bool, status: [String: WidgetItemStatus],
              tagColors: [String: NSColor] = [:], filter: String? = nil, foldingId: String? = nil,
              foldedByDefault: Set<String> = []) {
        let active = panel.activeFilter(filter)
        document.setFolding(panel.style == .cards ? foldingId : nil, defaults: foldedByDefault)
        document.panel = panel.filtered(byTag: active)
        document.tagColumnWidth = ListDocumentView.tagColumnWidth(panel.tags)
        document.tagColors = tagColors
        document.configured = configured
        document.dismissEnabled = dismissEnabled
        document.status = status
        filterBar.tags = panel.tagFilter ? panel.tags : []
        filterBar.buttons = panel.actions
        filterBar.colors = tagColors
        filterBar.selected = active
        document.reconcileEditor()
        needsLayout = true
        layoutDocument()
    }

    /// Collapses every card and closes an open editor (the surface that
    /// shows this view closed).
    func panelClosed() {
        let editing = document.closeEditor(notify: false)
        guard !document.expanded.isEmpty || editing else { return }
        document.expanded = []
        layoutDocument()
    }

    /// Esc closes an open editor first.
    func handleCancel() -> Bool {
        guard document.closeEditor(notify: false) else { return false }
        layoutDocument()
        onContentHeightChanged?()
        return true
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
        document.placeEditor()
        document.needsDisplay = true
    }
}

/// Always the overlay scroller. macOS sets the other style on every scroll
/// view when a mouse is connected, also after the panel was laid out; that
/// scroller takes width and cuts the right edge of the cards.
private final class OverlayScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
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
    /// A click on a card (cards style).
    var onToggle: ((String) -> Void)?
    /// The ids of the expanded cards.
    var expanded: Set<String> = [] { didSet { if expanded != oldValue { needsDisplay = true } } }
    var onEditSave: ((ListPanel.Item, WidgetItemAction, [String: String]) -> Void)?
    /// The editor closed by itself (Cancel, or Save on an item that is gone).
    var onEditorClosed: (() -> Void)?

    override var isFlipped: Bool { true }

    // MARK: Folded groups

    /// The widget whose folded groups are remembered; `nil`: no folding. The
    /// full panel is kept for filtering, counts and edit sessions, also when
    /// every group is folded.
    private var foldingId: String?
    private var foldedByDefault = Set<String>()
    private var folding = GroupFolding()
    var onGroupToggle: (() -> Void)?
    private var headers: [(rect: NSRect, key: String)] = []
    private var hoverHeader: String?
    /// The "Show all" button of the line above the groups.
    private var showAllRect: NSRect?
    private var hoverShowAll = false

    func setFolding(_ id: String?, defaults: Set<String>) {
        foldingId = id
        foldedByDefault = defaults
        folding = id.map { GroupFoldingStore.load($0) } ?? GroupFolding()
    }

    private func isFolded(_ group: ListPanel.Group) -> Bool {
        guard foldingId != nil, let key = group.key else { return false }
        return folding.isFolded(key, defaults: foldedByDefault)
    }

    private func visibleItems(_ group: ListPanel.Group) -> [ListPanel.Item] { isFolded(group) ? [] : group.items }

    private var foldedGroups: [ListPanel.Group] { panel.groups.filter { !$0.items.isEmpty && isFolded($0) } }

    /// The height of the line that says how many items are folded; 0 when
    /// none is.
    private var foldedLineHeight: CGFloat { foldedGroups.isEmpty ? 0 : Self.foldedLineH }

    private func changeFolding(_ change: (inout GroupFolding) -> Void) {
        guard let foldingId else { return }
        // `reloadFolding` follows from the store's notification.
        GroupFoldingStore.update(foldingId, change)
    }

    /// The stored state of widget `id` changed, here or on the other surface.
    func reloadFolding(_ id: String?) {
        guard let foldingId, id == foldingId else { return }
        folding = GroupFoldingStore.load(foldingId)
        hoverHeader = nil
        hoverShowAll = false
        hoverRow = nil
        hoverButton = nil
        onGroupToggle?()
    }

    // MARK: Inline editor

    /// The open inline editor (at most one per list).
    private var editorView: ItemEditorView?
    /// True after Save until the action's result arrives.
    private var editorSaved = false

    private func editorHeight(_ item: ListPanel.Item, width: CGFloat) -> CGFloat {
        guard let v = editorView, v.session.itemId == item.id else { return 0 }
        return ItemEditorView.height(v.session, width: width)
    }

    func openEditor(_ session: ItemEditSession) {
        closeEditor(notify: false)
        let v = ItemEditorView(session: session)
        v.onCancel = { [weak self] in self?.closeEditor(notify: true) }
        v.onSave = { [weak self] s in self?.save(s) }
        addSubview(v)
        editorView = v
        needsDisplay = true
    }

    private func save(_ s: ItemEditSession) {
        guard let current = panel.allItems.first(where: { $0.id == s.itemId }) else {
            closeEditor(notify: true)
            return
        }
        editorSaved = true
        editorView?.busy = true
        onEditSave?(s.item(from: current), s.action, s.arguments)
    }

    /// Removes the editor; returns false when none was open.
    @discardableResult
    func closeEditor(notify: Bool) -> Bool {
        guard let v = editorView else { return false }
        v.removeFromSuperview()
        editorView = nil
        editorSaved = false
        needsDisplay = true
        if notify { onEditorClosed?() }
        return true
    }

    /// After new data or a new item status. Before Save, the editor stays
    /// open while its item is listed with the version it opened with. After
    /// Save it stays disabled while the action runs; it closes when the
    /// action succeeded, and opens again for changes when the action failed
    /// and the item did not change. When the item changed (for example the
    /// producer refused the edit because the item changed elsewhere and wrote
    /// the current item), it closes and the card shows the new values.
    func reconcileEditor() {
        guard let v = editorView else { return }
        let st = status[v.session.itemId]
        let running: Bool = { if case .running? = st { return true }; return false }()
        if editorSaved {
            if running { v.busy = true; return }
            if case .failed? = st, v.session.survives(panel) {
                editorSaved = false
                v.busy = false
                return
            }
            closeEditor(notify: false)
            return
        }
        if !v.session.survives(panel) { closeEditor(notify: false) }
    }

    /// The editor's frame in this view, from the same layout as `draw`.
    func placeEditor() {
        guard let v = editorView else { return }
        let w = bounds.width
        var y: CGFloat = 0
        var frame: NSRect?
        if panel.style == .cards {
            if panel.allItems.isEmpty { y += 28 }
            y += foldedLineHeight
            outer: for g in panel.groups where !g.items.isEmpty {
                if g.title != nil { y += Self.groupH }
                if isFolded(g), g.items.contains(where: { $0.id == v.session.itemId }) {
                    // Keep unsaved edits available when the section reopens.
                    v.isHidden = true
                    return
                }
                for item in visibleItems(g) {
                    let l = cardLayout(item, width: w)
                    if let e = l.editor, item.id == v.session.itemId {
                        frame = NSRect(x: e.minX, y: y + e.minY, width: e.width, height: e.height)
                        break outer
                    }
                    y += l.height + ListCardLayout.Metrics.cardGap
                }
            }
        } else {
            let groups = layoutRows(width: w)
            if groups.allSatisfy({ $0.rows.isEmpty }) { y += 28 }
            outer: for g in groups where !g.rows.isEmpty {
                if g.title != nil { y += Self.groupH }
                for row in g.rows {
                    if row.item.id == v.session.itemId, row.editorHeight > 0 {
                        let h = row.editorHeight
                        frame = NSRect(x: textX, y: y + row.height - Self.padY - h, width: max(0, w - textX), height: h)
                        break outer
                    }
                    y += row.height
                }
            }
        }
        guard let frame else {
            closeEditor(notify: true)
            return
        }
        v.isHidden = false
        if v.frame != frame { v.frame = frame }
    }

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
    static let foldedLineH: CGFloat = 26
    static let padY: CGFloat = 6
    static let titleLine: CGFloat = 16
    static let metaH: CGFloat = 14
    static let buttonH: CGFloat = 20
    static let titleFont = Theme.mono(12)
    static let metaFont = Theme.mono(10)
    static let buttonFont = Theme.mono(11)

    /// What a button does: run an action, or open a URL (the "Open" button
    /// of an expanded card).
    private enum ButtonTarget { case action(WidgetItemAction), url(URL) }
    private struct ButtonHit { let rect: NSRect; let item: ListPanel.Item; let target: ButtonTarget; let enabled: Bool; let tip: String? }
    private var buttons: [ButtonHit] = []
    private var rows: [(rect: NSRect, item: ListPanel.Item)] = []
    private var hoverButton: Int?
    private var hoverRow: String?
    private var trackingArea: NSTrackingArea?

    // MARK: Layout

    /// `baseHeight`: the row without an open editor; `height` adds the
    /// editor's `editorHeight` below it.
    private struct Row {
        let item: ListPanel.Item; let titleLines: [String]; let baseHeight: CGFloat; let editorHeight: CGFloat; let buttonsWidth: CGFloat
        var height: CGFloat { baseHeight + editorHeight }
    }

    private func buttonWidth(_ label: String) -> CGFloat { ceil(PanelDrawing.width(label, Self.buttonFont)) + 14 }

    private func rightWidth(_ item: ListPanel.Item) -> CGFloat {
        var w: CGFloat = 0
        if let b = item.badge { w += ceil(PanelDrawing.width(b.text, Theme.mono(9.5))) + 12 + 6 }
        for a in item.actions { w += buttonWidth(a.label) + 4 }
        return w
    }

    private func layoutRows(width: CGFloat) -> [(title: String?, detail: String?, rows: [Row])] {
        panel.groups.map { g in
            (g.title, g.detail, g.items.map { item in
                let right = rightWidth(item)
                let titleW = max(80, width - right - 8 - textX)
                let lines = PanelDrawing.wrapped(item.title, width: titleW, font: Self.titleFont, maxLines: 2)
                let hasMeta = !(item.meta ?? "").isEmpty || status[item.id] != nil
                let h = Self.padY * 2 + CGFloat(max(1, lines.count)) * Self.titleLine + (hasMeta ? Self.metaH + 1 : 0)
                return Row(item: item, titleLines: lines, baseHeight: max(h, Self.buttonH + Self.padY * 2),
                           editorHeight: editorHeight(item, width: max(0, width - textX)), buttonsWidth: right)
            })
        }
    }

    func contentHeight(width: CGFloat) -> CGFloat {
        if panel.style == .cards { return cardsHeight(width: width) }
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
        headers.removeAll()
        showAllRect = nil
        rows.removeAll()
        if panel.style == .cards { drawCards(); return }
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
                if let detail = g.detail {
                    let x = ceil(PanelDrawing.width(title.uppercased(), Theme.mono(10), kern: 0.8)) + 10
                    PanelDrawing.text(detail, NSPoint(x: x, y: y + 8), Theme.mono(10), Theme.faint)
                }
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
        let midY = r.minY + row.baseHeight / 2
        let running: Bool = { if case .running? = st { return true }; return false }()
        for action in item.actions.reversed() {
            let bw = buttonWidth(action.label)
            x -= bw
            let br = NSRect(x: x, y: midY - Self.buttonH / 2, width: bw, height: Self.buttonH)
            let (enabled, tip) = availability(action, running: running)
            let index = buttons.count
            buttons.append(ButtonHit(rect: br, item: item, target: .action(action), enabled: enabled, tip: tip))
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
        if panel.style == .cards { return (true, nil) }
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

    // MARK: Cards style

    static let cardTitleFont = Theme.mono(12)
    static let cardMetaFont = Theme.mono(10.5)
    static let cardChipFont = Theme.mono(10)
    static let cardBodyFont = Theme.mono(11)
    static let cardButtonFont = Theme.mono(10.5)

    private static func font(_ f: ListCardLayout.Font) -> NSFont {
        switch f {
        case .title: return cardTitleFont
        case .meta: return cardMetaFont
        case .chip: return cardChipFont
        case .body: return cardBodyFont
        case .button: return cardButtonFont
        }
    }

    private static let measure = ListCardLayout.Measure { s, f in PanelDrawing.width(s, font(f)) }

    /// The status text that replaces the meta text while an action runs or
    /// after it failed.
    private func statusText(_ id: String) -> String? {
        switch status[id] {
        case .failed(let message)?: return message
        case .running(let label)?: return "\(label)…"
        case nil: return nil
        }
    }

    private func cardLayout(_ item: ListPanel.Item, width: CGFloat) -> ListCardLayout {
        ListCardLayout.card(item, width: width, expanded: expanded.contains(item.id), infoText: statusText(item.id),
                            emptyBody: panel.bodyEmpty ?? ListPanel.defaultBodyEmpty,
                            editorHeight: editorHeight(item, width: max(40, width - ListCardLayout.contentX - ListCardLayout.Metrics.padX)),
                            measure: Self.measure)
    }

    private func cardsHeight(width: CGFloat) -> CGFloat {
        var h: CGFloat = foldedLineHeight
        if panel.allItems.isEmpty { h += 28 }
        for g in panel.groups where !g.items.isEmpty {
            if g.title != nil { h += Self.groupH }
            for item in visibleItems(g) { h += cardLayout(item, width: width).height + ListCardLayout.Metrics.cardGap }
        }
        if let note = panel.note, !note.isEmpty {
            h += 10 + CGFloat(PanelDrawing.wrapped(note, width: width, font: Theme.mono(10), maxLines: 6).count) * 14
        }
        return h + 4
    }

    private func drawCards() {
        let w = bounds.width
        var y: CGFloat = 0
        if panel.allItems.isEmpty {
            PanelDrawing.text(panel.empty ?? "Nothing listed", NSPoint(x: 0, y: y + 6), Theme.mono(12), Theme.faint)
            y += 28
        }
        let folded = foldedGroups
        if !folded.isEmpty { drawFoldedLine(folded, y: y, width: w); y += Self.foldedLineH }
        for g in panel.groups where !g.items.isEmpty {
            if g.title != nil { drawGroupHeader(g, y: y, width: w); y += Self.groupH }
            for item in visibleItems(g) {
                let layout = cardLayout(item, width: w)
                drawCard(item, layout, in: NSRect(x: 0, y: y, width: w, height: layout.height))
                y += layout.height + ListCardLayout.Metrics.cardGap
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

    /// "12 tasks in 2 folded groups" and "Show all", which opens them.
    private func drawFoldedLine(_ folded: [ListPanel.Group], y: CGFloat, width: CGFloat) {
        let count = folded.reduce(0) { $0 + $1.items.count }
        let text = "\(count) task\(count == 1 ? "" : "s") in \(folded.count) folded group\(folded.count == 1 ? "" : "s")"
        PanelDrawing.text(text, NSPoint(x: 0, y: y + 4), Self.cardMetaFont, Theme.muted)
        let label = "Show all"
        let w = ceil(PanelDrawing.width(label, Self.cardButtonFont)) + ListCardLayout.Metrics.buttonPadX * 2
        let r = NSRect(x: width - w, y: y, width: w, height: ListCardLayout.Metrics.buttonH)
        showAllRect = r
        drawCardButton(label, in: r, enabled: true, hover: hoverShowAll)
    }

    /// "TODAY · 3", the days the group holds, and a dashed line to the right
    /// edge (the mock's section line).
    private func drawGroupHeader(_ group: ListPanel.Group, y: CGFloat, width: CGFloat) {
        let title = group.title ?? ""
        let font = Theme.mono(10)
        let interactive = foldingId != nil
        let ink = interactive && hoverHeader == group.key ? Theme.amber : (interactive ? Theme.muted : Theme.faint)
        if interactive, let key = group.key {
            headers.append((NSRect(x: 0, y: y, width: width, height: Self.groupH), key))
            let arrow = NSBezierPath()
            let closed = isFolded(group)
            let mid = y + 14
            arrow.move(to: NSPoint(x: closed ? 4 : 2, y: mid - (closed ? 4 : 2)))
            arrow.line(to: NSPoint(x: closed ? 8 : 6, y: mid + (closed ? 0 : 2)))
            arrow.line(to: NSPoint(x: closed ? 4 : 10, y: mid + (closed ? 4 : -2)))
            arrow.lineWidth = 1.5
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            ink.setStroke()
            arrow.stroke()
        }
        let text = title.uppercased() + (interactive ? " · \(group.items.count)" : "")
        let x: CGFloat = interactive ? 17 : 0
        PanelDrawing.text(text, NSPoint(x: x, y: y + 8), font, ink, kern: 0.8)
        var x0 = x + ceil(PanelDrawing.width(text, font, kern: 0.8)) + 8
        if let detail = group.detail {
            PanelDrawing.text(detail, NSPoint(x: x0 + 2, y: y + 8), font, Theme.faint)
            x0 += ceil(PanelDrawing.width(detail, font)) + 10
        }
        guard x0 < width else { return }
        let line = NSBezierPath()
        let ly = y + 8 + 7.5
        line.move(to: NSPoint(x: x0, y: ly)); line.line(to: NSPoint(x: width, y: ly))
        line.lineWidth = 1
        line.setLineDash([3, 3], count: 2, phase: 0)
        Theme.border2.setStroke(); line.stroke()
    }

    private func drawCard(_ item: ListPanel.Item, _ l: ListCardLayout, in r: NSRect) {
        rows.append((r, item))
        let tagColor = item.tag.map { tagColors[$0] ?? Theme.muted }
        let hover = hoverRow == item.id
        // The border carries the badge's level (warn: urgent, bad: overdue).
        let levelColor = item.badge?.level.map { PanelDrawing.color($0) }
        let radius: CGFloat = 9
        let shape = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        (hover ? Theme.surface2 : Theme.surface).setFill(); shape.fill()
        shape.lineWidth = 1
        let hoverBorder: NSColor = Theme.border2.blended(withFraction: 0.35, of: Theme.muted) ?? Theme.border2
        let border: NSColor = levelColor ?? (hover ? hoverBorder : Theme.border)
        border.setStroke()
        shape.stroke()
        // The colored left edge in the tag's color, drawn over the border's
        // left side and clipped to the card's outer shape.
        if let tagColor {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).addClip()
            tagColor.setFill()
            NSRect(x: r.minX, y: r.minY, width: ListCardLayout.Metrics.edge, height: r.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        let x0 = r.minX + ListCardLayout.contentX
        var ty = r.minY + l.titleY
        for line in l.titleLines {
            PanelDrawing.text(line, NSPoint(x: x0, y: ty), Self.cardTitleFont, Theme.ink)
            ty += ListCardLayout.Metrics.titleLine
        }

        let st = status[item.id]
        let textColor: NSColor = {
            switch st {
            case .failed?: return Theme.down
            case .running?: return Theme.amber
            case nil: return Theme.faint
            }
        }()
        for piece in l.pieces {
            let pr = piece.rect.offsetBy(dx: r.minX, dy: r.minY)
            switch piece.kind {
            case .tag:
                let c = tagColor ?? Theme.muted
                let text = PanelDrawing.truncate(piece.text, pr.width - ListCardLayout.Metrics.chipPadX * 2, Self.cardChipFont)
                PanelDrawing.drawChip(text, in: pr.insetBy(dx: 0.5, dy: 0.5), font: Self.cardChipFont, ink: c, border: c)
            case .text:
                let text = PanelDrawing.truncate(piece.text, pr.width + 1, Self.cardMetaFont)
                let size = (text as NSString).size(withAttributes: [.font: Self.cardMetaFont])
                PanelDrawing.text(text, NSPoint(x: pr.minX, y: pr.midY - size.height / 2), Self.cardMetaFont, textColor)
            case .badge:
                let text = PanelDrawing.truncate(piece.text, pr.width - ListCardLayout.Metrics.chipPadX * 2, Self.cardChipFont)
                if let level = item.badge?.level {
                    let c = PanelDrawing.color(level)
                    PanelDrawing.drawChip(text, in: pr, font: Self.cardChipFont, ink: Theme.bg, border: c, fill: c)
                } else {
                    PanelDrawing.drawChip(text, in: pr.insetBy(dx: 0.5, dy: 0.5), font: Self.cardChipFont, ink: Theme.muted, border: Theme.border2)
                }
            }
        }

        let running: Bool = { if case .running? = st { return true }; return false }()
        for (action, rect) in zip(item.actions, l.buttons) {
            let br = rect.offsetBy(dx: r.minX, dy: r.minY)
            let (enabled, tip) = availability(action, running: running)
            let index = buttons.count
            buttons.append(ButtonHit(rect: br, item: item, target: .action(action), enabled: enabled, tip: tip))
            drawCardButton(action.label, in: br, enabled: enabled, hover: hoverButton == index)
        }

        guard l.expanded else { return }
        let bodyColor = l.bodyIsEmptyText ? Theme.faint : Theme.muted
        for line in l.bodyLines {
            PanelDrawing.text(line.text, NSPoint(x: x0, y: r.minY + line.y), Self.cardBodyFont, bodyColor)
        }
        if let rect = l.openButton {
            let br = rect.offsetBy(dx: r.minX, dy: r.minY)
            let index = buttons.count
            if let url = item.openURL {
                buttons.append(ButtonHit(rect: br, item: item, target: .url(url), enabled: true, tip: url.absoluteString))
                drawCardButton(ListCardLayout.openLabel, in: br, enabled: true, hover: hoverButton == index)
            } else if let open = item.openActionButton {
                let (enabled, tip) = availability(open, running: running)
                buttons.append(ButtonHit(rect: br, item: item, target: .action(open), enabled: enabled, tip: tip))
                drawCardButton(ListCardLayout.openLabel, in: br, enabled: enabled, hover: hoverButton == index)
            }
        }
    }

    /// The mock's small card button: dark, a thin border, muted text; amber
    /// on hover.
    private func drawCardButton(_ label: String, in r: NSRect, enabled: Bool, hover: Bool) {
        let on = hover && enabled
        let shape = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        (on ? Theme.amber.withAlphaComponent(0.08) : NSColor(hex: 0x1b1b1b)).setFill(); shape.fill()
        shape.lineWidth = 1
        (on ? Theme.amber : Theme.border2).setStroke(); shape.stroke()
        let ink = enabled ? (on ? Theme.amber : Theme.muted) : Theme.faint
        let a = NSAttributedString(string: label, attributes: [.font: Self.cardButtonFont, .foregroundColor: ink])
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
        hoverHeader = nil; hoverShowAll = false; hoverButton = nil; hoverRow = nil; toolTip = nil
        NSCursor.arrow.set(); needsDisplay = true
    }

    private func updateHover(_ p: NSPoint) {
        // The open editor sets its own hover and cursor.
        let header = headers.first { $0.rect.contains(p) }?.key
        if header != hoverHeader { hoverHeader = header; needsDisplay = true }
        let showAll = showAllRect?.contains(p) == true
        if showAll != hoverShowAll { hoverShowAll = showAll; needsDisplay = true }
        if let e = editorView, !e.isHidden, e.frame.contains(p) {
            if hoverButton != nil || hoverRow != nil { hoverButton = nil; hoverRow = nil; needsDisplay = true }
            toolTip = nil
            return
        }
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
        let clickable = header != nil || showAll || (b.map { buttons[$0].enabled } ?? false) || rowId != nil
        (clickable ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let defaults = foldedByDefault
        if showAllRect?.contains(p) == true {
            let keys = foldedGroups.compactMap(\.key)
            changeFolding { $0.open(keys, defaults: defaults) }
            return
        }
        if let hit = headers.first(where: { $0.rect.contains(p) }) {
            changeFolding { $0.toggle(hit.key, defaults: defaults) }
            return
        }
        if let hit = buttons.first(where: { $0.rect.contains(p) }) {
            guard hit.enabled else { return }
            switch hit.target {
            case .action(let a): onAction?(hit.item, a)
            case .url(let url): onOpen?(hit.item, url)
            }
            return
        }
        guard let item = rows.first(where: { $0.rect.contains(p) })?.item, rowClick(item).enabled else { return }
        if panel.style == .cards {
            onToggle?(item.id)
            return
        }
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
    /// The panel's own buttons (version 1.4 `actions`), before the tags.
    var buttons: [WidgetItemAction] = [] { didSet { if buttons != oldValue { needsDisplay = true } } }
    var onButton: ((WidgetItemAction) -> Void)?
    static let buttonFont = Theme.mono(11)
    private var buttonHits: [(rect: NSRect, action: WidgetItemAction)] = []
    private var hoverButton: String?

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
    private static func buttonWidth(_ label: String) -> CGFloat { ceil(PanelDrawing.width(label, buttonFont)) + 20 }

    /// The panel buttons, on the first row from the left.
    private func layoutButtons(width: CGFloat) -> [(rect: NSRect, action: WidgetItemAction)] {
        var x: CGFloat = 0
        return buttons.map { a in
            let w = min(Self.buttonWidth(a.label), width)
            defer { x += w + Self.gap }
            return (NSRect(x: x, y: 0, width: w, height: Self.chipH), a)
        }
    }

    private func layoutChips(width: CGFloat) -> [(rect: NSRect, tag: String)] {
        var out: [(NSRect, String)] = []
        var x: CGFloat = layoutButtons(width: width).last.map { $0.rect.maxX + Self.gap * 2 } ?? 0
        var y: CGFloat = 0
        for tag in tags {
            let w = min(Self.chipWidth(tag), width)
            if x > 0 && x + w > width { x = 0; y += Self.chipH + Self.rowGap }
            out.append((NSRect(x: x, y: y, width: w, height: Self.chipH), tag))
            x += w + Self.gap
        }
        return out
    }

    func height(width: CGFloat) -> CGFloat {
        let bottom = max(layoutChips(width: width).last?.rect.maxY ?? 0, layoutButtons(width: width).last?.rect.maxY ?? 0)
        return bottom > 0 ? bottom + Self.bottom : 0
    }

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
            let s = NSAttributedString(string: a.label, attributes: [.font: Self.buttonFont, .foregroundColor: Theme.amber])
            let size = s.size()
            s.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
        }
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

    private func button(at p: NSPoint) -> WidgetItemAction? { buttonHits.first { $0.rect.contains(p) }?.action }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let b = button(at: p)?.id
        let t = b == nil ? tag(at: p) : nil
        if t != hover || b != hoverButton { hover = t; hoverButton = b; needsDisplay = true }
        toolTip = t.map { selected == $0 ? "Show every item" : "Show only \($0)" }
        (t == nil && b == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
    }

    override func mouseExited(with e: NSEvent) {
        hover = nil; hoverButton = nil; toolTip = nil; needsDisplay = true
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let b = button(at: p) { onButton?(b); return }
        if let t = tag(at: p) { onClick?(t) }
    }
}
