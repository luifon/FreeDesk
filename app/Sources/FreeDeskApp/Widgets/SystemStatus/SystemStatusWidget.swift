import AppKit
import Combine
import FreeDeskCore

/// The system status widget (W9): a Dock tile with three cells stacked
/// vertically (CPU, memory, storage) and a 360 × 230 panel with one row per value, as
/// in the approved mock. Each cell and row is blue when the value is fine,
/// amber past the first threshold and red past the second
/// (`widgets.system` in `config.json`, edited in Settings › Widgets).
///
/// With `FREEDESK_MOCK=1`, `FREEDESK_MOCK_SYSTEM=ok|warn|bad` shows a
/// synthetic reading at that level instead of the real values.
@MainActor
final class SystemStatusWidget: BuiltInWidgetProvider, UsageAwareWidget {
    let id = BuiltInWidget.system.rawValue
    static var tileWidth: CGFloat { SystemStatusTileLayout.tileWidth }
    static let panelSize = NSSize(width: 360, height: 230)

    private let sampler = SystemStatusSampler()
    private var thresholds = SystemThresholds()
    private var mockReading: SystemStatusReading?
    /// A Dock shows a tile of the widget (set by the widget host).
    private var inUse = false
    private(set) var display: SystemStatusDisplay

    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when the shown values change; the open panel redraws.
    let displayChanged = PassthroughSubject<Void, Never>()

    private lazy var face = SystemStatusTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        display = SystemStatusDisplay.make(SystemStatusReading(), thresholds)
        sampler.onChange = { [weak self] in self?.recompute() }
    }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        thresholds = config.widgets.system
        if mock {
            let raw = ProcessInfo.processInfo.environment["FREEDESK_MOCK_SYSTEM"] ?? ""
            mockReading = .mock(WidgetLevel(rawValue: raw) ?? .ok)
        } else {
            mockReading = nil
        }
        updateSampling()
        recompute()
    }

    func setInUse(_ inUse: Bool) {
        guard inUse != self.inUse else { return }
        self.inUse = inUse
        updateSampling()
    }

    /// The sampler runs only with real data and while a Dock shows the
    /// widget; stopping it clears the reading, so a later start shows no
    /// value from before the pause.
    private func updateSampling() {
        if inUse && mockReading == nil { sampler.start() } else { sampler.stop() }
    }

    func makePanel() -> WidgetPanelSource { SystemStatusPanelSource(widget: self) }

    private func recompute() {
        let next = mockReading.map { SystemStatusDisplay.make($0, thresholds) }
            ?? SystemStatusDisplay.make(sampler.state.reading, thresholds, unreadable: sampler.state.unreadable)
        guard next != display else { return }
        let levelsBefore = display.cells.map(\.level)
        display = next
        if next.cells.map(\.level) != levelsBefore {
            let names = next.cells.map { "\($0.label ?? "") \($0.value) \($0.level?.rawValue ?? "unknown")" }
            freedeskLog("system: levels \(names.joined(separator: ", "))")
        }
        tileSubject.send()
        displayChanged.send()
    }
}

/// The geometry of the Dock tile: three cells stacked vertically over the
/// full tile height, with the smallest padding that still separates them, so
/// the text is as large as the tile height allows. The font size comes from
/// the font's cap height: the text of a cell (digits, capitals, `%`, `.`) is
/// at most the cap height high. The tile width comes from the widest text
/// (4 characters: `100%`, `183G`, `1.2T`).
@MainActor
enum SystemStatusTileLayout {
    static let cellCount = 3
    /// Space between the tile's outer edge and the cells: the 1-point tile
    /// border and 1 point of tile surface.
    static let outerPad: CGFloat = 2
    /// Space between two cells.
    static let gap: CGFloat = 2
    /// Space between a cell's border and its text, at the top, bottom and
    /// sides, in addition to the cell border.
    static let textPad: CGFloat = 2
    static let cellBorder: CGFloat = 1
    /// The tile's corner radius. The cells use the same curve inset by
    /// `outerPad`, so the corner cells keep the same distance to the border.
    static let tileRadius: CGFloat = 9
    static var cellRadius: CGFloat { tileRadius - outerPad }
    /// The most characters of a cell value (`SystemStatusDisplay.tileGB`).
    static let maxCharacters = 4

    static var cellHeight: CGFloat {
        ((WidgetTileView.height - 2 * outerPad - CGFloat(cellCount - 1) * gap) / CGFloat(cellCount)).rounded(.down)
    }

    /// The largest font, in half-point steps, whose cap height fits the
    /// cell's inner height.
    static let font: NSFont = {
        let textHeight = cellHeight - 2 * (cellBorder + textPad)
        let capRatio = Theme.mono(100, .semibold).capHeight / 100
        let size = (textHeight / capRatio * 2).rounded(.down) / 2
        return Theme.mono(size, .semibold)
    }()

    static var cellWidth: CGFloat {
        let text = ceil(PanelDrawing.width(String(repeating: "0", count: maxCharacters), font))
        return text + 2 * (cellBorder + textPad)
    }

    static var tileWidth: CGFloat { cellWidth + 2 * outerPad }

    /// The cell rectangles from top to bottom (the tile view is not
    /// flipped), centered vertically in `bounds`.
    static func cellRects(in bounds: NSRect) -> [NSRect] {
        let used = CGFloat(cellCount) * cellHeight + CGFloat(cellCount - 1) * gap
        let top = bounds.midY + used / 2
        return (0..<cellCount).map { i in
            NSRect(x: bounds.minX + outerPad, y: top - CGFloat(i + 1) * cellHeight - CGFloat(i) * gap,
                   width: bounds.width - 2 * outerPad, height: cellHeight)
        }
    }
}

