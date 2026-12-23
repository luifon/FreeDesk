import AppKit
import FreeDeskCore

/// The title above the picked day's list: "Friday 4 Dec  meetings only ·
/// 3 events".
@MainActor
final class CalendarAgendaTitleView: NSView {
    static let height: CGFloat = 21
    private var title = ""
    private var count = 0

    override var isFlipped: Bool { true }

    func show(day: Date, count: Int, days: CalendarDays) {
        title = CalendarText.listTitle(day, days.calendar)
        self.count = count
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = CalendarDraw.text(title, at: NSPoint(x: 10, y: 5), font: CalendarStyle.mono(11, .semibold), color: CalendarStyle.ink)
        let noun = count == 1 ? "event" : "events"
        CalendarDraw.text("meetings only · \(count) \(noun)", at: NSPoint(x: 10 + w + 8, y: 6),
                          font: CalendarStyle.mono(10), color: CalendarStyle.faint)
    }
}

/// The picked day's meetings in Home's row style: time and calendar in the
/// calendar's color, the title between them; past rows dimmed, amber and
/// red rows for urgency. A click opens the details. It is the document of a
/// scroll view.
@MainActor
final class CalendarAgendaView: CalendarCanvas {
    var onOpen: ((CalendarEvent) -> Void)?
    private var model: CalendarPanelModel?

    static let font = CalendarStyle.mono(11)
    static let smallFont = CalendarStyle.mono(10)
    static let lineHeight: CGFloat = 14.5
    static let timeWidth: CGFloat = ceil(CalendarDraw.width("0000000000000", font))      // 13ch

    func show(_ model: CalendarPanelModel) {
        self.model = model
        needsDisplay = true
    }

    func flash(_ model: CalendarPanelModel) {
        self.model?.flashBright = model.flashBright
        needsDisplay = true
    }

    private var list: [CalendarEvent] {
        guard let model else { return [] }
        return model.selection.list(model.nav.picked, days: model.days)
    }

    /// The x of the title column.
    private static let titleX: CGFloat = 10 + timeWidth + 6

    /// The room after the time column, up to 10 points from the right edge.
    private func rowRoom(_ width: CGFloat) -> CGFloat { width - 10 - Self.titleX }

    private func nameLabelled(_ e: CalendarEvent) -> Bool {
        model.map { CalendarNameLabel.shown($0.state(e)) } ?? false
    }

    /// The calendar name at the right of a row and its drawn width (the
    /// label included on amber and red), or nil when it is left out whole:
    /// it is shown while it takes at most half of the room after the time
    /// (`TileTextFit.keepsName`); it is never cut with "…".
    private func name(_ e: CalendarEvent, width: CGFloat) -> (text: String, width: CGFloat)? {
        guard let model else { return nil }
        let src = model.name(e.calendar)
        guard !src.isEmpty else { return nil }
        let w = CalendarDraw.calendarNameWidth(src, font: Self.smallFont, labelled: nameLabelled(e))
        return TileTextFit.keepsName(nameWidth: w, width: rowRoom(width)) ? (src, w) : nil
    }

    /// The room for the title: the row's room less the name and a 6-point gap.
    private func titleWidth(_ e: CalendarEvent, width: CGFloat) -> CGFloat {
        rowRoom(width) - (name(e, width: width).map { $0.width + 6 } ?? 0)
    }

    static let tag = "Not answered"

    /// The title lines, and whether the "Not answered" tag fits after the
    /// last line (otherwise it takes a line of its own). The title wraps onto
    /// as many lines as it needs (the list scrolls); it is not cut with "…".
    private func lines(_ e: CalendarEvent, width: CGFloat) -> [String] {
        let w = titleWidth(e, width: width)
        var out = PanelDrawing.wrapped(e.displayTitle, width: w, font: Self.font, maxLines: Int.max)
        if e.ownReply == .pending, let last = out.last,
           CalendarDraw.width(last, Self.font) + 6 + CalendarDraw.width(Self.tag, Self.smallFont) > w {
            out.append("")
        }
        return out
    }

    private func rowHeight(_ e: CalendarEvent, width: CGFloat) -> CGFloat {
        let urgent = model.map { CalendarStyle.urgent($0.state(e)) != nil } ?? false
        return CGFloat(lines(e, width: width).count) * Self.lineHeight + (urgent ? 12 : 6)
    }

    func contentHeight(width: CGFloat) -> CGFloat {
        let l = list
        if l.isEmpty { return 30 }
        return l.reduce(0) { $0 + rowHeight($1, width: width) } + 6
    }

