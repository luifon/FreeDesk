import AppKit
import Combine
import FreeDeskCore

/// A Dock tile and panel for microphone mute and sound output.
@MainActor
final class ControlsWidget: BuiltInWidgetProvider {
    let id = BuiltInWidget.controls.rawValue
    static let tileWidth: CGFloat = 52
    static let panelWidth: CGFloat = 320

    private let center = ControlsCenter.shared
    private let tileSubject = PassthroughSubject<Void, Never>()
    private var subscription: AnyCancellable?
    private lazy var face = ControlsTileFace(center: center)

    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        subscription = center.changed.sink { [weak self] in self?.tileSubject.send() }
    }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        center.configure(mock: mock)
    }

    func makePanel() -> WidgetPanelSource { ControlsPanelSource(widgetId: id) }
}

@MainActor
final class ControlsTileFace: TileFace {
    private let center: ControlsCenter
    init(center: ControlsCenter) { self.center = center }

    var tileWidth: CGFloat { ControlsWidget.tileWidth }

    /// Red: every input muted. Amber: the mute is incomplete, or values wait
    /// to be restored, or the restore file cannot be written.
    private var micFill: NSColor? {
        let s = center.micStatus
        if s.muted { return s.live.isEmpty && s.journalError == nil ? Theme.down : Theme.amber }
        return s.pending.isEmpty && s.journalError == nil ? nil : Theme.amber
    }

    var toolTip: String? {
        var lines: [String] = []
        lines.append(center.micMuted ? "Microphone muted for every app" : "Microphone on")
        if let p = center.micProblem { lines.append(p) }
        if let current = center.outputs.first(where: \.isCurrent) { lines.append("Sound output: \(current.name)") }
        return lines.joined(separator: "\n")
    }

    static let cell = NSSize(width: 20, height: 18)
    static let gap: CGFloat = 3

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let cell = Self.cell
        let x = floor(bounds.midX - (cell.width * 2 + Self.gap) / 2)
        let y = floor(bounds.midY - cell.height / 2)
        drawCell(NSRect(x: x, y: y, width: cell.width, height: cell.height),
                 symbol: center.micMuted ? "mic.slash.fill" : "mic.fill", fill: micFill)
        drawCell(NSRect(x: x + cell.width + Self.gap, y: y, width: cell.width, height: cell.height),
                 symbol: "speaker.wave.2.fill", fill: nil)
    }

    private func drawCell(_ r: NSRect, symbol: String, fill: NSColor?) {
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        (fill ?? NSColor(hex: 0x1f1f1f)).setFill(); path.fill()
        path.lineWidth = 1
        (fill ?? Theme.border2).setStroke(); path.stroke()
        let ink: NSColor = fill == nil ? Theme.ink : NSColor(hex: 0x0a0a0a)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) {
            let tinted = image.tinted(ink)
            let z = tinted.size
            tinted.draw(in: NSRect(x: r.midX - z.width / 2, y: r.midY - z.height / 2, width: z.width, height: z.height))
        }
    }
}

/// The panel's content for one opening.
@MainActor
final class ControlsPanelSource: WidgetPanelSource {
    let widgetId: String
    private let panelView: ControlsPanelView
    var view: NSView & WidgetPanelContent { panelView }
    var title: String { "Controls" }
    var headerRight: String? { nil }
    var fixedSize: NSSize? {
        let bodyW = ControlsWidget.panelWidth - PanelChromeView.padX * 2
        let h = PanelDrawing.dockHeaderHeight + PanelChromeView.padTop + panelView.preferredHeight(width: bodyW) + PanelChromeView.padBottom
        return NSSize(width: ControlsWidget.panelWidth, height: ceil(h))
    }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widgetId: String) {
        self.widgetId = widgetId
        panelView = ControlsPanelView(center: ControlsCenter.shared)
        lastHeight = fixedSize?.height ?? 0
        // The output list and the messages change the height; the host sizes
        // the panel again when the content is installed again.
        subscription = ControlsCenter.shared.changed.sink { [weak self] in
            guard let self else { return }
            let h = self.fixedSize?.height ?? 0
            if h != self.lastHeight {
                self.lastHeight = h
                self.onViewReplaced?()
            }
        }
    }

    private var lastHeight: CGFloat = 0
    private var subscription: AnyCancellable?

    func refresh() { panelView.needsDisplay = true }
    func endReasonMode() {}
}

final class ControlsPanelView: NSView, WidgetPanelContent {
    private let center: ControlsCenter
    private var subscription: AnyCancellable?

    static let rowFont = Theme.mono(11)
    static let smallFont = Theme.mono(10)
    static let groupFont = Theme.mono(9.5)
    static let rowHeight: CGFloat = 28
    static let buttonHeight: CGFloat = 20

    private enum Control: Hashable { case mic, output(UInt32) }
    private var rects: [(Control, NSRect)] = []
    private var hover: Control?
    private var trackingArea: NSTrackingArea?

