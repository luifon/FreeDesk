import AppKit
import Combine
import FreeDeskCore

/// The panel body, as in the approved mock: a three-line text field, the
/// button "Add to queue (⌘↩)" at the right below it, the queued notes
/// (newest first, the text at the left and the time at the right, a line
/// between rows), and a note about when a note leaves the list. The list
/// scrolls when it is taller than the panel. A problem with the files shows
/// in amber, a failed add in red, between the button and the list.
final class QuickNotePanelView: NSView, WidgetPanelContent {
    private unowned let widget: QuickNoteWidget
    private var subscription: AnyCancellable?

    static let inputFont = Theme.mono(11)
    static let messageFont = Theme.mono(10)
    static let noteFont = Theme.mono(10)
    static let inputHeight: CGFloat = 3 * 15 + 10
    static let gap: CGFloat = 6
    static let note = "A note leaves this list when the program that sorts the queue marks it done, or when you remove it with ×. "
        + "The queue is quick-notes.jsonl in FreeDesk's support folder."

    private let inputScroll = NSScrollView()
    private let input = QuickNoteTextView()
    private let addButton = QuickNoteButton(title: "Add to queue (⌘↩)")
    private let listScroll = NSScrollView()
    private let rows: QuickNoteRowsView

    init(widget: QuickNoteWidget) {
        self.widget = widget
        rows = QuickNoteRowsView(widget: widget)
        super.init(frame: .zero)

        input.font = Self.inputFont
        input.textColor = Theme.ink
        input.insertionPointColor = Theme.amber
        input.drawsBackground = false
        input.isRichText = false
        input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.textContainerInset = NSSize(width: 3, height: 4)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.placeholder = "Write it down; it stays queued until it is sorted"
        input.string = widget.draft
        widget.draftField = input
        input.onSubmit = { [weak self] in self?.submit() }
        input.onChange = { [weak self] text in self?.widget.draft = text }

        inputScroll.documentView = input
        inputScroll.drawsBackground = false
        inputScroll.hasVerticalScroller = true
        inputScroll.scrollerStyle = .overlay
        inputScroll.autohidesScrollers = true
        inputScroll.borderType = .noBorder
        addSubview(inputScroll)

        addButton.onClick = { [weak self] in self?.submit() }
        addSubview(addButton)

        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.scrollerStyle = .overlay
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.horizontalScrollElasticity = .none
        listScroll.documentView = rows
        addSubview(listScroll)
        rows.onHeightChange = { [weak self] in self?.reload() }

        subscription = widget.changed.sink { [weak self] in self?.reload() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func preferredHeight(width: CGFloat) -> CGFloat {
        QuickNoteWidget.panelSize.height - PanelDrawing.dockHeaderHeight - PanelChromeView.padTop - PanelChromeView.padBottom
    }

    /// The text field takes the typing when the panel opens.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self.input)
            self.input.setSelectedRange(NSRange(location: (self.input.string as NSString).length, length: 0))
        }
    }

    private func submit() {
        MainActor.assumeIsolated {
            widget.draft = input.string
            if widget.addDraft() {
                input.string = ""
                input.needsDisplay = true
                listScroll.contentView.scroll(to: .zero)
            }
            reload()
        }
    }

    func reload() {
        needsLayout = true
        needsDisplay = true
        rows.needsDisplay = true
    }

    // MARK: Layout and drawing

    /// The message line between the button and the list.
    private var message: (text: String, color: NSColor)? {
        MainActor.assumeIsolated {
            if let e = widget.addError { return (e, Theme.down) }
            if let p = widget.problem { return (p, Theme.amber) }
            return nil
        }
    }

    private func messageLines(_ width: CGFloat) -> [String] {
        guard let m = message else { return [] }
        return PanelDrawing.wrapped(m.text, width: width, font: Self.messageFont, maxLines: 3)
    }

    private func noteLines(_ width: CGFloat) -> [String] {
        PanelDrawing.wrapped(Self.note, width: width, font: Self.noteFont, maxLines: 3)
    }

    private var messageLineH: CGFloat { ceil(Self.messageFont.boundingRectForFont.height) }

    private var inputRect: NSRect { NSRect(x: 0, y: 2, width: bounds.width, height: Self.inputHeight) }

