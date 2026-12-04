import AppKit
import Combine
import FreeDeskCore

/// The panel's content for one opening.
@MainActor
final class SpotifyPanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    var title: String { "Spotify" }
    var headerRight: String? { "double-click opens Spotify" }
    var fixedSize: NSSize? { SpotifyWidget.panelSize }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: SpotifyWidget) {
        widgetId = widget.id
        view = SpotifyPanelView(widget: widget)
    }

    func refresh() { view.needsDisplay = true }
    func endReasonMode() {}
}

/// The panel body, as in the approved mock: the cover (64 points) with the
/// track name, artist and album at its right; the position bar with the
/// elapsed time and the length; the buttons shuffle, previous, play /
/// pause, next, repeat. Shuffle and repeat are amber while they are on.
/// A click on the position bar moves to that point of the track. When there
/// is no track to show, a message takes the place of the track.
final class SpotifyPanelView: NSView, WidgetPanelContent {
    private unowned let widget: SpotifyWidget
    private var subscription: AnyCancellable?

    static let nameFont = Theme.mono(12, .semibold)
    static let artistFont = Theme.mono(10.5)
    static let albumFont = Theme.mono(10)
    static let timeFont = Theme.mono(9.5)
    static let messageFont = Theme.mono(10.5)
    static let cover: CGFloat = 64
    static let buttonSize = NSSize(width: 34, height: 24)
    static let buttonGap: CGFloat = 6

    private enum Control: CaseIterable { case shuffle, previous, playPause, next, repeating, bar, openSettings }
    private var rects: [Control: NSRect] = [:]
    private var hover: Control?
    private var trackingArea: NSTrackingArea?

    init(widget: SpotifyWidget) {
        self.widget = widget
        super.init(frame: .zero)
        subscription = widget.stateChanged.sink { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func preferredHeight(width: CGFloat) -> CGFloat { barY + 30 + Self.buttonSize.height + 4 }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated {
            if window != nil { widget.panelOpened() } else { widget.panelClosed() }
        }
    }

    private var barY: CGFloat { 4 + Self.cover + 14 }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated { drawContent() }
    }

    @MainActor
    private func drawContent() {
        let w = bounds.width
        let status = widget.status
        let controls = SpotifyDisplay.controls(status)
        let shown = SpotifyDisplay.shownTrack(status)
        rects = [:]

        // Cover and text.
        let coverRect = NSRect(x: 0, y: 4, width: Self.cover, height: Self.cover)
        drawCover(in: coverRect, image: widget.artwork.image(shown?.track.artworkURL))
        let textX = coverRect.maxX + 10
        let textW = w - textX
        let message = SpotifyDisplay.panelMessage(status)
        let messageColor: NSColor
        switch status {
        case .permissionDenied: messageColor = Theme.warn
        case .noAnswer, .failed: messageColor = Theme.down
        default: messageColor = Theme.faint
        }
        if let t = shown?.track {
            // Name, artist, album, and below them the state line while
            // Spotify does not run; the block is centered on the cover.
            let state = stateLine(status)
            var rows: [(String, NSFont, NSColor, CGFloat)] = [
                (t.name, Self.nameFont, Theme.ink, 18),
                (t.artist, Self.artistFont, Theme.muted, 16),
            ]
            if !t.album.isEmpty { rows.append((t.album, Self.albumFont, Theme.faint, 15)) }
            if let state { rows.append((state, Self.messageFont, Theme.muted, 15)) }
            let height = rows.dropLast().reduce(0) { $0 + $1.3 } + 14
            var y = coverRect.midY - height / 2 - 1
            for (text, font, color, step) in rows {
                PanelDrawing.text(PanelDrawing.truncate(text, textW, font), NSPoint(x: textX, y: y), font, color)
                y += step
            }
        } else if let message {
            var y = coverRect.minY + 6
            for line in PanelDrawing.wrapped(message, width: textW, font: Self.messageFont, maxLines: 4) {
                PanelDrawing.text(line, NSPoint(x: textX, y: y), Self.messageFont, messageColor)
                y += 15
            }
        }

        // Position bar and times.
        let duration = shown?.track.duration ?? 0
        let position = widget.shownPosition
        let bar = NSRect(x: 0, y: barY, width: w, height: 4)
        let barOn = controls.canControl && duration > 0
        let barHover = hover == .bar && barOn
        let drawn = barHover ? bar.insetBy(dx: 0, dy: -1) : bar
        NSColor(hex: 0x2a2a2a).setFill()
        NSBezierPath(roundedRect: drawn, xRadius: drawn.height / 2, yRadius: drawn.height / 2).fill()
        if duration > 0 {
            let fraction = min(1, max(0, position / duration))
            var filled = drawn
            filled.size.width = max(drawn.height, drawn.width * fraction)
            (barHover ? Theme.amber : (barOn ? Theme.ink : Theme.faint)).setFill()
            NSBezierPath(roundedRect: filled, xRadius: drawn.height / 2, yRadius: drawn.height / 2).fill()
        }
        if barOn { rects[.bar] = bar.insetBy(dx: 0, dy: -6) }
        if shown != nil {
            PanelDrawing.text(SpotifyDisplay.time(position), NSPoint(x: 0, y: barY + 8), Self.timeFont, Theme.faint)
            let total = duration > 0 ? SpotifyDisplay.time(duration) : ""
            PanelDrawing.text(total, NSPoint(x: w - PanelDrawing.width(total, Self.timeFont), y: barY + 8), Self.timeFont, Theme.faint)
        }

        // Denied: one button that opens the Automation pane in place of the
        // player buttons, which cannot work without the permission.
        if case .permissionDenied = status {
            let label = "Open Automation settings"
            let bw = ceil(PanelDrawing.width(label, Self.timeFont)) + 24
            let r = NSRect(x: floor((w - bw) / 2), y: barY + 30, width: bw, height: Self.buttonSize.height)
            drawTextButton(r, label: label, hover: hover == .openSettings)
            rects[.openSettings] = r
            return
        }

        // Buttons.
        let order: [(Control, String, Bool, Bool)] = [
            (.shuffle, "shuffle", controls.canControl, controls.shuffleOn),
            (.previous, "backward.end.fill", controls.canControl, false),
            (.playPause, controls.playGlyph == SpotifyDisplay.pauseGlyph ? "pause.fill" : "play.fill", controls.canPlay, false),
            (.next, "forward.end.fill", controls.canControl, false),
            (.repeating, "repeat", controls.canControl, controls.repeatOn),
        ]
        let s = Self.buttonSize
        let total = CGFloat(order.count) * s.width + CGFloat(order.count - 1) * Self.buttonGap
        var x = floor((w - total) / 2)
        let y = barY + 30
        for (control, symbol, enabled, on) in order {
            let r = NSRect(x: x, y: y, width: s.width, height: s.height)
            drawButton(r, symbol: symbol, enabled: enabled, on: on, hover: hover == control && enabled)
            if enabled { rects[control] = r }
            x += s.width + Self.buttonGap
        }
    }

