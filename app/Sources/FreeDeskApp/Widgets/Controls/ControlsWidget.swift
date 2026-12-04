import AppKit
import Combine
import FreeDeskCore

/// The controls widget (W8): a 52-point Dock tile with four cells and a
/// 320-point panel, as in the approved mock. While recording or
/// transcribing, the tile is 92 points wide and shows the elapsed time at the
/// right of the cells.
///
/// Tile cells and their colors:
/// - microphone: red fill while every input is muted; amber fill while the
///   mute is on but an input still passes sound, or while a device keeps
///   FreeDesk's mute until it is connected again, or the restore file cannot
///   be written;
/// - sound output: no state (the panel lists the outputs);
/// - pt and en: red fill while recording in that language, amber fill while
///   that recording is transcribed, amber border while Secure Input pauses
///   the dictation keys.
///
/// The widget is a background widget: the host makes it at start, so the
/// dictation keys and the mute work in every workspace, also where no Dock
/// shows the tile. The work is done by `ControlsCenter`.
///
/// `FREEDESK_MOCK=1` uses synthetic devices and no keys;
/// `FREEDESK_MOCK_CONTROLS=<muted|recording-pt|recording-en|transcribing|secure>`
/// picks a state.
@MainActor
final class ControlsWidget: BuiltInWidgetProvider {
    let id = BuiltInWidget.controls.rawValue
    static let tileWidth: CGFloat = 52
    /// The tile with the elapsed time.
    static let busyTileWidth: CGFloat = 92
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
        center.configure(config, mock: mock)
    }

    func makePanel() -> WidgetPanelSource { ControlsPanelSource(widgetId: id) }
}

@MainActor
final class ControlsTileFace: TileFace {
    private let center: ControlsCenter
    init(center: ControlsCenter) { self.center = center }

    var tileWidth: CGFloat { center.dictationPhase == .idle ? ControlsWidget.tileWidth : ControlsWidget.busyTileWidth }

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
        lines.append("Dictation: \(DictationDisplay.status(center.dictationPhase, now: Date()))")
        if let m = center.secureInputMessage { lines.append(m) }
        return lines.joined(separator: "\n")
    }

    static let cell = NSSize(width: 20, height: 18)
    static let gap: CGFloat = 3
    static let textFont = Theme.mono(10)

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let c = Self.cell, g = Self.gap
        let gridW = c.width * 2 + g, gridH = c.height * 2 + g
        let gridArea = NSRect(x: bounds.minX, y: bounds.minY, width: ControlsWidget.tileWidth, height: bounds.height)
        let x0 = floor(gridArea.midX - gridW / 2), y0 = floor(bounds.midY - gridH / 2)
        // Not flipped: the top row has the larger y.
        let top = y0 + c.height + g
        let phase = center.dictationPhase
        let paused = center.pausedBySecureInput

        drawCell(NSRect(x: x0, y: top, width: c.width, height: c.height),
                 symbol: center.micMuted ? "mic.slash.fill" : "mic.fill", text: nil,
                 fill: micFill, border: nil)
        drawCell(NSRect(x: x0 + c.width + g, y: top, width: c.width, height: c.height),
                 symbol: "speaker.wave.2.fill", text: nil, fill: nil, border: nil)
        for (i, language) in [DictationLanguage.pt, .en].enumerated() {
            var fill: NSColor?
            if phase.language == language { fill = phase.isRecording ? Theme.down : Theme.amber }
            let r = NSRect(x: x0 + CGFloat(i) * (c.width + g), y: y0, width: c.width, height: c.height)
            drawCell(r, symbol: nil, text: language.rawValue, fill: fill, border: paused.contains(language) ? Theme.amber : nil)
        }
        // Elapsed time while recording (red) or transcribing (amber).
        switch phase {
        case .recording(_, let since), .transcribing(_, let since):
            let text = DictationDisplay.elapsed(since: since, now: Date())
            let color = phase.isRecording ? Theme.down : Theme.amber
            let a = NSAttributedString(string: text, attributes: [.font: Self.timeFont, .foregroundColor: color])
            let z = a.size()
            let x = gridArea.maxX - 4 + (bounds.maxX - gridArea.maxX - z.width) / 2
            a.draw(at: NSPoint(x: x, y: bounds.midY - z.height / 2))
        case .idle:
            break
        }
    }

    static let timeFont = Theme.mono(11, .semibold)

    private func drawCell(_ r: NSRect, symbol: String?, text: String?, fill: NSColor?, border: NSColor?) {
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        (fill ?? NSColor(hex: 0x1f1f1f)).setFill(); path.fill()
        path.lineWidth = 1
        (border ?? fill ?? Theme.border2).setStroke(); path.stroke()
        let ink: NSColor = fill == nil ? Theme.ink : NSColor(hex: 0x0a0a0a)
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) {
            let tinted = image.tinted(ink)
            let z = tinted.size
            tinted.draw(in: NSRect(x: r.midX - z.width / 2, y: r.midY - z.height / 2, width: z.width, height: z.height))
        } else if let text {
            let a = NSAttributedString(string: text, attributes: [.font: Self.textFont, .foregroundColor: ink])
            let z = a.size()
            a.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2))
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
        // The dictation buttons close the panel first, so the app that had
        // focus gets it back and receives the paste.
        panelView.closePanel = { [weak self] in self?.onOpenedURL?() }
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