    override func layout() {
        super.layout()
        let w = bounds.width
        inputScroll.frame = inputRect.insetBy(dx: 1, dy: 1)
        input.minSize = NSSize(width: 0, height: inputScroll.contentSize.height)
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.frame.size.width = inputScroll.contentSize.width

        let bs = addButton.fittingSize
        addButton.frame = NSRect(x: w - bs.width, y: inputRect.maxY + Self.gap, width: bs.width, height: bs.height)
        var y = addButton.frame.maxY + Self.gap
        let lines = messageLines(w)
        if !lines.isEmpty { y += CGFloat(lines.count) * (messageLineH + 2) + Self.gap }

        let noteH = CGFloat(noteLines(w).count) * (messageLineH + 2)
        let listH = max(0, bounds.height - y - noteH - Self.gap)
        listScroll.frame = NSRect(x: 0, y: y, width: w, height: listH)
        let contentW = listScroll.contentSize.width
        rows.frame = NSRect(x: 0, y: 0, width: contentW,
                            height: max(rows.contentHeight(width: contentW), listScroll.contentSize.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        // The text field's box: the mock's input style.
        let box = NSBezierPath(roundedRect: inputRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        NSColor(hex: 0x1b1b1b).setFill(); box.fill()
        box.lineWidth = 1
        (window?.firstResponder === input ? Theme.amber.withAlphaComponent(0.6) : Theme.border2).setStroke()
        box.stroke()

        var y = addButton.frame.maxY + Self.gap
        if let m = message {
            for line in messageLines(w) {
                PanelDrawing.text(line, NSPoint(x: 0, y: y), Self.messageFont, m.color)
                y += messageLineH + 2
            }
        }
        var ny = listScroll.frame.maxY + Self.gap
        for line in noteLines(w) {
            PanelDrawing.text(line, NSPoint(x: 0, y: ny), Self.noteFont, Theme.faint)
            ny += messageLineH + 2
        }
    }
}

/// The text field: plain text, ⌘↩ (Return or Enter) adds the note, a
/// placeholder while it is empty. Return alone adds a line break.
final class QuickNoteTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onChange: ((String) -> Void)?
    var placeholder = ""

    private static func isSubmit(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        return flags == .command && (event.keyCode == 36 || event.keyCode == 76)
    }

    /// ⌘↩ reaches a text view as a key equivalent first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, Self.isSubmit(event) {
            onSubmit?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if Self.isSubmit(event) {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        onChange?(string)
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        superview?.superview?.superview?.needsDisplay = true
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        superview?.superview?.superview?.needsDisplay = true
        return ok
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height)
        PanelDrawing.text(placeholder, origin, font ?? Theme.mono(11), Theme.faint)
    }
}

/// A button drawn as the mock's buttons: amber border and text on hover,
/// pointer cursor.
final class QuickNoteButton: NSView {
    let title: String
    var onClick: (() -> Void)?
    private var hovering = false
    private var trackingArea: NSTrackingArea?
    static let font = Theme.mono(11)

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var fittingSize: NSSize {
        NSSize(width: ceil(PanelDrawing.width(title, Self.font)) + 20, height: 22)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        (hovering ? Theme.amber.withAlphaComponent(0.08) : NSColor(hex: 0x1b1b1b)).setFill()
        NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        path.lineWidth = 1
        (hovering ? Theme.amber : Theme.border2).setStroke(); path.stroke()
        let a = NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: hovering ? Theme.amber : Theme.ink])
        let s = a.size()
        a.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true; NSCursor.pointingHand.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true; NSCursor.arrow.set() }
    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// The queued notes, newest first: the text at the left, its time at the
/// right in faint type, a line between rows. A note longer than 4 lines
/// shows 4 lines ending with `…`; a click on that row shows the whole text
/// and a second click folds it again (such rows have a hover background and
/// a pointer cursor; other rows are not clickable). An empty queue shows
/// one faint line.
final class QuickNoteRowsView: NSView {
    private unowned let widget: QuickNoteWidget

    static let textFont = Theme.mono(11)
    static let timeFont = Theme.mono(10)
    static let rowPad: CGFloat = 6
    static let empty = "No notes in the queue."