    /// A short line under the track while it is not playing in Spotify.
    @MainActor
    private func stateLine(_ status: SpotifyStatus) -> String? {
        switch status {
        case .notRunning: return "Not running · Play starts Spotify"
        case .starting: return "Starting Spotify…"
        default: return nil
        }
    }

    private func drawCover(in r: NSRect, image: NSImage?) {
        let path = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let image {
            image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            Theme.surface2.setFill(); r.fill()
            let a = NSAttributedString(string: "♫", attributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: Theme.faint])
            let z = a.size()
            a.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2))
        }
        NSGraphicsContext.restoreGraphicsState()
        let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        border.lineWidth = 1
        Theme.border2.setStroke(); border.stroke()
    }

    private func drawButton(_ r: NSRect, symbol: String, enabled: Bool, on: Bool, hover: Bool) {
        // "On" (shuffle, repeat): amber icon on an amber-tinted fill. Hover:
        // amber border only, so a hovered button that is off does not look on.
        let fill: NSColor = on ? Theme.amber.withAlphaComponent(0.14) : NSColor(hex: 0x1b1b1b)
        fill.setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5); path.lineWidth = 1
        (hover ? Theme.amber : (on ? Theme.amber.withAlphaComponent(0.45) : Theme.border2)).setStroke(); path.stroke()
        let ink: NSColor = !enabled ? Theme.faint.withAlphaComponent(0.6) : (on ? Theme.amber : Theme.ink)
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) else { return }
        let tinted = image.tinted(ink)
        let z = tinted.size
        tinted.draw(in: NSRect(x: r.midX - z.width / 2, y: r.midY - z.height / 2, width: z.width, height: z.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawTextButton(_ r: NSRect, label: String, hover: Bool) {
        NSColor(hex: 0x1b1b1b).setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5); path.lineWidth = 1
        (hover ? Theme.amber : Theme.border2).setStroke(); path.stroke()
        let a = NSAttributedString(string: label, attributes: [.font: Self.timeFont, .foregroundColor: Theme.ink])
        let z = a.size()
        a.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2))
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
        hover = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    private func updateHover(_ p: NSPoint) {
        let hit = Control.allCases.first { rects[$0]?.contains(p) == true }
        if hit != hover {
            hover = hit
            needsDisplay = true
        }
        (hit != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let control = Control.allCases.first(where: { rects[$0]?.contains(p) == true }) else { return }
        MainActor.assumeIsolated {
            switch control {
            case .shuffle: widget.toggleShuffle()
            case .previous: widget.previous()
            case .playPause: widget.playPause()
            case .next: widget.next()
            case .repeating: widget.toggleRepeat()
            case .openSettings: NSWorkspace.shared.open(Permission.automationSpotify.settingsURL)
            case .bar:
                if let r = rects[.bar], r.width > 0 { widget.seek(fraction: Double((p.x - r.minX) / r.width)) }
            }
        }
        needsDisplay = true
    }
}
