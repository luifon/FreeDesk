import AppKit
import Combine
import FreeDeskCore

/// The city clocks widget (W12): a 104-point Dock tile with the first two
/// cities (short label and time) and a 340-point panel that lists the local
/// time first and then every city with its offset from local time, as in
/// the approved mock. Cities, short labels and time zones are
/// `widgets.clocks` in `config.json`, edited in Settings › Widgets. The
/// calculations are in `FreeDeskCore` (`CityClocks`, `ClocksDisplay`).
///
/// The times change at each minute boundary, and at once when the system
/// clock or time zone changes or the Mac wakes from sleep.
///
/// With `FREEDESK_MOCK=1`, `FREEDESK_MOCK_CLOCKS_NOW=<ISO 8601 date>` stops
/// the clocks at that moment (for screenshots of a day difference or a
/// daylight saving change).
@MainActor
final class ClocksWidget: BuiltInWidgetProvider {
    let id = BuiltInWidget.clocks.rawValue
    static let tileWidth: CGFloat = 104
    static let panelWidth: CGFloat = 340
    /// The mock's panel height; more cities make the panel taller.
    static let minPanelHeight: CGFloat = 240

    private var clocks: [CityClock] = []
    private var fixedNow: Date?
    // Read in `deinit`, which is not isolated to the main actor. The host
    // keeps each widget for the life of the app, so `deinit` runs on the
    // main thread in practice.
    private nonisolated(unsafe) var timer: Timer?
    private nonisolated(unsafe) var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private(set) var display: ClocksDisplay

    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when the shown values change; the open panel redraws.
    let displayChanged = PassthroughSubject<Void, Never>()

