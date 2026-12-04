import AppKit
import Combine
import FreeDeskCore

/// The Mac's clock for every surface that shows a time or an offset: the
/// clocks tile and panel and Settings › Widgets › Clocks. It reads the time
/// and the time zone again at each minute boundary and at once after a
/// system clock change, a system time zone change and wake from sleep.
@MainActor
enum SystemClock {
    static let shared = LocalClock(triggers: [
        .init(NotificationCenter.default, .NSSystemClockDidChange),
        .init(NotificationCenter.default, .NSSystemTimeZoneDidChange),
        .init(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
    ])
}

/// The city clocks widget (W12): a 104-point Dock tile with the first two
/// cities (short label and time) and a 340-point panel that lists the local
/// time first and then every city with its offset from local time, as in
/// the approved mock. Cities, short labels and time zones are
/// `widgets.clocks` in `config.json`, edited in Settings › Widgets. The
/// calculations are in `FreeDeskCore` (`CityClocks`, `ClocksDisplay`,
/// `ClocksPanelLayout`, `LocalClock`).
///
/// The time and the local zone come from `SystemClock.shared`, the same
/// clock that Settings uses, so the panel and Settings show the same
/// offsets.
///
/// With `FREEDESK_MOCK=1`:
/// - `FREEDESK_MOCK_CLOCKS_NOW=<ISO 8601 date>` stops the clocks at that
///   moment (for screenshots of a day difference or a daylight saving
///   change);
/// - `FREEDESK_MOCK_CLOCKS_CITIES=<n>` shows `n` synthetic cities (time
///   zones from the macOS list) in place of the configured ones, to check
///   that a long list scrolls.
@MainActor
final class ClocksWidget: BuiltInWidgetProvider {
    let id = BuiltInWidget.clocks.rawValue
    static let panelWidth: CGFloat = 340
    /// The mock's panel height; more cities make the panel taller, up to
    /// the space above the Dock, and the list scrolls beyond that.
    static let minPanelHeight: CGFloat = 240

    private var clocks: [CityClock] = []
    private var clock: LocalClock = SystemClock.shared
    private var subscription: AnyCancellable?
    private(set) var display: ClocksDisplay

    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when the shown values change; the open panel redraws.
    let displayChanged = PassthroughSubject<Void, Never>()

    private lazy var face = ClocksTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        display = ClocksDisplay.make([], local: .current, now: Date())
        use(SystemClock.shared)
    }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        clocks = config.widgets.clocks
        let env = ProcessInfo.processInfo.environment
        var next = SystemClock.shared
        if mock, let raw = env["FREEDESK_MOCK_CLOCKS_NOW"] {
            if let fixed = ISO8601DateFormatter().date(from: raw) {
                next = LocalClock(now: { fixed }, usesTimer: false)
            } else {
                freedeskLog("clocks: FREEDESK_MOCK_CLOCKS_NOW \"\(raw)\" is not an ISO 8601 date")
            }
        }
        if mock, let raw = env["FREEDESK_MOCK_CLOCKS_CITIES"], let n = Int(raw), n > 0 {
            clocks = Self.syntheticCities(n)
        }
        if next !== clock { use(next) }
        recompute()
    }

    func makePanel() -> WidgetPanelSource { ClocksPanelSource(widget: self) }

    private func use(_ c: LocalClock) {
        clock = c
        subscription = c.$reading.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.recompute() }
        }
    }

    private func recompute() {
        let r = clock.reading
        let next = ClocksDisplay.make(clocks, local: r.zone, now: r.now)
        guard next != display else { return }
        display = next
        tileSubject.send()
        displayChanged.send()
    }

    /// `n` cities from the macOS time zone list (synthetic data for a
    /// screenshot of a long list).
    static func syntheticCities(_ n: Int) -> [CityClock] {
        TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") }.sorted().prefix(n).map { id in
            let name = CityClocks.placeName(id)
            return CityClock(city: name, short: String(name.prefix(3)), timeZone: id)
        }
    }
}

