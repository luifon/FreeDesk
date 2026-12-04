import AppKit
import Combine
import FreeDeskCore

/// The system status widget (W9): a 108-point Dock tile with three cells
/// (CPU, memory, storage) and a 360 × 230 panel with one row per value, as
/// in the approved mock. Each cell and row is blue when the value is fine,
/// amber past the first threshold and red past the second
/// (`widgets.system` in `config.json`, edited in Settings › Widgets).
///
/// With `FREEDESK_MOCK=1`, `FREEDESK_MOCK_SYSTEM=ok|warn|bad` shows a
/// synthetic reading at that level instead of the real values.
@MainActor
final class SystemStatusWidget: BuiltInWidgetProvider, UsageAwareWidget {
    let id = BuiltInWidget.system.rawValue
    static let tileWidth = WidgetTileView.metricsWidth(3)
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

/// The Dock tile: three 28-point cells (CPU percent, MEM, free GB) in the
/// level colors of the approved mock.
@MainActor
final class SystemStatusTileFace: TileFace {
    private unowned let widget: SystemStatusWidget

    init(widget: SystemStatusWidget) { self.widget = widget }

    var tileWidth: CGFloat { SystemStatusWidget.tileWidth }
    var toolTip: String? { widget.display.toolTip }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()
        WidgetTileView.drawMetricCells(widget.display.cells, in: bounds)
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
