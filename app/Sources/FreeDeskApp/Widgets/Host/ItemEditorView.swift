import AppKit
import FreeDeskCore

/// The inline editor of a list item (`ItemEditor`), placed inside the item's
/// card or below its row. One line per field: the label, a date input with a
/// calendar that opens on click (or "none" for an empty field), and a
/// "Clear" button ("Set" for an empty field). Save and Cancel below.
/// While `busy` (Save runs the action), every control is disabled.
final class ItemEditorView: NSView {
    var onSave: ((ItemEditSession) -> Void)?
    var onCancel: (() -> Void)?

    private(set) var session: ItemEditSession
    /// True while the action runs after Save.
    var busy = false { didSet { if busy != oldValue { syncControls(); needsDisplay = true } } }

    override var isFlipped: Bool { true }

    static let labelFont = Theme.mono(10.5)
    static let inputFont = Theme.mono(11)
    static let buttonFont = Theme.mono(10.5)
    private static let measure = ListCardLayout.Measure { s, f in
        PanelDrawing.width(s, f == .button ? buttonFont : labelFont)
    }

    private var pickers: [NSDatePicker] = []
    private enum Target: Equatable { case toggle(Int), save, cancel }
    private var hover: Target?
    private var trackingArea: NSTrackingArea?
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }()

    init(session: ItemEditSession) {
        self.session = session
        super.init(frame: .zero)
        for _ in session.fields {
            let p = NSDatePicker()
            p.datePickerStyle = .textFieldAndStepper
            p.datePickerElements = .yearMonthDay
            p.datePickerMode = .single
            p.presentsCalendarOverlay = true
            p.calendar = calendar
            p.timeZone = calendar.timeZone
            p.locale = Locale(identifier: "en_GB")
            p.font = Self.inputFont
            p.isBezeled = true
            p.drawsBackground = true
            p.backgroundColor = NSColor(hex: 0x1b1b1b)
            p.textColor = Theme.ink
            p.appearance = NSAppearance(named: .darkAqua)
            p.target = self
            p.action = #selector(pickerChanged(_:))
            addSubview(p)
            pickers.append(p)
        }
        syncControls()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The height of the editor for `session` at `width`.
    static func height(_ session: ItemEditSession, width: CGFloat) -> CGFloat {
        ItemEditorLayout.layout(labels: session.fields.map(\.label), width: width, measure: measure).height
    }

    private var layoutNow: ItemEditorLayout {
        ItemEditorLayout.layout(labels: session.fields.map(\.label), width: bounds.width, measure: Self.measure)
    }

    override func layout() {
        super.layout()
        syncControls()
    }

    /// Shows each picker with its value, or hides it for an empty field.
    private func syncControls() {
        let l = layoutNow
        for (i, f) in session.fields.enumerated() where i < pickers.count && i < l.fields.count {
            let p = pickers[i]
            p.frame = l.fields[i].input
            if let value = session.value(f.key), let date = ItemEditDay.date(value, calendar: calendar) {
                if p.dateValue != date { p.dateValue = date }
                p.isHidden = false
            } else {
                p.isHidden = true
            }
            p.isEnabled = !busy
        }
    }

    @objc private func pickerChanged(_ sender: NSDatePicker) {
        guard let i = pickers.firstIndex(of: sender), i < session.fields.count else { return }
        session.set(session.fields[i].key, ItemEditDay.string(from: sender.dateValue, calendar: calendar))
        needsDisplay = true
    }

    /// "Clear" empties the field; "Set" gives it the value the editor opened
    /// with, or today when it opened empty.
    private func toggle(_ i: Int) {
        let f = session.fields[i]
        if session.value(f.key) != nil {
            session.set(f.key, nil)
        } else {
            session.set(f.key, f.value ?? ItemEditDay.string(from: Date(), calendar: calendar))
        }
        syncControls()
        needsDisplay = true
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        let l = layoutNow
        for (i, f) in session.fields.enumerated() where i < l.fields.count {
            let r = l.fields[i]
            let size = (f.label as NSString).size(withAttributes: [.font: Self.labelFont])
            PanelDrawing.text(f.label, NSPoint(x: r.label.minX, y: r.label.midY - size.height / 2), Self.labelFont, Theme.muted)
            let empty = session.value(f.key) == nil
            if empty {
                let s = (ItemEditorLayout.emptyText as NSString).size(withAttributes: [.font: Self.inputFont])
                PanelDrawing.text(ItemEditorLayout.emptyText, NSPoint(x: r.input.minX + 4, y: r.input.midY - s.height / 2),
                                  Self.inputFont, Theme.faint)
            }
            drawButton(empty ? ItemEditorLayout.setLabel : ItemEditorLayout.clearLabel, in: r.toggle,
                       hover: hover == .toggle(i), primary: false)
        }
        drawButton(ItemEditorLayout.saveLabel, in: l.save, hover: hover == .save, primary: true)
        drawButton(ItemEditorLayout.cancelLabel, in: l.cancel, hover: hover == .cancel, primary: false)
    }

    /// The card button style; Save has an amber border, every button turns
    /// amber on hover.
    private func drawButton(_ label: String, in r: NSRect, hover: Bool, primary: Bool) {
        let on = hover && !busy
        let shape = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        (on ? Theme.amber.withAlphaComponent(0.08) : NSColor(hex: 0x1b1b1b)).setFill(); shape.fill()
        shape.lineWidth = 1
        (on || (primary && !busy) ? Theme.amber : Theme.border2).setStroke(); shape.stroke()
        let ink = busy ? Theme.faint : (on || primary ? Theme.amber : Theme.muted)
        let a = NSAttributedString(string: label, attributes: [.font: Self.buttonFont, .foregroundColor: ink])
        let s = a.size()
        a.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
    }

    // MARK: Mouse

    private func target(at p: NSPoint) -> Target? {
        let l = layoutNow
        if l.save.contains(p) { return .save }
        if l.cancel.contains(p) { return .cancel }
        if let i = l.fields.firstIndex(where: { $0.toggle.contains(p) }) { return .toggle(i) }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseMoved(with e: NSEvent) { updateHover(convert(e.locationInWindow, from: nil)) }
    override func cursorUpdate(with e: NSEvent) { updateHover(convert(e.locationInWindow, from: nil)) }

    override func mouseExited(with e: NSEvent) {
        if hover != nil { hover = nil; needsDisplay = true }
    }

    private func updateHover(_ p: NSPoint) {
        let t = target(at: p)
        if t != hover { hover = t; needsDisplay = true }
        (t != nil && !busy ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        guard !busy, let t = target(at: convert(event.locationInWindow, from: nil)) else { return }
        switch t {
        case .toggle(let i): toggle(i)
        case .save: onSave?(session)
        case .cancel: onCancel?()
        }
    }
}
