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
    /// The approved mock's 340 points wide; as high as the content (the
    /// player, the lyrics area or note, the switch row), at least the
    /// mock's 210 points.
    var fixedSize: NSSize? {
        let base = SpotifyWidget.panelSize
        let bodyW = base.width - PanelChromeView.padX * 2
        let h = PanelDrawing.dockHeaderHeight + PanelChromeView.padTop + panelView.preferredHeight(width: bodyW)
            + PanelChromeView.padBottom
        return NSSize(width: base.width, height: max(base.height, ceil(h)))
    }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    private let panelView: SpotifyPanelView
    private var lastHeight: CGFloat = 0
    private var subscription: AnyCancellable?

    init(widget: SpotifyWidget) {
        widgetId = widget.id
        panelView = SpotifyPanelView(widget: widget)
        view = panelView
        panelView.onFreeTextEditing = { [weak self] editing in self?.onFreeTextEditing?(editing) }
        lastHeight = fixedSize?.height ?? 0
        // Lyrics found or not change the height;
        // the panel window sizes itself again when the content is installed
        // again.
        subscription = widget.stateChanged.sink { [weak self] in
            guard let self else { return }
            let h = self.fixedSize?.height ?? 0
            if h != self.lastHeight {
                self.lastHeight = h
                self.onViewReplaced?()
            }
        }
    }

    func refresh() { view.needsDisplay = true }
    func endReasonMode() { panelView.close() }
}

/// The panel body, as in the approved mock: the cover (64 points) with the
/// track name, artist and album at its right; the position bar with the
/// elapsed time and the length; the buttons shuffle, previous, play /
/// pause, next, repeat. Shuffle and repeat are amber while they are on.
/// A click on the position bar moves to that point of the track. When there
/// is no track to show, a message takes the place of the track.
///
/// Below the buttons, whatever the tile switch says: the lyrics area (`lyricsAreaHeight`),
/// which scrolls by itself, with the line sung now bright, larger and in the
/// vertical middle, and the earlier and later lines dim; or a one-line note
/// while lyrics are looked up, when the song has no timed lyrics, or when
/// the lookup failed. Nothing while no track plays. At the bottom, the
/// switch "Lyrics on the Dock tile", which controls only the closed tile;
/// the panel shows the lyrics area whatever the switch says.
final class SpotifyPanelView: NSView, WidgetPanelContent {
    private unowned let widget: SpotifyWidget
    private var subscription: AnyCancellable?
    var onFreeTextEditing: ((Bool) -> Void)?
    private var opened = false

    static let nameFont = Theme.mono(12, .semibold)
    static let artistFont = Theme.mono(10.5)
    static let albumFont = Theme.mono(10)
    static let timeFont = Theme.mono(9.5)
    static let messageFont = Theme.mono(10.5)
    static let cover: CGFloat = 64
    static let buttonSize = NSSize(width: 34, height: 24)
    static let buttonGap: CGFloat = 6

    static let lyricFont = Theme.mono(12)
    static let currentLyricFont = Theme.mono(13.5)
    /// The mock's colors: the line sung now white, other lines #55534d.
    static let currentLyricInk = NSColor.white
    static let otherLyricInk = NSColor(hex: 0x55534d)
    static let lyricsAreaHeight: CGFloat = 150
    static let lyricStep: CGFloat = 24
    static let noteHeight: CGFloat = 26
    static let switchRowHeight: CGFloat = 26
    private static let libraryRowHeight: CGFloat = 34
    /// The mock's scroll: 0.35 seconds per line change.
    static let scrollDuration: TimeInterval = 0.35
    /// The bottom of the buttons row.
    private static let controlsBottom: CGFloat = 4 + cover + 14 + 30 + buttonSize.height

    private enum Control: CaseIterable {
        case shuffle, previous, playPause, next, repeating, bar, openSettings, lyricsSwitch, library, libraryAccount
    }
    private var rects: [Control: NSRect] = [:]
    private var libraryHit: (SpotifyLibrarySource.Action, SpotifyLibrarySelection?)?
    private var libraryAccountHit: SpotifyLibrarySource.Action?
    private var hover: Control?
    private var trackingArea: NSTrackingArea?
    private let addHeart = SpotifyAddHeart()
    private let savedHeart = NSImageView()
    private var presentedLibrary: (row: SpotifyLibrarySource.Row, selection: SpotifyLibrarySelection?)?
    private var heartSelection: SpotifyLibrarySelection?

