import AppKit
import FreeDeskCore

/// What a tile shows. File-fed widgets map their document's tile to this;
/// built-in widgets (W parts) can give their own content.
enum TileContent: Equatable {
    case text(label: String, value: String, level: WidgetLevel?)
    case metrics([WidgetMetric])
    case icon(glyph: String, label: String, level: WidgetLevel?)
    /// The most pressing item: a label line above "title · detail".
    case item(label: String, title: String, detail: String?, level: WidgetLevel?)
    /// No data, an unusable file, or a tile kind this FreeDesk does not know.
    case message(label: String, value: String, isError: Bool)

    /// The tile of a file-fed widget in `state`.
    static func of(_ state: WidgetFileState?, widgetId: String) -> TileContent {
        switch state ?? .missing {
        case .missing:
            // A gallery widget whose producer is not installed says so.
            if let m = WidgetCatalog.entry(widgetId)?.whenMissing {
                return .message(label: widgetId, value: m.tile, isError: false)
            }
            return .message(label: widgetId, value: "no data", isError: false)
        case .invalid:
            return .message(label: widgetId, value: "file error", isError: true)
        case .valid(let d, _):
            switch d.tile {
            case .text(let label, let value, let level)?: return .text(label: label ?? d.title, value: value, level: level)
            case .metrics(let cells)?: return .metrics(cells)
            case .icon(let glyph, let label, let level)?: return .icon(glyph: glyph, label: label ?? d.title, level: level)
            case .item(let label, let title, let detail, let level)?:
                return .item(label: label ?? d.title, title: title, detail: detail, level: level)
            case .unsupported?, nil: return .text(label: d.title, value: "", level: nil)
            }
        }
    }
}

/// One widget tile in the Dock row (`DockMetrics.itemSize` high, the app
/// icon size).
/// A click is reported through `onClick`; `WidgetHost` decides what it does.
final class WidgetTileView: NSView, PointerHoverSyncing {
    let widgetId: String
    /// The app this tile stands for (`dock.appWidgets`), if any.
    let appBundleId: String?