/// The panel body, as in the approved mock: the microphone row, the sound
/// outputs (the current one marked), and the dictation row with its pt / en
/// buttons, state, and messages.
final class ControlsPanelView: NSView, WidgetPanelContent {
    private let center: ControlsCenter
    private var subscription: AnyCancellable?
    var closePanel: (() -> Void)?

    static let rowFont = Theme.mono(11)
    static let smallFont = Theme.mono(10)
    static let groupFont = Theme.mono(9.5)
    static let rowHeight: CGFloat = 28
    static let buttonHeight: CGFloat = 20

    private enum Control: Hashable { case mic, output(UInt32), pt, en, copy }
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

    @MainActor
    private func messageLines(width: CGFloat) -> [(String, NSColor)] {
        var out: [(String, NSColor)] = []
        let now = Date()
        let phase = center.dictationPhase
        if phase != .idle { out.append((DictationDisplay.status(phase, now: now), phase.isRecording ? Theme.down : Theme.amber)) }
        if let n = center.dictationNotice(now: now) { out.append((n.text, n.isError ? Theme.down : Theme.muted)) }
        if !center.commandConfigured && !center.isMock { out.append(("No dictation command: set it in Settings › Dictation", Theme.warn)) }
        if let m = center.secureInputMessage { out.append((m, Theme.warn)) }
        for p in center.keys.problems { out.append((p, Theme.down)) }
        var wrapped: [(String, NSColor)] = []
        for (text, color) in out {
            for line in PanelDrawing.wrapped(text, width: width, font: Self.smallFont, maxLines: 3) { wrapped.append((line, color)) }
        }
        return wrapped
    }

    /// The persistent microphone problem, wrapped.
    @MainActor
    private func micProblemLines(width: CGFloat) -> [String] {
        guard let p = center.micProblem else { return [] }
        return PanelDrawing.wrapped(p, width: width, font: Self.smallFont, maxLines: 4)
    }

    private func keysLine(short: Bool) -> String {
        let s = MainActor.assumeIsolated { center.dictationSettings }
        func symbols(_ text: String) -> String? { (try? Hotkey.parse(text))?.symbols }
        var parts: [String] = []
        if let pt = symbols(s.pt) { parts.append("\(pt) \(short ? "pt" : "Portuguese")") }
        if let en = symbols(s.en) { parts.append("\(en) \(short ? "en" : "English")") }
        return parts.isEmpty ? "No dictation keys" : parts.joined(separator: " · ")
    }