    init(widget: SpotifyWidget) {
        self.widget = widget
        super.init(frame: .zero)
        addHeart.target = self
        addHeart.action = #selector(addToLikedSongs)
        addHeart.isHidden = true
        addSubview(addHeart)

        let savedLabel = "In Liked Songs"
        savedHeart.image = NSImage(systemSymbolName: "heart.fill", accessibilityDescription: savedLabel)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))?
            .tinted(NSColor(hex: 0x1ed760))
        savedHeart.imageScaling = .scaleNone
        savedHeart.toolTip = savedLabel
        savedHeart.setAccessibilityElement(true)
        savedHeart.setAccessibilityRole(.image)
        savedHeart.setAccessibilityLabel(savedLabel)
        savedHeart.isHidden = true
        addSubview(savedHeart)

        subscription = widget.stateChanged.sink { [weak self] in
            MainActor.assumeIsolated { self?.updateLibraryPresentation() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func preferredHeight(width: CGFloat) -> CGFloat { barY + 30 + Self.buttonSize.height + 4 + extraHeight }

    /// What the panel shows below the buttons for lyrics.
    private enum LyricsPart: Equatable {
        case none
        case area
        case note(String)
    }

    @MainActor
    private var lyricsPart: LyricsPart {
        let state = widget.lyricsState
        if state.lyrics != nil, widget.shownLyrics != nil { return .area }
        if let note = state.panelNote(now: Date()) { return .note(note) }
        return .none
    }

    /// The height below the buttons: the lyrics area or note and the switch
    /// row.
    var extraHeight: CGFloat {
        MainActor.assumeIsolated {
            let part: CGFloat
            switch lyricsPart {
            case .none: part = 0
            case .area: part = 8 + Self.lyricsAreaHeight
            case .note: part = Self.noteHeight
            }
            return part + 6 + Self.switchRowHeight + (showsLibrary ? Self.libraryRowHeight : 0)
                + (widget.library.accountRow != nil ? Self.libraryRowHeight : 0)
        }
    }

    @MainActor
    private var showsLibrary: Bool {
        if widget.library.isConnecting || widget.library.hasLibraryNotice { return true }
        guard case .running(let snapshot) = widget.status else { return false }
        return snapshot.playback != .stopped && snapshot.track != nil
    }

    /// The scroll position of the lyrics area, in lines, and its animation.
    private var scrollFrom: Double = 0
    private var scrollTo: Double = 0
    private var scrollStart = Date.distantPast
    private var scrollLyrics: SyncedLyrics?
    private var animationTimer: Timer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated {
            if window != nil {
                if !opened {
                    opened = true
                    widget.panelOpened()
                    updateLibraryPresentation()
                }
            } else {
                close()
            }
        }
    }

    @MainActor
    func close() {
        guard opened else { return }
        opened = false
        libraryHit = nil
        libraryAccountHit = nil
        updateLibraryPresentation()
        widget.panelClosed()
        animationTimer?.invalidate()
        animationTimer = nil
        scrollLyrics = nil
    }

    private var barY: CGFloat { 4 + Self.cover + 14 }

    override func layout() {
        super.layout()
        let frame = NSRect(x: bounds.width - Self.buttonSize.width, y: Self.controlsBottom + 11,
                           width: Self.buttonSize.width, height: Self.buttonSize.height)
        addHeart.frame = frame
        savedHeart.frame = frame
    }

    @MainActor
    private func updateLibraryPresentation() {
        // Retry-After can expire between AppKit passes. Both the label and
        // heart use the row captured on a widget update, after its normal poll.
        presentedLibrary = opened && showsLibrary ? (widget.library.row, widget.library.selection) : nil
        let row = presentedLibrary?.row
        let hideAdd = row?.action != .like
        let selection = !hideAdd && row?.enabled == true ? presentedLibrary?.selection : nil
        if selection == nil || selection != heartSelection {
            addHeart.setHovered(false)
        }
        if addHeart.isHidden != hideAdd || addHeart.isEnabled != (selection != nil) {
            addHeart.isHidden = hideAdd
            addHeart.isEnabled = selection != nil
            window?.invalidateCursorRects(for: addHeart)
        }
        heartSelection = selection
        savedHeart.isHidden = row?.isSaved != true
        needsDisplay = true
    }

    @objc private func addToLikedSongs() {
        MainActor.assumeIsolated {
            guard let heartSelection else { return }
            widget.spotifyLibraryAction(.like, selection: heartSelection, window: window, editing: { _ in })
        }
    }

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
        libraryHit = nil
        libraryAccountHit = nil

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
            drawBelowControls(width: w)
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
        drawBelowControls(width: w)
    }

    // MARK: Lyrics

    /// The lyrics area or note, then the switch row.
    @MainActor
    private func drawBelowControls(width w: CGFloat) {
        var y = Self.controlsBottom + 6
        if let presentedLibrary {
            drawLibraryRow(presentedLibrary.row, control: .library, at: y, width: w)
            y += Self.libraryRowHeight
        }
        if let account = widget.library.accountRow {
            drawLibraryRow(account, control: .libraryAccount, at: y, width: w)
            y += Self.libraryRowHeight
        }
        switch lyricsPart {
        case .none:
            break
        case .area:
            y += 2
            let area = NSRect(x: 0, y: y, width: w, height: Self.lyricsAreaHeight)
            drawLyricsArea(area)
            y = area.maxY + 6
        case .note(let note):
            separator(at: y, width: w)
            PanelDrawing.text(PanelDrawing.truncate(note, w, Self.messageFont), NSPoint(x: 0, y: y + 7), Self.messageFont, Theme.faint)
            y += Self.noteHeight
        }
        drawSwitchRow(NSRect(x: 0, y: y, width: w, height: Self.switchRowHeight))
    }

    @MainActor
    private func drawLibraryRow(_ row: SpotifyLibrarySource.Row, control: Control, at y: CGFloat, width: CGFloat) {
        separator(at: y, width: width)
        var textWidth = width
        if row.action == .like || row.isSaved {
            textWidth -= Self.buttonSize.width + 10
        } else if let action = row.action {
            let buttonWidth = ceil(PanelDrawing.width(action.title, Self.timeFont)) + 24
            let button = NSRect(x: width - buttonWidth, y: y + 5, width: buttonWidth, height: Self.buttonSize.height)
            drawTextButton(button, label: action.title, hover: hover == control && row.enabled, enabled: row.enabled)
            if row.enabled {
                rects[control] = button
                if control == .library { libraryHit = (action, presentedLibrary?.selection) }
                if control == .libraryAccount { libraryAccountHit = action }
            }
            textWidth = button.minX - 10
        }
        let lines = PanelDrawing.wrapped(row.text, width: textWidth, font: Self.messageFont, maxLines: 2)
        let firstY = y + (lines.count == 1 ? 10 : 3)
        for (index, line) in lines.enumerated() {
            PanelDrawing.text(line, NSPoint(x: 0, y: firstY + CGFloat(index) * 14), Self.messageFont, Theme.muted)
        }
    }

    private func separator(at y: CGFloat, width w: CGFloat) {
        Theme.border2.setFill()
        NSRect(x: 0, y: y, width: w, height: 1).fill()
    }

    @MainActor
    private func drawLyricsArea(_ area: NSRect) {
        guard let (lyrics, position) = widget.shownLyrics else { return }
        separator(at: area.minY - 2, width: area.width)
        // The line sung now; -1 before the first line (the pause mark).
        let index = lyrics.currentIndex(at: position) ?? -1
        let now = Date()
        let scroll = scrollPosition(to: Double(index), lyrics: lyrics, now: now)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: area).addClip()
        let middle = area.midY
        let visible = Int((area.height / Self.lyricStep / 2).rounded(.up)) + 1
        let first = max(-1, Int(scroll.rounded(.down)) - visible)
        let last = min(lyrics.lines.count - 1, Int(scroll.rounded(.up)) + visible)
        if first <= last {
            for i in first...last {
                let isCurrent = i == index
                let text = i < 0 ? LyricsDisplay.pauseMark : LyricsDisplay.text(lyrics.lines[i])
                // Only the pause mark of "before the first line" is drawn at -1.
                if i < 0 && index >= 0 && scroll >= 0 { continue }
                let font = isCurrent ? Self.currentLyricFont : Self.lyricFont
                let color = isCurrent ? Self.currentLyricInk : Self.otherLyricInk
                let lineMiddle = middle + CGFloat(Double(i) - scroll) * Self.lyricStep
                let y = lineMiddle - (font.ascender - font.descender) / 2
                PanelDrawing.text(PanelDrawing.truncate(text, area.width, font), NSPoint(x: area.minX, y: y), font, color)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The scroll position (in lines) at `now`: it moves from the previous
    /// line to `target` in `scrollDuration` with an ease-out curve, and
    /// redraws about 60 times a second while it moves.
    @MainActor
    private func scrollPosition(to target: Double, lyrics: SyncedLyrics, now: Date) -> Double {
        if scrollLyrics != lyrics {
            // New lyrics (another track): no scroll from the old position.
            scrollLyrics = lyrics
            scrollFrom = target
            scrollTo = target
            scrollStart = .distantPast
        }
        let current = interpolatedScroll(now: now)
        if target != scrollTo {
            scrollFrom = current
            scrollTo = target
            scrollStart = now
            startAnimation()
            return scrollFrom
        }
        return current
    }

    private func interpolatedScroll(now: Date) -> Double {
        let t = min(1, max(0, now.timeIntervalSince(scrollStart) / Self.scrollDuration))
        let eased = 1 - pow(1 - t, 3)
        return scrollFrom + (scrollTo - scrollFrom) * eased
    }

    private func startAnimation() {
        guard animationTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.needsDisplay = true
                if Date().timeIntervalSince(self.scrollStart) > Self.scrollDuration {
                    timer.invalidate()
                    self.animationTimer = nil
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        animationTimer = t
    }

    /// "Lyrics on the Dock tile" and a switch: green with the knob at the
    /// right while on, gray with the knob at the left while off. The whole
    /// row is the control.
    @MainActor
    private func drawSwitchRow(_ row: NSRect) {
        separator(at: row.minY, width: row.width)
        let on = widget.showLyrics
        let hovered = hover == .lyricsSwitch
        let label = SpotifyWidget.lyricsSwitchTitle
        let labelY = row.midY - (Self.messageFont.ascender - Self.messageFont.descender) / 2 + 1
        PanelDrawing.text(label, NSPoint(x: 0, y: labelY), Self.messageFont, hovered ? Theme.ink : Theme.muted)
        let size = NSSize(width: 30, height: 16)
        let track = NSRect(x: row.maxX - size.width, y: row.midY - size.height / 2 + 1, width: size.width, height: size.height)
        let path = NSBezierPath(roundedRect: track, xRadius: size.height / 2, yRadius: size.height / 2)
        (on ? SpotifyTileFace.green : NSColor(hex: 0x2a2a2a)).setFill()
        path.fill()
        if hovered {
            let border = NSBezierPath(roundedRect: track.insetBy(dx: -1.5, dy: -1.5), xRadius: size.height / 2 + 1.5,
                                      yRadius: size.height / 2 + 1.5)
            border.lineWidth = 1
            Theme.amber.setStroke()
            border.stroke()
        }
        let knob: CGFloat = size.height - 4
        let knobX = on ? track.maxX - 2 - knob : track.minX + 2
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: knobX, y: track.minY + 2, width: knob, height: knob)).fill()
        rects[.lyricsSwitch] = row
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

    private func drawTextButton(_ r: NSRect, label: String, hover: Bool, enabled: Bool = true) {
        NSColor(hex: 0x1b1b1b).setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5); path.lineWidth = 1
        (hover ? Theme.amber : Theme.border2).setStroke(); path.stroke()
        let a = NSAttributedString(string: label, attributes: [.font: Self.timeFont, .foregroundColor: enabled ? Theme.ink : Theme.faint])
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
        let overAddHeart = !addHeart.isHidden && addHeart.isEnabled && addHeart.frame.contains(p)
        (hit != nil || overAddHeart ? NSCursor.pointingHand : NSCursor.arrow).set()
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
            case .lyricsSwitch: widget.toggleShowLyrics()
            case .library:
                if event.clickCount == 1, let (action, selection) = libraryHit {
                    widget.spotifyLibraryAction(action, selection: selection, window: window) { [weak self] editing in
                        self?.onFreeTextEditing?(editing)
                    }
                }
            case .libraryAccount:
                if event.clickCount == 1, let action = libraryAccountHit {
                    widget.spotifyLibraryAction(action, selection: nil, window: window, editing: { _ in })
                }
            case .bar:
                if let r = rects[.bar], r.width > 0 { widget.seek(fraction: Double((p.x - r.minX) / r.width)) }
            }
        }
        needsDisplay = true
    }
}

private final class SpotifyAddHeart: NSButton {
    private var hoverTracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        let label = SpotifyLibrarySource.Action.like.title
        title = ""
        image = NSImage(systemSymbolName: "heart", accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        imagePosition = .imageOnly
        contentTintColor = Theme.ink
        isBordered = false
        sendAction(on: .leftMouseDown)
        toolTip = label
        setAccessibilityLabel(label)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.borderWidth = 1
        layer?.borderColor = Theme.border2.cgColor
        layer?.backgroundColor = NSColor(hex: 0x1b1b1b).cgColor
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        hoverTracking = tracking
    }

    func setHovered(_ hovered: Bool) {
        layer?.borderColor = (hovered && !isHidden && isEnabled ? Theme.amber : Theme.border2).cgColor
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseMoved(with event: NSEvent) { setHovered(bounds.contains(convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 { super.mouseDown(with: event) }
    }
}
