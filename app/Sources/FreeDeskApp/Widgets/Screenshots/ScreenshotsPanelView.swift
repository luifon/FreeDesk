import AppKit
import Combine
import FreeDeskCore

/// The panel's content for one opening.
@MainActor
final class ScreenshotsPanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    private unowned let widget: ScreenshotsWidget
    var title: String { "Screenshots" }
    var headerRight: String? { "folder: \(widget.folderText)" }
    var fixedSize: NSSize? { ScreenshotsWidget.panelSize }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: ScreenshotsWidget) {
        self.widget = widget
        widgetId = widget.id
        view = ScreenshotsPanelView(widget: widget)
    }

    func refresh() { view.needsLayout = true; view.needsDisplay = true }
    func endReasonMode() {}
}

/// The panel body, as in the approved mock: a grid of thumbnails, three
/// per row, newest first, each with the time it was taken; below it a note
/// on what the widget does. The grid scrolls when the list is longer than
/// the panel. A problem with the folder or the macOS settings is shown in
/// red above the grid.
final class ScreenshotsPanelView: NSView, WidgetPanelContent {
    private unowned let widget: ScreenshotsWidget
    private let scroll = NSScrollView()
    private let grid: ScreenshotGridView
    private var subscription: AnyCancellable?
    private var timer: Timer?

    static let noteFont = Theme.mono(10)
    static let problemFont = Theme.mono(10.5)
    static let lineHeight: CGFloat = 14

    init(widget: ScreenshotsWidget) {
        self.widget = widget
        grid = ScreenshotGridView(widget: widget)
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = grid
        addSubview(scroll)
        subscription = widget.stateChanged.sink { [weak self] in
            self?.needsLayout = true
            self?.needsDisplay = true
            self?.grid.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func preferredHeight(width: CGFloat) -> CGFloat { ScreenshotsWidget.panelSize.height }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        MainActor.assumeIsolated { widget.reapplyIfChanged() }
        // The clipboard can change in another app while the panel is open;
        // the "⌘V" mark follows it.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.grid.needsDisplay = true }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The note follows the two settings: with the macOS setting off, macOS
    /// saves screenshots where its own settings say, and this panel lists
    /// only what is in the folder.
    @MainActor private var noteText: String {
        let saved = widget.changesMacOSSettings
            ? "Each new screenshot (⇧⌘4) is saved to this folder at once"
            : "macOS saves screenshots where its own settings say; new screenshots that land in this folder are listed here"
        let copied = widget.copiesToClipboard
            ? (widget.changesMacOSSettings ? " and copied to the clipboard, so ⌘V works right away." : " and copied to the clipboard.")
            : "."
        let click = widget.copiesToClipboard ? " Click a thumbnail to copy it again; drag it into any app." : " Click a thumbnail to copy it; drag it into any app."
        return saved + copied + click
    }

    @MainActor private func problemLines(width: CGFloat) -> [String] {
        guard let p = widget.problem else { return [] }
        return PanelDrawing.wrapped(p, width: width, font: Self.problemFont, maxLines: 3)
    }

    override func layout() {
        super.layout()
        MainActor.assumeIsolated {
            let w = bounds.width
            let top = CGFloat(problemLines(width: w).count) * Self.lineHeight + (widget.problem != nil ? 6 : 0)
            let notes = CGFloat(PanelDrawing.wrapped(noteText, width: w, font: Self.noteFont, maxLines: 3).count)
            let bottom = notes * Self.lineHeight + 8
            scroll.frame = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top - bottom))
            grid.frame = NSRect(x: 0, y: 0, width: w, height: max(scroll.frame.height, grid.contentHeight(width: w)))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated {
            let w = bounds.width
            var y: CGFloat = 0
            for line in problemLines(width: w) {
                PanelDrawing.text(line, NSPoint(x: 0, y: y), Self.problemFont, Theme.down)
                y += Self.lineHeight
            }
            let lines = PanelDrawing.wrapped(noteText, width: w, font: Self.noteFont, maxLines: 3)
            y = bounds.height - CGFloat(lines.count) * Self.lineHeight
            for line in lines {
                PanelDrawing.text(line, NSPoint(x: 0, y: y), Self.noteFont, Theme.faint)
                y += Self.lineHeight
            }
        }
    }
}

/// The thumbnails. Hover: amber border and a pointer cursor. A screenshot
/// that is on the clipboard now (copied by FreeDesk, and nothing copied
/// since) has an amber `⌘V` mark. Click copies again; drag (more than 4
/// points) starts a file drag.
final class ScreenshotGridView: NSView, NSDraggingSource {
    private unowned let widget: ScreenshotsWidget
    static let columns = 3
    static let gap: CGFloat = 6
    static let timeFont = Theme.mono(9.5, .semibold)
    static let markFont = Theme.mono(9, .semibold)
    static let emptyFont = Theme.mono(10.5)

    private var hover: Int?
    private var trackingArea: NSTrackingArea?
    /// The file under the pointer at mouse-down, by identity: the grid can
    /// change (a new screenshot arrives first) before the drag or the
    /// mouse-up.
    private var down: (id: ScreenshotIdentity, point: NSPoint)?