/// The Dock tile: one line per city (at most two), the short label at the
/// left in the tile label style and the time at the right, as in the mock.
@MainActor
final class ClocksTileFace: TileFace {
    private unowned let widget: ClocksWidget

    init(widget: ClocksWidget) { self.widget = widget }

    var toolTip: String? { widget.display.toolTip }

    static let labelFont = WidgetTileView.labelFont
    static let timeFont = WidgetTileView.valueFont
    /// Space from the tile's edge to its text, as in the other tiles.
    static let padding: CGFloat = 8
    /// Space between the label column and the time column.
    static let columnGap: CGFloat = 6
    static let labelKern: CGFloat = 0.7

    /// The label column, the gap and the time column, with the padding on
    /// each side. The time column is measured with every digit as 0, so the
    /// width does not change while the time changes.
    var tileWidth: CGFloat {
        let clocks = widget.display.tile
        guard !clocks.isEmpty else {
            let text = max(PanelDrawing.width("CLOCKS", Self.labelFont, kern: Self.labelKern),
                           PanelDrawing.width("no cities", Self.timeFont))
            return ceil(text) + 2 * Self.padding
        }
        let labels = clocks.map { PanelDrawing.width($0.label, Self.labelFont, kern: Self.labelKern) }.max() ?? 0
        let times = clocks.map { PanelDrawing.width(PanelDrawing.digitTemplate($0.time), Self.timeFont) }.max() ?? 0
        return ceil(labels + Self.columnGap + times) + 2 * Self.padding
    }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let clocks = widget.display.tile
        guard !clocks.isEmpty else {
            let layout = TileTextLayout(in: bounds, x: 8, labelFont: Self.labelFont)
            PanelDrawing.text("CLOCKS", layout.labelOrigin, Self.labelFont, Theme.faint, kern: 0.7)
            PanelDrawing.text("no cities", layout.valueOrigin, Self.timeFont, Theme.faint)
            return
        }
        // Two lines of 16 points, centered in the tile (one line centered).
        let lineH: CGFloat = 16
        var baseY = bounds.midY + CGFloat(clocks.count) * lineH / 2 - lineH
        for clock in clocks {
            let time = NSAttributedString(string: clock.time, attributes: [.font: Self.timeFont, .foregroundColor: Theme.ink])
            let ts = time.size()
            let timeX = bounds.maxX - Self.padding - ts.width
            time.draw(at: NSPoint(x: timeX, y: baseY + (lineH - ts.height) / 2))
            let label = PanelDrawing.truncate(clock.label, timeX - Self.columnGap - Self.padding, Self.labelFont)
            let la = NSAttributedString(string: label, attributes: [.font: Self.labelFont, .foregroundColor: Theme.faint, .kern: Self.labelKern])
            // Labels share the time's baseline.
            let baselineShift = Self.timeFont.descender - Self.labelFont.descender
            la.draw(at: NSPoint(x: Self.padding, y: baseY + (lineH - ts.height) / 2 - baselineShift))
            baseY -= lineH
        }
    }
}


/// The panel's content for one opening.
@MainActor
final class ClocksPanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    var title: String { "Clocks" }
    var headerRight: String? { nil }
    /// The height for every row; the host limits it to the space above the
    /// Dock, and the list scrolls inside.
    var fixedSize: NSSize? {
        let bodyW = ClocksWidget.panelWidth - PanelChromeView.padX * 2
        let wanted = PanelDrawing.dockHeaderHeight + PanelChromeView.padTop
            + view.preferredHeight(width: bodyW) + PanelChromeView.padBottom
        return NSSize(width: ClocksWidget.panelWidth, height: max(ClocksWidget.minPanelHeight, ceil(wanted)))
    }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: ClocksWidget) {
        widgetId = widget.id
        view = ClocksPanelView(widget: widget)
    }

    func refresh() { (view as? ClocksPanelView)?.reload() }
    func endReasonMode() {}
}

/// The panel body: a vertical scroll view around the rows, so every city
/// can be reached when the list is taller than the panel.
final class ClocksPanelView: NSView, WidgetPanelContent {
    private unowned let widget: ClocksWidget
    private var subscription: AnyCancellable?
    private let scrollView = NSScrollView()
    private let rows: ClocksRowsView