    /// Ids of notes shown with their whole text.
    private var expanded = Set<String>()
    private var hoverId: String?
    private var trackingArea: NSTrackingArea?
    /// The row frames of the last draw, for clicks and hover.
    private var rowFrames: [(id: String, rect: NSRect, foldable: Bool)] = []
    /// Called when a row opens or folds; the panel lays the list out again.
    var onHeightChange: (() -> Void)?

    init(widget: QuickNoteWidget) {
        self.widget = widget
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var notes: [QuickNote] { MainActor.assumeIsolated { widget.pending } }
    private var lineH: CGFloat { ceil(Self.textFont.boundingRectForFont.height) }

    private func timeWidth() -> CGFloat { ceil(PanelDrawing.width("28 Nov 2025", Self.timeFont)) }

    // MARK: Remove

    static let removeSymbol = "×"
    static let removeSize: CGFloat = 16
    static let confirmText = "Remove this note from the queue?"
    static let confirmYes = "Remove"
    static let confirmNo = "Keep"
    static let buttonFont = Theme.mono(10)

    /// The note whose Remove was clicked: its row asks for a confirmation.
    private var confirming: String?
    /// The control under the pointer.
    private enum Control: Equatable { case remove(String), yes(String), no(String) }
    private var hoverControl: Control?
    /// The control frames of the last draw.
    private var controls: [(control: Control, rect: NSRect)] = []

    /// The time, a gap, the Remove button.
    private func rightColumnWidth() -> CGFloat { timeWidth() + 8 + Self.removeSize + 6 }

    private var confirmLineHeight: CGFloat { 22 + 4 }

    private func buttonWidth(_ title: String) -> CGFloat { ceil(PanelDrawing.width(title, Self.buttonFont)) + 16 }

    private func drawButton(_ title: String, _ rect: NSRect, hover: Bool, destructive: Bool) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        let accent = destructive ? Theme.down : Theme.amber
        (hover ? accent.withAlphaComponent(0.12) : NSColor(hex: 0x1b1b1b)).setFill()
        path.fill()
        path.lineWidth = 1
        (hover ? accent : Theme.border2).setStroke()
        path.stroke()
        let a = NSAttributedString(string: title, attributes: [.font: Self.buttonFont, .foregroundColor: hover ? accent : Theme.ink])
        let s = a.size()
        a.draw(at: NSPoint(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2))
    }

    /// Every wrapped line of the note; each line of the note wraps on its
    /// own, so line breaks show.
    private func allLines(_ note: QuickNote, width: CGFloat) -> [String] {
        let w = width - rightColumnWidth()
        var out: [String] = []
        for part in note.text.split(separator: "\n", omittingEmptySubsequences: true) {
            out += PanelDrawing.wrapped(String(part), width: w, font: Self.textFont, maxLines: QuickNoteText.maxExpandedLines)
        }
        return out.isEmpty ? [""] : out
    }

    private func shownLines(_ note: QuickNote, width: CGFloat) -> (lines: [String], foldable: Bool) {
        let all = allLines(note, width: width)
        let shown = QuickNoteText.shownLineCount(total: all.count, expanded: expanded.contains(note.id))
        guard shown < all.count else { return (all, all.count > QuickNoteText.foldedLines) }
        var lines = Array(all.prefix(shown))
        var last = lines.removeLast()
        if last.hasSuffix("…") { last.removeLast() }
        lines.append(PanelDrawing.truncate(last + "…", width - rightColumnWidth(), Self.textFont))
        return (lines, true)
    }

    func contentHeight(width: CGFloat) -> CGFloat {
        let n = notes
        guard !n.isEmpty else { return lineH + Self.rowPad * 2 }
        return n.reduce(0) { $0 + rowHeight($1, width: width) }
    }