    init(center: ControlsCenter) {
        self.center = center
        super.init(frame: .zero)
        subscription = center.changed.sink { [weak self] in
            guard let self else { return }
            self.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Content

    /// The persistent microphone problem, wrapped.
    @MainActor
    private func micProblemLines(width: CGFloat) -> [String] {
        guard let p = center.micProblem else { return [] }
        return PanelDrawing.wrapped(p, width: width, font: Self.smallFont, maxLines: 4)
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        MainActor.assumeIsolated {
            var h: CGFloat = Self.rowHeight                       // microphone
            if center.micNoticeVisible() != nil { h += 16 }
            h += CGFloat(micProblemLines(width: width).count) * 15
            h += 22 + CGFloat(max(1, center.outputs.count)) * Self.rowHeight
            if center.outputNoticeVisible() != nil { h += 16 }
            return h + 4
        }
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated { drawContent() }
    }

    @MainActor
    private func drawContent() {
        let w = bounds.width
        rects = []
        var y: CGFloat = 0

        // Microphone.
        let muted = center.micMuted
        row(y, label: "Microphone (every app)")
        let micLabel = muted ? "Muted" : "On"
        let micRect = buttonRect(micLabel, right: w, y: y, symbol: true)
        let incomplete = center.micStatus.muted && !center.micStatus.fullyMuted
        drawButton(micRect, label: micLabel, symbol: muted ? "mic.slash.fill" : "mic.fill",
                   style: muted ? (incomplete ? .warn : .red) : .plain, hover: hover == .mic)
        rects.append((.mic, micRect))
        y += Self.rowHeight
        y = notice(center.micNoticeVisible(), y)
        for line in micProblemLines(width: w) {
            PanelDrawing.text(line, NSPoint(x: 0, y: y - 4), Self.smallFont, Theme.warn)
            y += 15
        }

        // Sound output.
        y = group(y, "Sound output")
        let outputs = center.outputs
        if outputs.isEmpty {
            PanelDrawing.text("No output device", NSPoint(x: 0, y: y + 7), Self.rowFont, Theme.faint)
            y += Self.rowHeight
        }
        for (i, o) in outputs.enumerated() {
            if i > 0 { separator(y) }
            let label = o.isCurrent ? "✓ in use" : "Use"
            let r = buttonRect(label, right: w, y: y, symbol: false)
            PanelDrawing.text(PanelDrawing.truncate(o.name, r.minX - 10, Self.rowFont), NSPoint(x: 0, y: y + 7), Self.rowFont, Theme.ink)
            drawButton(r, label: label, symbol: nil, style: o.isCurrent ? .selected : .plain,
                       hover: !o.isCurrent && hover == .output(o.id))
            if !o.isCurrent { rects.append((.output(o.id), r)) }
            y += Self.rowHeight
        }
        _ = notice(center.outputNoticeVisible(), y)
    }

    /// A message line under a row; returns the y below it.
    private func notice(_ n: AudioControlNotice?, _ y: CGFloat) -> CGFloat {
        guard let n else { return y }
        PanelDrawing.text(PanelDrawing.truncate(n.text, bounds.width, Self.smallFont), NSPoint(x: 0, y: y - 4), Self.smallFont,
                          n.isError ? Theme.down : Theme.muted)
        return y + 16
    }

    private func row(_ y: CGFloat, label: String) {
        PanelDrawing.text(label, NSPoint(x: 0, y: y + 7), Self.rowFont, Theme.ink)
    }

    private func separator(_ y: CGFloat) {
        Theme.border2.setFill()
        NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
    }

    /// A group heading in the mock's style (`.grp-h`); returns the y below it.
    private func group(_ y: CGFloat, _ title: String) -> CGFloat {
        PanelDrawing.text(title.uppercased(), NSPoint(x: 0, y: y + 8), Self.groupFont, Theme.faint, kern: 0.8)
        return y + 22
    }

    private enum ButtonStyle { case plain, selected, red, warn }

    private func buttonRect(_ label: String, right: CGFloat, y: CGFloat, symbol: Bool) -> NSRect {
        let w = ceil(PanelDrawing.width(label, Self.smallFont)) + 16 + (symbol ? 14 : 0)
        return NSRect(x: right - w, y: y + (Self.rowHeight - Self.buttonHeight) / 2, width: w, height: Self.buttonHeight)
    }

    private func drawButton(_ r: NSRect, label: String, symbol: String?, style: ButtonStyle, hover: Bool) {
        let fill: NSColor, ink: NSColor, border: NSColor
        switch style {
        case .plain: (fill, ink, border) = (NSColor(hex: 0x1b1b1b), Theme.ink, Theme.border2)
        case .selected: (fill, ink, border) = (Theme.amber.withAlphaComponent(0.08), Theme.amber, Theme.amber)
        case .red: (fill, ink, border) = (Theme.down, NSColor(hex: 0x0a0a0a), Theme.down)
        case .warn: (fill, ink, border) = (Theme.warn, NSColor(hex: 0x0a0a0a), Theme.warn)
        }
        fill.setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        path.lineWidth = 1
        (hover ? (style == .plain ? Theme.amber : NSColor.white.withAlphaComponent(0.8)) : border).setStroke(); path.stroke()
        let a = NSAttributedString(string: label, attributes: [.font: Self.smallFont, .foregroundColor: ink])
        let z = a.size()
        var textX = r.midX - z.width / 2
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) {
            let tinted = image.tinted(ink)
            let s = tinted.size
            let total = s.width + 4 + z.width
            let ix = r.midX - total / 2
            tinted.draw(in: NSRect(x: ix, y: r.midY - s.height / 2, width: s.width, height: s.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            textX = ix + s.width + 4
        }
        a.draw(at: NSPoint(x: textX, y: r.midY - z.height / 2))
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

    private func hit(_ p: NSPoint) -> Control? { rects.first { $0.1.contains(p) }?.0 }

    override func mouseMoved(with e: NSEvent) {
        let h = hit(convert(e.locationInWindow, from: nil))
        if h != hover { hover = h; needsDisplay = true }
        (h != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseExited(with e: NSEvent) {
        hover = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let control = hit(convert(event.locationInWindow, from: nil)) else { return }
        MainActor.assumeIsolated {
            switch control {
            case .mic: center.toggleMicMute()
            case .output(let id):
                if let row = center.outputs.first(where: { $0.id == id }) { center.selectOutput(row) }
            }
        }
        needsDisplay = true
    }
}