    init(widget: ClocksWidget) {
        self.widget = widget
        rows = ClocksRowsView(widget: widget)
        super.init(frame: .zero)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = rows
        scrollView.autoresizingMask = [.width, .height]
        scrollView.frame = bounds
        addSubview(scrollView)
        subscription = widget.displayChanged.sink { [weak self] in self?.reload() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func preferredHeight(width: CGFloat) -> CGFloat {
        rows.layout(width: width).contentHeight
    }

    func reload() {
        layoutRows()
        rows.needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutRows()
    }

    private func layoutRows() {
        let w = scrollView.contentSize.width
        let h = max(rows.layout(width: w).contentHeight, scrollView.contentSize.height)
        rows.frame = NSRect(x: 0, y: 0, width: w, height: h)
    }
}

/// The drawn rows (the mock's `.li` rows): the place and, below it, its
/// offset from local time (with the day difference and a daylight saving
/// change in the next 14 days) at the left; the time in large type at the
/// right; a line between rows; the note about Settings at the end.
final class ClocksRowsView: NSView {
    private unowned let widget: ClocksWidget

    static let titleFont = Theme.mono(12)
    static let detailFont = Theme.mono(10)
    static let timeFont = Theme.mono(16)
    static let noteFont = Theme.mono(10)
    static let lineGap: CGFloat = 2
    static let note = "Cities are set in Settings › Widgets."
    static let metrics = ClocksPanelLayout.Metrics(
        titleHeight: ceil(titleFont.boundingRectForFont.height),
        detailLineHeight: ceil(detailFont.boundingRectForFont.height) + lineGap,
        timeHeight: ceil(timeFont.boundingRectForFont.height),
        rowPad: 6, noteGap: 8, noteHeight: ceil(noteFont.boundingRectForFont.height))

    init(widget: ClocksWidget) {
        self.widget = widget
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var display: ClocksDisplay { widget.display }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        width - ceil(PanelDrawing.width("00:00", Self.timeFont)) - 12
    }

    private func detailLines(_ row: ClocksDisplay.Row, width: CGFloat) -> [String] {
        PanelDrawing.wrapped(row.detail, width: textWidth(width), font: Self.detailFont, maxLines: 2)
    }

    func layout(width: CGFloat) -> ClocksPanelLayout {
        ClocksPanelLayout.make(detailLines: display.rows.map { detailLines($0, width: width).count },
                               metrics: Self.metrics)
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let textW = textWidth(w)
        let m = Self.metrics
        let rows = display.rows
        let layout = layout(width: w)
        for i in layout.rows(from: dirtyRect.minY, to: dirtyRect.maxY) where i < rows.count {
            let row = rows[i]
            let (y, h) = (layout.rows[i].y, layout.rows[i].height)
            if i > 0 {
                Theme.border2.setFill()
                NSRect(x: 0, y: y, width: w, height: 1).fill()
            }
            let time = NSAttributedString(string: row.time, attributes: [
                .font: Self.timeFont, .foregroundColor: row.isInvalid ? Theme.faint : Theme.ink])
            let ts = time.size()
            time.draw(at: NSPoint(x: w - ts.width, y: y + (h - ts.height) / 2))

            let lines = detailLines(row, width: w)
            let top = y + (h - m.titleHeight - CGFloat(lines.count) * m.detailLineHeight) / 2
            PanelDrawing.text(PanelDrawing.truncate(row.title, textW, Self.titleFont), NSPoint(x: 0, y: top),
                              Self.titleFont, Theme.ink)
            var ly = top + m.titleHeight + Self.lineGap
            for line in lines {
                PanelDrawing.text(line, NSPoint(x: 0, y: ly), Self.detailFont, row.isInvalid ? Theme.down : Theme.faint)
                ly += m.detailLineHeight
            }
        }
        PanelDrawing.text(PanelDrawing.truncate(Self.note, w, Self.noteFont), NSPoint(x: 0, y: layout.noteY),
                          Self.noteFont, Theme.faint)
    }
}