    var content: TileContent = .message(label: "", value: "", isError: false) {
        didSet { if content != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } }
    }
    /// Text after the label when the data is older than its `staleAfter`.
    var staleAge: String? { didSet { if staleAge != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    /// The tile's panel is open.
    var isOpen = false { didSet { if isOpen != oldValue { needsDisplay = true } } }
    /// The app of an app tile is running (a dot under the tile).
    var isAppRunning = false { didSet { if isAppRunning != oldValue { needsDisplay = true } } }
    /// The display of the Dock that shows the tile (`CGDirectDisplayID`).
    var displayId: UInt32?
    /// A built-in widget draws the tile itself; `content` is not used then.
    var face: TileFace? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    /// A click with the mouse event's time (`NSEvent.timestamp`, seconds
    /// since system start), so the double-click test uses when the button
    /// was pressed, not when the main thread handled the event.
    var onClick: ((WidgetTileView, TimeInterval) -> Void)?
    /// A right click (the Dock shows the app's menu on an app tile).
    var onRightClick: ((NSEvent, NSView) -> Void)?
    /// The tile left its window (the Dock rebuilt its row).
    var onRemoved: ((WidgetTileView) -> Void)?
    /// The tile entered or left a window.
    var onWindowChanged: ((WidgetTileView) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { onRemoved?(self) }
        onWindowChanged?(self)
    }

    static let height: CGFloat = DockMetrics.itemSize
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    init(widgetId: String, appBundleId: String?) {
        self.widgetId = widgetId
        self.appBundleId = appBundleId
        super.init(frame: NSRect(x: 0, y: 0, width: 96, height: Self.height))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: preferredWidth, height: Self.height) }

    static let labelFont = Theme.mono(8.5)
    static let valueFont = Theme.mono(11)

    /// The width of the tile for its content.
    var preferredWidth: CGFloat {
        if let face { return face.tileWidth }
        switch content {
        case .text(let label, let value, _):
            return textWidth(label: label, value: value)
        case .message(let label, let value, _):
            return textWidth(label: label, value: value)
        case .metrics(let cells):
            return Self.metricsWidth(cells.count)
        case .icon:
            return Self.height
        case .item(let label, let title, let detail, _):
            let l = PanelDrawing.width(labelText(label), Self.labelFont) * 1.08 + (labelIcon?.advance ?? 0)
            let minWidth = min(Self.itemMaxWidth, max(80, ceil(l) + 18))
            return Self.itemLayout(title: title, detail: detail, minWidth: minWidth).width
        }
    }

    /// The widest an `item` tile gets; a longer title drops its detail,
    /// then wraps onto two lines (`TileTextFit`).
    static let itemMaxWidth: CGFloat = 240
    /// The distance between the two value lines of a wrapped title.
    static let secondLineDistance: CGFloat = 13

    static func itemLayout(title: String, detail: String?, minWidth: CGFloat) -> TileTextFit.Layout {
        TileTextFit.layout(title: title, detail: detail, minWidth: minWidth, maxWidth: itemMaxWidth, padding: 18,
                           measure: { PanelDrawing.width($0, valueFont) })
    }

    static func itemValue(title: String, detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return title }
        return "\(title) · \(detail)"
    }

    private func textWidth(label: String, value: String) -> CGFloat {
        let l = PanelDrawing.width(labelText(label), Self.labelFont) * 1.08   // letter spacing
            + (labelIcon?.advance ?? 0)
        let v = PanelDrawing.width(value, Self.valueFont)
        return min(160, max(80, ceil(max(l, v)) + 18))
    }

    /// The icon before the label (`TileLabelIcon`), only on the widgets
    /// that have one.
    private var labelIcon: TileLabelIcon? { TileLabelIcon.forWidget(widgetId) }

    private func labelText(_ label: String) -> String {
        let base = label.uppercased()
        return staleAge.map { "\(base) · \($0)" } ?? base
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        if let face {
            face.drawTile(in: bounds, hovering: hovering, open: isOpen)
            drawRunningDot()
            return
        }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); path.fill()
        // An `item` tile with a level is tinted in the level's color (amber
        // for warn, red for bad), as the metric cells are.
        if case .item(_, _, _, let level?) = content {
            Self.metricColors(level).0.setFill(); path.fill()
        }
        path.lineWidth = isOpen ? 2 : 1
        (isOpen || hovering ? Theme.amber : Theme.border).setStroke()
        path.stroke()

        switch content {
        case .text(let label, let value, let level):
            drawText(label: label, value: value, valueColor: PanelDrawing.color(level))
        case .message(let label, let value, let isError):
            drawText(label: label, value: value, valueColor: isError ? Theme.down : Theme.faint)
        case .metrics(let cells):
            drawMetrics(cells)
            drawCornerAge()
        case .icon(let glyph, let label, let level):
            drawIcon(glyph: glyph, label: label, color: PanelDrawing.color(level))
            drawCornerAge()
        case .item(let label, let title, let detail, let level):
            let fit = Self.itemLayout(title: title, detail: detail, minWidth: bounds.width)
            drawText(label: label, lines: fit.lines, valueColor: level == nil ? Theme.ink : Self.metricColors(level).1)
        }

        drawRunningDot()
    }

    private func drawRunningDot() {
        if isAppRunning {
            Theme.muted.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - 2, y: 1, width: 4, height: 4)).fill()
        }
    }

    private func drawText(label: String, value: String, valueColor: NSColor) {
        drawText(label: label, lines: [PanelDrawing.truncate(value, bounds.width - 16, Self.valueFont)], valueColor: valueColor)
    }

    /// The label line above one or two value lines, as one block centered
    /// vertically.
    private func drawText(label: String, lines: [String], valueColor: NSColor) {
        let w = bounds.width - 16
        let extra = CGFloat(max(0, lines.count - 1)) * Self.secondLineDistance
        let layout = TileTextLayout(in: bounds, x: 8, below: extra)
        let labelOrigin = layout.labelOrigin
        var labelX = labelOrigin.x
        if let icon = labelIcon {
            labelX = icon.draw(x: labelOrigin.x, middle: layout.labelMiddle(), color: Theme.faint)
        }
        let labelAttr = NSMutableAttributedString(string: PanelDrawing.truncate(label.uppercased(), w - (labelX - labelOrigin.x), Self.labelFont),
                                                  attributes: [.font: Self.labelFont, .foregroundColor: Theme.faint, .kern: 0.7])
        if let age = staleAge {
            labelAttr.append(NSAttributedString(string: " · \(age)", attributes: [.font: Self.labelFont, .foregroundColor: Theme.warn, .kern: 0.7]))
        }
        labelAttr.draw(at: NSPoint(x: labelX, y: labelOrigin.y))
        for (i, line) in lines.enumerated() {
            PanelDrawing.text(line, NSPoint(x: layout.valueOrigin.x, y: layout.valueOrigin.y - CGFloat(i) * Self.secondLineDistance),
                              Self.valueFont, valueColor)
        }
    }

    /// The data age of an icon or metrics tile (they have no label line):
    /// small amber text in the top right corner.
    private func drawCornerAge() {
        guard let age = staleAge else { return }
        let a = NSAttributedString(string: age, attributes: [.font: Theme.mono(7), .foregroundColor: Theme.warn])
        let s = a.size()
        a.draw(at: NSPoint(x: bounds.maxX - s.width - 4, y: bounds.maxY - s.height - 2))
    }

    private func drawMetrics(_ cells: [WidgetMetric]) {
        Self.drawMetricCells(cells, in: bounds)
        toolTip = cells.map { "\($0.label ?? ""): \($0.value)" }.joined(separator: "\n")
    }

    /// The tile width for `count` metric cells.
    static func metricsWidth(_ count: Int) -> CGFloat {
        CGFloat(count) * 28 + CGFloat(max(0, count - 1)) * 4 + 16
    }

    /// Draws up to 3 metric cells (28 × 28 points, 4 points apart) from the
    /// left of `bounds`, vertically centered. Used by `metrics` tiles of
    /// file-fed widgets and by built-in widgets with the same layout.
    static func drawMetricCells(_ cells: [WidgetMetric], in bounds: NSRect) {
        var x: CGFloat = bounds.minX + 8
        let y = bounds.midY - 14
        for cell in cells {
            let r = NSRect(x: x, y: y, width: 28, height: 28)
            let (fill, ink, border) = Self.metricColors(cell.level)
            fill.setFill(); NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7); b.lineWidth = 1
            border.setStroke(); b.stroke()
            let font = Theme.mono(9, .semibold)
            let text = PanelDrawing.truncate(cell.value, 26, font)
            let a = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
            let s = a.size()
            a.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
            x += 32
        }
    }

    /// The mock's colors for metric cells: blue, amber and red tints.
    static func metricColors(_ level: WidgetLevel?) -> (NSColor, NSColor, NSColor) {
        switch level {
        case .ok?: return (NSColor(hex: 0x4d9fff, alpha: 0x22 / 255), Theme.blue, NSColor(hex: 0x4d9fff, alpha: 0x66 / 255))
        case .warn?: return (Theme.warn.withAlphaComponent(0x2a / 255), Theme.warn, Theme.warn.withAlphaComponent(0x88 / 255))
        case .bad?: return (NSColor(hex: 0xd24b3b, alpha: 0x30 / 255), NSColor(hex: 0xff7b6e), NSColor(hex: 0xd24b3b))
        case nil: return (Theme.surface2, Theme.ink, Theme.border2)
        }
    }

    private func drawIcon(glyph: String, label: String, color: NSColor) {
        let size: CGFloat = 17
        if let image = NSImage(systemSymbolName: glyph, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: size - 2, weight: .regular)) {
            let tinted = image.tinted(color)
            let s = tinted.size
            tinted.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - 2, width: s.width, height: s.height))
        } else {
            let font = NSFont.systemFont(ofSize: size)
            let a = NSAttributedString(string: String(glyph.prefix(4)), attributes: [.font: font, .foregroundColor: color])
            let s = a.size()
            a.draw(at: NSPoint(x: bounds.midX - s.width / 2, y: bounds.midY - 3))
        }
        let font = Theme.mono(7)
        let text = PanelDrawing.truncate(label, bounds.width - 4, font)
        let a = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: Theme.faint, .kern: 0.3])
        a.draw(at: NSPoint(x: bounds.midX - a.size().width / 2, y: 5))
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        // `.mouseMoved` as well as `.cursorUpdate`: AppKit sends cursor
        // updates only to the active app, and FreeDesk is almost never the
        // active app. `BackgroundCursor` makes the `set()` calls take effect.
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true; NSCursor.pointingHand.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true; NSCursor.arrow.set() }
    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The time of the mouse-down of the current press; `nil` when no press
    /// is in progress or the Dock turned it into a drag.
    private var pressTime: TimeInterval?

    /// A click acts on mouse-up, so a press that moves becomes a drag in the
    /// Dock (`DockBarView`) and not a click. The click carries the time of
    /// the mouse-down, so the double-click test is the same as before.
    override func mouseDown(with event: NSEvent) { pressTime = event.timestamp }

    override func mouseUp(with event: NSEvent) {
        guard let time = pressTime else { return }
        pressTime = nil
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?(self, time) }
    }

    /// The Dock started dragging this tile: the press does not end in a
    /// click.
    func cancelPress() { pressTime = nil }
    override func rightMouseDown(with event: NSEvent) {
        guard let onRightClick else { super.rightMouseDown(with: event); return }
        // The menu is open until `onRightClick` returns; set the hover state
        // from the pointer position then (`isPointerInside`).
        onRightClick(event, self)
        syncHoverWithPointer()
        if !hovering { NSCursor.arrow.set() }
    }

    func syncHoverWithPointer() {
        let inside = isPointerInside
        guard inside != hovering else { return }
        hovering = inside
        needsDisplay = true
    }
}

extension NSImage {
    /// A copy drawn in one color (for SF Symbols in a tile).
    func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        draw(in: NSRect(origin: .zero, size: size))
        color.set()
        NSRect(origin: .zero, size: size).fill(using: .sourceAtop)
        image.unlockFocus()
        return image
    }
}