/// The Dock tile: CPU percent, MEM and free storage, one cell above the
/// other, in the level colors of the approved mock.
@MainActor
final class SystemStatusTileFace: TileFace {
    private unowned let widget: SystemStatusWidget

    init(widget: SystemStatusWidget) { self.widget = widget }

    var tileWidth: CGFloat { SystemStatusWidget.tileWidth }
    var toolTip: String? { widget.display.toolTip }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        typealias L = SystemStatusTileLayout
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: L.tileRadius, yRadius: L.tileRadius)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let font = L.font
        for (cell, r) in zip(widget.display.cells, L.cellRects(in: bounds)) {
            let (fill, ink, border) = WidgetTileView.metricColors(cell.level)
            fill.setFill(); NSBezierPath(roundedRect: r, xRadius: L.cellRadius, yRadius: L.cellRadius).fill()
            let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: L.cellRadius - 0.5, yRadius: L.cellRadius - 0.5)
            b.lineWidth = L.cellBorder
            border.setStroke(); b.stroke()
            let a = NSAttributedString(string: cell.value, attributes: [.font: font, .foregroundColor: ink])
            // Center the cap height, not the line box, in the cell.
            let baseline = r.midY - font.capHeight / 2
            a.draw(at: NSPoint(x: r.midX - a.size().width / 2, y: baseline + font.descender))
        }
    }
}

/// The panel's content for one opening.
@MainActor
final class SystemStatusPanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    var title: String { "System" }
    var headerRight: String? { nil }
    var fixedSize: NSSize? { SystemStatusWidget.panelSize }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: SystemStatusWidget) {
        widgetId = widget.id
        view = SystemStatusPanelView(widget: widget)
    }

    func refresh() { view.needsDisplay = true }
    func endReasonMode() {}
}

/// The panel rows (as the mock's `.li` rows): the value's name at the left,
/// its value in a pill of the level color at the right, a line between rows,
/// and the legend of the colors below.
final class SystemStatusPanelView: NSView, WidgetPanelContent {
    private unowned let widget: SystemStatusWidget
    private var subscription: AnyCancellable?

    static let labelFont = Theme.mono(12)
    static let detailFont = Theme.mono(10)
    static let pillFont = Theme.mono(9.5)
    static let legendFont = Theme.mono(10)
    static let rowPad: CGFloat = 6
    static let legendLineHeight: CGFloat = 14

    init(widget: SystemStatusWidget) {
        self.widget = widget
        super.init(frame: .zero)
        subscription = widget.displayChanged.sink { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var display: SystemStatusDisplay { widget.display }

    private func rowHeight(_ row: SystemStatusDisplay.Row) -> CGFloat {
        let label = ceil(Self.labelFont.boundingRectForFont.height)
        let detail = row.detail == nil ? 0 : 2 + ceil(Self.detailFont.boundingRectForFont.height)
        return Self.rowPad * 2 + max(label + detail, 18)
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        let d = display
        let rows = d.rows.reduce(0) { $0 + rowHeight($1) }
        let legend = PanelDrawing.wrapped(d.legend, width: width, font: Self.legendFont, maxLines: 6).count
        return rows + 8 + CGFloat(legend) * Self.legendLineHeight
    }

    override func draw(_ dirtyRect: NSRect) {
        let d = display
        let w = bounds.width
        var y: CGFloat = 0
        for (i, row) in d.rows.enumerated() {
            let h = rowHeight(row)
            if i > 0 {
                Theme.border2.setFill()
                NSRect(x: 0, y: y, width: w, height: 1).fill()
            }
            // Pill at the right, vertically centered.
            let color = row.level.map { PanelDrawing.color($0) } ?? Theme.faint
            let textW = ceil(PanelDrawing.width(row.value, Self.pillFont))
            let pillH = ceil(Self.pillFont.boundingRectForFont.height) + 2
            let pill = NSRect(x: w - textW - 12, y: y + (h - pillH) / 2, width: textW + 12, height: pillH)
            let p = NSBezierPath(roundedRect: pill.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
            p.lineWidth = 1
            color.setStroke(); p.stroke()
            let v = NSAttributedString(string: row.value, attributes: [.font: Self.pillFont, .foregroundColor: color])
            v.draw(at: NSPoint(x: pill.minX + 6, y: pill.midY - v.size().height / 2))

            // Label (and detail) at the left.
            let labelW = pill.minX - 8
            let labelH = ceil(Self.labelFont.boundingRectForFont.height)
            let detailH = row.detail == nil ? 0 : 2 + ceil(Self.detailFont.boundingRectForFont.height)
            let top = y + (h - labelH - detailH) / 2
            PanelDrawing.text(PanelDrawing.truncate(row.label, labelW, Self.labelFont), NSPoint(x: 0, y: top),
                              Self.labelFont, Theme.ink)
            if let detail = row.detail {
                PanelDrawing.text(PanelDrawing.truncate(detail, labelW, Self.detailFont),
                                  NSPoint(x: 0, y: top + labelH + 2), Self.detailFont, Theme.faint)
            }
            y += h
        }
        y += 8
        for line in PanelDrawing.wrapped(d.legend, width: w, font: Self.legendFont, maxLines: 6) {
            PanelDrawing.text(line, NSPoint(x: 0, y: y), Self.legendFont, Theme.faint)
            y += Self.legendLineHeight
        }
    }
}