    override func draw(_ dirtyRect: NSRect) {
        regions.removeAll()
        guard let model else { return }
        let rows = list
        if rows.isEmpty {
            CalendarDraw.text("No meetings for this day.", at: NSPoint(x: 10, y: 8), font: Self.font, color: CalendarStyle.faint)
            return
        }
        var y: CGFloat = 0
        for (i, e) in rows.enumerated() {
            let h = rowHeight(e, width: bounds.width)
            let state = model.state(e)
            let urgent = CalendarStyle.urgent(state)
            let pad: CGFloat = urgent == nil ? 3 : 6
            let rowRect = NSRect(x: 4, y: y, width: bounds.width - 8, height: h)
            if i > 0 && urgent == nil { CalendarDraw.hLine(y: y, x0: 10, x1: bounds.width - 10, CalendarStyle.line2) }
            if var fill = urgent?.fill {
                if model.brightStep(e) { fill = CalendarStyle.flashed(fill) }
                CalendarDraw.fill(rowRect, fill)
            }
            let alpha: CGFloat = state == .past ? 0.5 : 1
            let c = model.color(e.calendar)
            let timeInk = (urgent?.ink ?? c).withAlphaComponent(alpha)
            let hovered = hoverKey == e.id
            let titleInk = (hovered ? CalendarStyle.amber : (urgent?.ink ?? CalendarStyle.ink)).withAlphaComponent(alpha)
            CalendarDraw.text(CalendarText.span(e, model.days.calendar), at: NSPoint(x: 10, y: y + pad), font: Self.font,
                              color: timeInk, maxWidth: Self.timeWidth)
            var ly = y + pad
            let tx = Self.titleX
            var lastEnd = tx
            for line in lines(e, width: bounds.width) {
                lastEnd = tx + CalendarDraw.text(line, at: NSPoint(x: tx, y: ly), font: Self.font, color: titleInk)
                ly += Self.lineHeight
            }
            if e.ownReply == .pending {
                // After the title on its last line, or alone on an added line.
                let tagX = lastEnd == tx ? tx : lastEnd + 6
                CalendarDraw.text(Self.tag, at: NSPoint(x: tagX, y: ly - Self.lineHeight + 1), font: Self.smallFont,
                                  color: (urgent?.ink ?? CalendarStyle.amber).withAlphaComponent(alpha))
            }
            // The calendar name at the right, whole or left out: on amber and
            // red inside the near-black label, in the calendar's own color.
            if let src = name(e, width: bounds.width) {
                let labelled = nameLabelled(e)
                CalendarDraw.calendarName(src.text, at: NSPoint(x: bounds.width - 10 - src.width, y: y + pad + 1),
                                          font: Self.smallFont, color: labelled ? c.withAlphaComponent(alpha) : timeInk,
                                          labelled: labelled)
            }
            regions.append(Region(rect: rowRect, key: e.id, action: { [weak self] in self?.onOpen?(e) }))
            y += h
        }
    }
}

/// The details of one meeting: title, date and time, calendar, join link,
/// location, and the invited people with their answers. It sits over the
/// panel's top right corner and scrolls when the list of people is long.
@MainActor
final class CalendarDetailsView: NSView {
    static let width: CGFloat = 280
    var onClose: (() -> Void)?
    var onOpenURL: ((URL) -> Void)?
    private(set) var event: CalendarEvent?

    private let box = NSView()
    private let scroll = CalendarScrollView()
    private let content = CalendarDetailsContent()

    /// The outer view casts the mock's drop shadow; the inner box clips the
    /// content to the rounded corners.
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.8
        layer?.shadowRadius = 15
        layer?.shadowOffset = CGSize(width: 0, height: -10)
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.borderWidth = 1
        box.layer?.borderColor = CalendarStyle.line2.cgColor
        box.layer?.backgroundColor = CalendarStyle.panel.cgColor
        box.layer?.masksToBounds = true
        addSubview(box)
        scroll.documentView = content
        box.addSubview(scroll)
        content.onClose = { [weak self] in self?.onClose?() }
        content.onOpenURL = { [weak self] url in self?.onOpenURL?(url) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    var contentHeight: CGFloat { content.measuredHeight(width: Self.width) }

    func show(_ e: CalendarEvent, model: CalendarPanelModel) {
        event = e
        content.show(e, color: model.color(e.calendar), name: model.name(e.calendar), calendar: model.days.calendar)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        box.frame = bounds
        scroll.frame = box.bounds
        content.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(bounds.height, contentHeight))
    }
}

@MainActor
final class CalendarDetailsContent: CalendarCanvas {
    var onClose: (() -> Void)?
    var onOpenURL: ((URL) -> Void)?
    private var event: CalendarEvent?
    private var color: NSColor = CalendarStyle.ink
    private var name = ""
    private var calendar = Calendar.current