    init(widget: ScreenshotsWidget) {
        self.widget = widget
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func cellSize(width: CGFloat) -> NSSize {
        let w = floor((width - gap * CGFloat(columns - 1)) / CGFloat(columns))
        return NSSize(width: w, height: round(w * 10 / 16))
    }

    @MainActor func contentHeight(width: CGFloat) -> CGFloat {
        let n = widget.recent.count
        guard n > 0 else { return 0 }
        let rows = (n + Self.columns - 1) / Self.columns
        return CGFloat(rows) * Self.cellSize(width: width).height + CGFloat(rows - 1) * Self.gap
    }

    private func cellRect(_ i: Int) -> NSRect {
        let s = Self.cellSize(width: bounds.width)
        let col = i % Self.columns, row = i / Self.columns
        return NSRect(x: CGFloat(col) * (s.width + Self.gap), y: CGFloat(row) * (s.height + Self.gap), width: s.width, height: s.height)
    }

    @MainActor private func index(at p: NSPoint) -> Int? {
        (0..<widget.recent.count).first { cellRect($0).contains(p) }
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated { drawContent() }
    }

    @MainActor private func drawContent() {
        let files = widget.recent
        if files.isEmpty {
            let text = widget.problem != nil ? "No screenshots to show."
                : widget.changesMacOSSettings ? "No screenshots in this folder yet. ⇧⌘4 saves one here."
                : "No screenshots in this folder yet."
            var y: CGFloat = 8
            for line in PanelDrawing.wrapped(text, width: bounds.width, font: Self.emptyFont, maxLines: 3) {
                PanelDrawing.text(line, NSPoint(x: 0, y: y), Self.emptyFont, Theme.faint)
                y += 15
            }
            return
        }
        let now = Date()
        for (i, f) in files.enumerated() {
            let r = cellRect(i)
            guard r.intersects(visibleRect) else { continue }
            drawCell(r, file: f, image: widget.thumbnails.image(for: f), hover: hover == i,
                     onClipboard: widget.isOnClipboard(f), now: now)
        }
    }

    @MainActor private func drawCell(_ r: NSRect, file: ScreenshotFile, image: NSImage?, hover: Bool, onClipboard: Bool, now: Date) {
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSGradient(starting: NSColor(hex: 0x2d3440), ending: NSColor(hex: 0x1a1f26))?.draw(in: r, angle: -45)
        if let image, image.size.width > 0, image.size.height > 0 {
            // Fill the cell, keeping the aspect ratio; the image is centered.
            let scale = max(r.width / image.size.width, r.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let dest = NSRect(x: r.midX - size.width / 2, y: r.midY - size.height / 2, width: size.width, height: size.height)
            image.draw(in: dest, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        // The time on a dark strip, as the mock's label.
        let time = Self.timeText(file.created, now: now)
        let tw = ceil(PanelDrawing.width(time, Self.timeFont)) + 10
        let strip = NSRect(x: r.minX, y: r.maxY - 17, width: tw, height: 17)
        NSColor(white: 0, alpha: 0.62).setFill()
        NSBezierPath(roundedRect: strip, xRadius: 4, yRadius: 4).fill()
        PanelDrawing.text(time, NSPoint(x: strip.minX + 5, y: strip.minY + 2), Self.timeFont, NSColor(hex: 0xd0d0d0))
        if onClipboard {
            let mark = "⌘V"
            let mw = ceil(PanelDrawing.width(mark, Self.markFont)) + 10
            let m = NSRect(x: r.maxX - mw - 4, y: r.minY + 4, width: mw, height: 16)
            NSColor(white: 0, alpha: 0.7).setFill()
            NSBezierPath(roundedRect: m, xRadius: 4, yRadius: 4).fill()
            let mb = NSBezierPath(roundedRect: m.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            mb.lineWidth = 1
            Theme.amber.setStroke(); mb.stroke()
            PanelDrawing.text(mark, NSPoint(x: m.minX + 5, y: m.minY + 2), Self.markFont, Theme.amber)
        }
        NSGraphicsContext.restoreGraphicsState()
        let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        border.lineWidth = hover ? 1.5 : 1
        (hover ? Theme.amber : Theme.border2).setStroke()
        border.stroke()
    }

    /// `20:41` today, `Wed 20:41` within the last 6 days, `3 Dec 20:41`
    /// before that.
    static func timeText(_ d: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        if calendar.isDate(d, inSameDayAs: now) {
            f.dateFormat = "HH:mm"
        } else if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day, days < 7 {
            f.dateFormat = "EEE HH:mm"
        } else {
            f.dateFormat = "d MMM HH:mm"
        }
        return f.string(from: d)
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
        toolTip = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    private func updateHover(_ p: NSPoint) {
        MainActor.assumeIsolated {
            let hit = index(at: p)
            if hit != hover {
                hover = hit
                toolTip = hit.map { widget.recent[$0].name }
                needsDisplay = true
            }
            (hit != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        down = MainActor.assumeIsolated { index(at: p).map { (widget.recent[$0].identity, p) } }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = down else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - d.point.x, p.y - d.point.y) > 4 else { return }
        down = nil
        MainActor.assumeIsolated {
            guard let f = widget.file(d.id), let url = widget.url(of: f) else { return }
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let image = widget.thumbnails.image(for: f) ?? NSWorkspace.shared.icon(forFile: url.path)
            let frame = widget.recent.firstIndex { $0.identity == d.id }.map { cellRect($0) }
                ?? NSRect(x: p.x - 40, y: p.y - 25, width: 80, height: 50)
            item.setDraggingFrame(frame, contents: image)
            beginDraggingSession(with: [item], event: event, source: self)
            freedeskLog("screenshots: drag started: \(f.name)")
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let d = down else { return }
        down = nil
        let p = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated {
            // The click copies the file pressed, also when the grid moved;
            // a release over another thumbnail copies nothing.
            guard let f = widget.file(d.id), let i = index(at: p), widget.recent[i].identity == d.id else { return }
            widget.copyAgain(f)
        }
        needsDisplay = true
    }

    // MARK: NSDraggingSource

    /// Copy only: a drop in Finder copies the file and leaves it in the
    /// screenshot folder.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