    private lazy var face = ClocksTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        display = ClocksDisplay.make([], local: .current, now: Date())
        let changed: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.systemTimeChanged() }
        }
        let local = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (local, local.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main, using: changed)),
            (local, local.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main, using: changed)),
            (workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: changed)),
        ]
    }

    deinit {
        timer?.invalidate()
        for (center, token) in observers { center.removeObserver(token) }
    }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        clocks = config.widgets.clocks
        fixedNow = nil
        if mock, let raw = ProcessInfo.processInfo.environment["FREEDESK_MOCK_CLOCKS_NOW"] {
            fixedNow = ISO8601DateFormatter().date(from: raw)
            if fixedNow == nil { freedeskLog("clocks: FREEDESK_MOCK_CLOCKS_NOW \"\(raw)\" is not an ISO 8601 date") }
        }
        tick()
    }

    func makePanel() -> WidgetPanelSource { ClocksPanelSource(widget: self) }

    private func systemTimeChanged() {
        // TimeZone.current keeps the zone it read first until this reset.
        NSTimeZone.resetSystemTimeZone()
        tick()
    }

    /// Recomputes the display and schedules the next update at the next
    /// minute boundary (not with a fixed mock time).
    private func tick() {
        timer?.invalidate()
        timer = nil
        let now = fixedNow ?? Date()
        let next = ClocksDisplay.make(clocks, local: .current, now: now)
        if next != display {
            display = next
            tileSubject.send()
            displayChanged.send()
        }
        guard fixedNow == nil else { return }
        let t = Timer(fire: CityClocks.nextMinute(after: now), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}

/// The Dock tile: one line per city (at most two), the short label at the
/// left in the tile label style and the time at the right, as in the mock.
@MainActor
final class ClocksTileFace: TileFace {
    private unowned let widget: ClocksWidget

    init(widget: ClocksWidget) { self.widget = widget }

    var tileWidth: CGFloat { ClocksWidget.tileWidth }
    var toolTip: String? { widget.display.toolTip }

    static let labelFont = WidgetTileView.labelFont
    static let timeFont = WidgetTileView.valueFont

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let clocks = widget.display.tile
        guard !clocks.isEmpty else {
            PanelDrawing.text("CLOCKS", NSPoint(x: 8, y: bounds.midY + 2), Self.labelFont, Theme.faint, kern: 0.7)
            PanelDrawing.text("no cities", NSPoint(x: 8, y: bounds.midY - 15), Self.timeFont, Theme.faint)
            return
        }
        // Two lines of 16 points, centered in the tile (one line centered).
        let lineH: CGFloat = 16
        var baseY = bounds.midY + CGFloat(clocks.count) * lineH / 2 - lineH
        for clock in clocks {
            let time = NSAttributedString(string: clock.time, attributes: [.font: Self.timeFont, .foregroundColor: Theme.ink])
            let ts = time.size()
            let timeX = bounds.maxX - 8 - ts.width
            time.draw(at: NSPoint(x: timeX, y: baseY + (lineH - ts.height) / 2))
            let label = PanelDrawing.truncate(clock.label, timeX - 6 - 8, Self.labelFont)
            let la = NSAttributedString(string: label, attributes: [.font: Self.labelFont, .foregroundColor: Theme.faint, .kern: 0.7])
            // Labels share the time's baseline.
            let baselineShift = Self.timeFont.descender - Self.labelFont.descender
            la.draw(at: NSPoint(x: 8, y: baseY + (lineH - ts.height) / 2 - baselineShift))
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

    func refresh() { view.needsDisplay = true }
    func endReasonMode() {}
}

/// The panel rows (the mock's `.li` rows): the place and, below it, its
/// offset from local time (with the day difference and a daylight saving
/// change in the next 14 days) at the left; the time in large type at the
/// right; a line between rows; the note about Settings at the end.
final class ClocksPanelView: NSView, WidgetPanelContent {
    private unowned let widget: ClocksWidget
    private var subscription: AnyCancellable?

    static let titleFont = Theme.mono(12)
    static let detailFont = Theme.mono(10)
    static let timeFont = Theme.mono(16)
    static let noteFont = Theme.mono(10)
    static let rowPad: CGFloat = 6
    static let lineGap: CGFloat = 2
    static let note = "Cities are set in Settings › Widgets."

    init(widget: ClocksWidget) {
        self.widget = widget
        super.init(frame: .zero)
        subscription = widget.displayChanged.sink { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var rows: [ClocksDisplay.Row] { widget.display.rows }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        width - ceil(PanelDrawing.width("00:00", Self.timeFont)) - 12
    }

    private func detailLines(_ row: ClocksDisplay.Row, width: CGFloat) -> [String] {
        PanelDrawing.wrapped(row.detail, width: textWidth(width), font: Self.detailFont, maxLines: 2)
    }

    private func rowHeight(_ row: ClocksDisplay.Row, width: CGFloat) -> CGFloat {
        let title = ceil(Self.titleFont.boundingRectForFont.height)
        let detail = CGFloat(detailLines(row, width: width).count) * (ceil(Self.detailFont.boundingRectForFont.height) + Self.lineGap)
        return Self.rowPad * 2 + max(title + detail, ceil(Self.timeFont.boundingRectForFont.height))
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        let rowsH = rows.reduce(0) { $0 + rowHeight($1, width: width) }
        return rowsH + 8 + ceil(Self.noteFont.boundingRectForFont.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let textW = textWidth(w)
        let titleH = ceil(Self.titleFont.boundingRectForFont.height)
        let detailH = ceil(Self.detailFont.boundingRectForFont.height) + Self.lineGap
        var y: CGFloat = 0
        for (i, row) in rows.enumerated() {
            let h = rowHeight(row, width: w)
            if i > 0 {
                Theme.border2.setFill()
                NSRect(x: 0, y: y, width: w, height: 1).fill()
            }
            let time = NSAttributedString(string: row.time, attributes: [
                .font: Self.timeFont, .foregroundColor: row.isInvalid ? Theme.faint : Theme.ink])
            let ts = time.size()
            time.draw(at: NSPoint(x: w - ts.width, y: y + (h - ts.height) / 2))

            let lines = detailLines(row, width: w)
            let top = y + (h - titleH - CGFloat(lines.count) * detailH) / 2
            PanelDrawing.text(PanelDrawing.truncate(row.title, textW, Self.titleFont), NSPoint(x: 0, y: top),
                              Self.titleFont, Theme.ink)
            var ly = top + titleH + Self.lineGap
            for line in lines {
                PanelDrawing.text(line, NSPoint(x: 0, y: ly), Self.detailFont, row.isInvalid ? Theme.down : Theme.faint)
                ly += detailH
            }
            y += h
        }
        y += 8
        PanelDrawing.text(PanelDrawing.truncate(Self.note, w, Self.noteFont), NSPoint(x: 0, y: y), Self.noteFont, Theme.faint)
    }
}