    static let titleFont = CalendarStyle.mono(13, .semibold)
    static let font = CalendarStyle.mono(12)
    static let small = CalendarStyle.mono(10.5)
    static let pad: CGFloat = 12

    func show(_ e: CalendarEvent, color: NSColor, name: String, calendar: Calendar) {
        event = e
        self.color = color
        self.name = name
        self.calendar = calendar
        needsDisplay = true
    }

    /// One drawn line: text, font, color, indent, space above, and an
    /// address for a link line.
    private struct Line {
        var text: String
        var font: NSFont
        var color: NSColor
        var indent: CGFloat = 0
        var gap: CGFloat = 4
        var link: URL? = nil
        var bullet = false
    }

    private func layoutLines(width: CGFloat) -> [Line] {
        guard let e = event else { return [] }
        let inner = width - Self.pad * 2
        var out: [Line] = []
        for (i, t) in PanelDrawing.wrapped(e.displayTitle, width: inner - 24, font: Self.titleFont, maxLines: 4).enumerated() {
            out.append(Line(text: t, font: Self.titleFont, color: CalendarStyle.ink, gap: i == 0 ? 0 : 1))
        }
        out.append(Line(text: CalendarText.detailWhen(e, calendar), font: Self.font, color: CalendarStyle.muted, gap: 8))
        // Only the shown name: with a configured name the calendar's own
        // title (often an account address) stays off the screen.
        out.append(Line(text: name, font: Self.font, color: color))
        if e.ownReply == .pending {
            out.append(Line(text: "Not answered", font: Self.font, color: CalendarStyle.amber))
        }
        if let link = e.joinLink {
            out.append(Line(text: "Join call", font: Self.font, color: CalendarStyle.link, link: link))
        }
        if let loc = e.location, loc != e.joinLink?.absoluteString {
            for t in PanelDrawing.wrapped(loc, width: inner, font: Self.font, maxLines: 3) {
                out.append(Line(text: t, font: Self.font, color: CalendarStyle.muted))
            }
        }
        if !e.attendees.isEmpty {
            out.append(Line(text: "Invited (\(e.attendees.count))", font: Self.font, color: CalendarStyle.faint, gap: 6))
            for p in e.attendees {
                out.append(Line(text: p.displayName, font: Self.font, color: CalendarStyle.ink, indent: 16, gap: 4, bullet: true))
                if p.name != nil, let mail = p.email {
                    out.append(Line(text: mail, font: Self.small, color: CalendarStyle.faint, indent: 16, gap: 0))
                }
                if let r = p.reply {
                    out.append(Line(text: r.label, font: Self.small, color: CalendarStyle.faint, indent: 16, gap: 0))
                }
            }
        }
        return out
    }

    private static func lineHeight(_ f: NSFont) -> CGFloat { ceil(f.ascender - f.descender + f.leading) + 1 }

    func measuredHeight(width: CGFloat) -> CGFloat {
        layoutLines(width: width).reduce(Self.pad * 2) { $0 + $1.gap + Self.lineHeight($1.font) }
    }

    override func draw(_ dirtyRect: NSRect) {
        regions.removeAll()
        var y = Self.pad
        let inner = bounds.width - Self.pad * 2
        for line in layoutLines(width: bounds.width) {
            y += line.gap
            let x = Self.pad + line.indent
            let key = line.link?.absoluteString ?? ""
            let hovered = line.link != nil && hoverKey == key
            let w = CalendarDraw.text(line.text, at: NSPoint(x: x, y: y), font: line.font,
                                      color: hovered ? CalendarStyle.amber : line.color, maxWidth: inner - line.indent)
            if line.bullet {
                CalendarStyle.muted.setFill()
                NSBezierPath(ovalIn: NSRect(x: x - 10, y: y + 6, width: 4, height: 4)).fill()
            }
            if let url = line.link {
                CalendarDraw.fill(NSRect(x: x, y: y + Self.lineHeight(line.font) - 2, width: w, height: 1),
                                  hovered ? CalendarStyle.amber : CalendarStyle.link)
                regions.append(Region(rect: NSRect(x: x, y: y, width: w, height: Self.lineHeight(line.font)), key: key,
                                      action: { [weak self] in self?.onOpenURL?(url) }))
            }
            y += Self.lineHeight(line.font)
        }
        // ✕ at the top right.
        let r = CalendarHeaderView.drawButton("✕", at: bounds.width - 8 - 24, midY: 8 + 9, selected: false, hover: hoverKey == "close")
        regions.append(Region(rect: r, key: "close", action: { [weak self] in self?.onClose?() }))
    }
}