    /// A line only when a configured dictation key has no working path
    /// (neither a hotkey nor the event tap). Which path a key uses is an
    /// implementation detail and is not shown; the reasons of a failure are
    /// in `center.keys.problems` (red lines above).
    @MainActor
    private func pathLine() -> String? {
        guard !center.isMock else { return nil }
        let s = center.dictationSettings
        let configured = DictationLanguage.allCases.filter { language in
            let text = language == .pt ? s.pt : s.en
            return (try? Hotkey.parse(text)) != nil
        }
        let missing = configured.filter { center.keys.paths[$0] == nil }
        guard !missing.isEmpty else { return nil }
        return "Keys not registered: " + missing.map(\.rawValue).joined(separator: ", ")
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        MainActor.assumeIsolated {
            var h: CGFloat = Self.rowHeight                       // microphone
            if center.micNoticeVisible() != nil { h += 16 }
            h += CGFloat(micProblemLines(width: width).count) * 15
            h += 22 + CGFloat(max(1, center.outputs.count)) * Self.rowHeight
            if center.outputNoticeVisible() != nil { h += 16 }
            h += 22 + Self.rowHeight                              // dictation
            h += CGFloat(messageLines(width: width).count) * 15
            if center.unpastedText != nil { h += Self.rowHeight }
            if pathLine() != nil { h += 15 }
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
        y = notice(center.outputNoticeVisible(), y)

        // Dictation.
        y = group(y, "Dictation")
        let phase = center.dictationPhase
        var x = w
        for language in [DictationLanguage.en, .pt] {
            let style: ButtonStyle = phase.language == language ? (phase.isRecording ? .red : .amber) : .plain
            let r = buttonRect(language.rawValue, right: x, y: y, symbol: false, minWidth: 34)
            let control: Control = language == .pt ? .pt : .en
            let enabled = !phase.isTranscribing
            drawButton(r, label: language.rawValue, symbol: nil, style: style, hover: enabled && hover == control)
            if enabled { rects.append((control, r)) }
            x = r.minX - 4
        }
        // The mock's text ("⌥Space Portuguese · ⌥⇧Space English"); the short
        // form ("⌥Space pt · ⌥⇧Space en") when it does not fit.
        var keysText = keysLine(short: false)
        if PanelDrawing.width(keysText, Self.rowFont) > x - 10 { keysText = keysLine(short: true) }
        PanelDrawing.text(PanelDrawing.truncate(keysText, x - 10, Self.rowFont), NSPoint(x: 0, y: y + 7), Self.rowFont, Theme.ink)
        y += Self.rowHeight
        for (line, color) in messageLines(width: w) {
            PanelDrawing.text(line, NSPoint(x: 0, y: y), Self.smallFont, color)
            y += 15
        }
        // A transcript that was not pasted (Secure Input, no Accessibility).
        if let text = center.unpastedText {
            let r = buttonRect("Copy", right: w, y: y, symbol: false, minWidth: 44)
            let preview = "Not pasted: \"" + text.replacingOccurrences(of: "\n", with: " ") + "\""
            PanelDrawing.text(PanelDrawing.truncate(preview, r.minX - 10, Self.smallFont), NSPoint(x: 0, y: y + 8),
                              Self.smallFont, Theme.ink)
            drawButton(r, label: "Copy", symbol: nil, style: .plain, hover: hover == .copy)
            rects.append((.copy, r))
            y += Self.rowHeight
        }
        if let p = pathLine() {
            PanelDrawing.text(p, NSPoint(x: 0, y: y), Self.smallFont, Theme.down)
        }
    }

    /// A message line under a row; returns the y below it.
    private func notice(_ n: DictationNotice?, _ y: CGFloat) -> CGFloat {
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

    /// `amber`: the accent (a dictation in progress in that language);
    /// `warn`: the warning state (the microphone is muted on some devices
    /// only).
    private enum ButtonStyle { case plain, selected, red, amber, warn }

    private func buttonRect(_ label: String, right: CGFloat, y: CGFloat, symbol: Bool, minWidth: CGFloat = 0) -> NSRect {
        let w = max(minWidth, ceil(PanelDrawing.width(label, Self.smallFont)) + 16 + (symbol ? 14 : 0))
        return NSRect(x: right - w, y: y + (Self.rowHeight - Self.buttonHeight) / 2, width: w, height: Self.buttonHeight)
    }

    private func drawButton(_ r: NSRect, label: String, symbol: String?, style: ButtonStyle, hover: Bool) {
        let fill: NSColor, ink: NSColor, border: NSColor
        switch style {
        case .plain: (fill, ink, border) = (NSColor(hex: 0x1b1b1b), Theme.ink, Theme.border2)
        case .selected: (fill, ink, border) = (Theme.amber.withAlphaComponent(0.08), Theme.amber, Theme.amber)
        case .red: (fill, ink, border) = (Theme.down, NSColor(hex: 0x0a0a0a), Theme.down)
        case .amber: (fill, ink, border) = (Theme.amber, NSColor(hex: 0x0a0a0a), Theme.amber)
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
            case .copy: center.copyUnpasted()
            case .output(let id):
                if let row = center.outputs.first(where: { $0.id == id }) { center.selectOutput(row) }
            case .pt, .en:
                let language: DictationLanguage = control == .pt ? .pt : .en
                closePanel?()
                // After the panel is gone and the earlier app has focus.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { ControlsCenter.shared.toggleDictation(language) }
                }
            }
        }
        needsDisplay = true
    }
}