    private func rowHeight(_ note: QuickNote, width: CGFloat) -> CGFloat {
        CGFloat(shownLines(note, width: width).lines.count) * lineH + Self.rowPad * 2
            + (confirming == note.id ? confirmLineHeight : 0)
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let n = notes
        rowFrames = []
        controls = []
        expanded.formIntersection(n.map(\.id))
        if let c = confirming, !n.contains(where: { $0.id == c }) { confirming = nil }
        guard !n.isEmpty else {
            PanelDrawing.text(Self.empty, NSPoint(x: 0, y: Self.rowPad), Self.textFont, Theme.faint)
            return
        }
        let now = Date()
        var y: CGFloat = 0
        for (i, note) in n.enumerated() {
            let (lines, foldable) = shownLines(note, width: w)
            let h = rowHeight(note, width: w)
            let rect = NSRect(x: 0, y: y, width: w, height: h)
            rowFrames.append((note.id, rect, foldable))
            let removeRect = NSRect(x: w - Self.removeSize, y: y + Self.rowPad + (lineH - Self.removeSize) / 2,
                                    width: Self.removeSize, height: Self.removeSize)
            controls.append((.remove(note.id), removeRect))
            let confirmY = y + Self.rowPad + CGFloat(lines.count) * lineH + 4
            let noW = buttonWidth(Self.confirmNo), yesW = buttonWidth(Self.confirmYes)
            let noRect = NSRect(x: w - noW, y: confirmY, width: noW, height: 22)
            let yesRect = NSRect(x: noRect.minX - 6 - yesW, y: confirmY, width: yesW, height: 22)
            if confirming == note.id {
                controls.append((.yes(note.id), yesRect))
                controls.append((.no(note.id), noRect))
            }
            defer { y += h }
            guard y + h >= dirtyRect.minY, y <= dirtyRect.maxY else { continue }
            if foldable && hoverId == note.id {
                Theme.amber.withAlphaComponent(0.06).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: -4, dy: 1), xRadius: 5, yRadius: 5).fill()
            }
            if i > 0 {
                Theme.border2.setFill()
                NSRect(x: 0, y: y, width: w, height: 1).fill()
            }
            var ly = y + Self.rowPad
            for line in lines {
                PanelDrawing.text(line, NSPoint(x: 0, y: ly), Self.textFont, Theme.ink)
                ly += lineH
            }
            let time = NSAttributedString(string: QuickNoteText.time(note.createdAt, now: now),
                                          attributes: [.font: Self.timeFont, .foregroundColor: Theme.faint])
            let ts = time.size()
            time.draw(at: NSPoint(x: removeRect.minX - 6 - ts.width, y: y + Self.rowPad + (lineH - ts.height) / 2))
            // Remove: a × in a small box, red with a pointer on hover.
            let removeHover = hoverControl == .remove(note.id) || confirming == note.id
            let box = NSBezierPath(roundedRect: removeRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            if removeHover {
                Theme.down.withAlphaComponent(0.12).setFill(); box.fill()
                box.lineWidth = 1
                Theme.down.setStroke(); box.stroke()
            }
            let x = NSAttributedString(string: Self.removeSymbol,
                                       attributes: [.font: Self.textFont, .foregroundColor: removeHover ? Theme.down : Theme.faint])
            let xs = x.size()
            x.draw(at: NSPoint(x: removeRect.midX - xs.width / 2, y: removeRect.midY - xs.height / 2))
            if confirming == note.id {
                let q = NSAttributedString(string: Self.confirmText, attributes: [.font: Self.buttonFont, .foregroundColor: Theme.ink])
                q.draw(at: NSPoint(x: 0, y: yesRect.midY - q.size().height / 2))
                drawButton(Self.confirmYes, yesRect, hover: hoverControl == .yes(note.id), destructive: true)
                drawButton(Self.confirmNo, noRect, hover: hoverControl == .no(note.id), destructive: false)
            }
        }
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

    private func foldableRow(at p: NSPoint) -> String? {
        rowFrames.first { $0.foldable && $0.rect.contains(p) }?.id
    }

    private func control(at p: NSPoint) -> Control? {
        controls.first { $0.rect.contains(p) }?.control
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let c = control(at: p)
        let id = c == nil ? foldableRow(at: p) : nil
        if id != hoverId || c != hoverControl { hoverId = id; hoverControl = c; needsDisplay = true }
        (id != nil || c != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseExited(with event: NSEvent) {
        if hoverId != nil || hoverControl != nil { hoverId = nil; hoverControl = nil; needsDisplay = true }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let c = control(at: p) {
            switch c {
            case .remove(let id): confirming = confirming == id ? nil : id
            case .no: confirming = nil
            case .yes(let id):
                confirming = nil
                MainActor.assumeIsolated { widget.removeNote(id) }
            }
            hoverControl = nil
            onHeightChange?()
            needsDisplay = true
            return
        }
        guard let id = foldableRow(at: p) else { return }
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        onHeightChange?()
        needsDisplay = true
    }
}
