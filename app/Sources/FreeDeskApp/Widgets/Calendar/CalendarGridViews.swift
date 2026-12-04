import AppKit
import FreeDeskCore

/// Shared column geometry of the day and week views: a 38-point column of
/// hour labels, then one column per day.
enum CalendarColumns {
    static let labelWidth: CGFloat = 38

    static func frames(count: Int, width: CGFloat) -> [(x: CGFloat, w: CGFloat)] {
        guard count > 0 else { return [] }
        let w = (width - labelWidth) / CGFloat(count)
        return (0..<count).map { (labelWidth + CGFloat($0) * w, w) }
    }
}

/// Above the time grid: the day headers ("Mon 30", today on amber, the
/// picked day underlined) and the all-day row.
@MainActor
final class CalendarDayHeaderView: CalendarCanvas {
    var onPick: ((Date) -> Void)?
    var onOpen: ((CalendarEvent) -> Void)?
    private var model: CalendarPanelModel?

    static let headFont = CalendarStyle.mono(10)
    static let headBold = CalendarStyle.mono(10, .semibold)
    static let allDayFont = CalendarStyle.mono(9)
    static let headHeight: CGFloat = 19
    static let allDayItem: CGFloat = 13

    func show(_ model: CalendarPanelModel) {
        self.model = model
        needsDisplay = true
    }

    private var columnsDays: [Date] { model.map { $0.nav.columns(days: $0.days) } ?? [] }

    private func allDayEvents(_ d: Date) -> [CalendarEvent] {
        guard let model else { return [] }
        return model.selection.on(d, days: model.days).filter(\.isAllDay)
    }

    /// Header row, the all-day row (at least 20 points, one 13-point line
    /// per event plus spacing), and the line below.
    var preferredHeight: CGFloat {
        let most = columnsDays.map { allDayEvents($0).count }.max() ?? 0
        let row = max(20, 4 + CGFloat(most) * (Self.allDayItem + 2))
        return Self.headHeight + row + 1
    }

    override func draw(_ dirtyRect: NSRect) {
        regions.removeAll()
        guard let model else { return }
        let days = columnsDays
        let cols = CalendarColumns.frames(count: days.count, width: bounds.width)
        let rowTop = Self.headHeight
        let rowBottom = bounds.height - 1
        CalendarDraw.hLine(y: rowBottom, x0: 0, x1: bounds.width, CalendarStyle.line2)
        CalendarDraw.text("all-d", at: NSPoint(x: 3, y: rowTop + 3), font: CalendarStyle.mono(8.5), color: CalendarStyle.faint)

        for (i, d) in days.enumerated() {
            let (x, w) = cols[i]
            let isToday = model.days.isSameDay(d, model.now)
            let picked = model.days.isSameDay(d, model.nav.picked)
            let head = NSRect(x: x, y: 0, width: w, height: Self.headHeight)
            if picked {
                CalendarDraw.fill(head, CalendarStyle.amber.withAlphaComponent(0x0d / 255))
                CalendarDraw.fill(NSRect(x: x, y: head.maxY - 2, width: w, height: 2), CalendarStyle.amber)
            } else if hoverKey == "day\(i)" {
                CalendarDraw.fill(head, NSColor.white.withAlphaComponent(0.03))
            }
            CalendarDraw.vLine(x: x, y0: 0, y1: rowBottom, CalendarStyle.line)
            let wd = CalendarText.format(d, "EEE", model.days.calendar)
            let tx = x + 4
            let ww = CalendarDraw.text(wd, at: NSPoint(x: tx, y: 3), font: Self.headFont, color: CalendarStyle.muted)
            let num = CalendarText.format(d, "d", model.days.calendar)
            let nx = tx + ww + 4
            if isToday {
                let nw = CalendarDraw.width(num, Self.headBold)
                CalendarDraw.fill(NSRect(x: nx, y: 3, width: nw + 8, height: 13), CalendarStyle.amber, radius: 3)
                CalendarDraw.text(num, at: NSPoint(x: nx + 4, y: 3), font: Self.headBold, color: .black)
            } else {
                CalendarDraw.text(num, at: NSPoint(x: nx, y: 3), font: Self.headBold, color: CalendarStyle.ink)
            }
            regions.append(Region(rect: head, key: "day\(i)", action: { [weak self] in self?.onPick?(d) }))

            // All-day events of the day.
            var y = rowTop + 2
            for e in allDayEvents(d) {
                let r = NSRect(x: x + 3, y: y, width: w - 6, height: Self.allDayItem)
                let c = model.color(e.calendar)
                CalendarDraw.fill(r, CalendarStyle.blockFill(c, share: 0.22), radius: 3)
                CalendarDraw.fill(NSRect(x: r.minX, y: r.minY, width: 2, height: r.height), c)
                if hoverKey == e.id { CalendarDraw.stroke(r, CalendarStyle.amber, radius: 3) }
                CalendarDraw.text(e.displayTitle, at: NSPoint(x: r.minX + 5, y: r.minY + 0.5), font: Self.allDayFont,
                                  color: CalendarStyle.ink, maxWidth: r.width - 8)
                regions.append(Region(rect: r, key: e.id, action: { [weak self] in self?.onOpen?(e) }))
                y += Self.allDayItem + 2
            }
        }
        CalendarDraw.hLine(y: rowTop - 1, x0: 0, x1: bounds.width, CalendarStyle.line)
    }
}

/// The 24 hour rows (34 points each) with the meeting blocks, the
/// current-time line and the hour labels. It is the document of a scroll
/// view.
@MainActor
final class CalendarTimeGridView: CalendarCanvas {
    var onOpen: ((CalendarEvent) -> Void)?
    private var model: CalendarPanelModel?

    static let blockFont = CalendarStyle.mono(9.5)
    static let labelFont = CalendarStyle.mono(9)
    static let tagFont = CalendarStyle.mono(9)
    static let lineHeight: CGFloat = 12

    func show(_ model: CalendarPanelModel) {
        self.model = model
        needsDisplay = true
    }

    /// Redraws only when a block is red (the flash).
    func flash(_ model: CalendarPanelModel) {
        self.model?.flashBright = model.flashBright
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        regions.removeAll()
        guard let model else { return }
        let hh = CGFloat(TimeGridLayout.hourHeight)
        let days = model.nav.columns(days: model.days)
        let cols = CalendarColumns.frames(count: days.count, width: bounds.width)

        for h in 1..<24 {
            let label = String(format: "%02d:00", h)
            let lw = CalendarDraw.width(label, Self.labelFont)
            CalendarDraw.text(label, at: NSPoint(x: CalendarColumns.labelWidth - 4 - lw, y: CGFloat(h) * hh - 6),
                              font: Self.labelFont, color: CalendarStyle.faint)
        }
        for (i, d) in days.enumerated() {
            let (x, w) = cols[i]
            let isToday = model.days.isSameDay(d, model.now)
            if isToday { CalendarDraw.fill(NSRect(x: x, y: 0, width: w, height: bounds.height), NSColor.white.withAlphaComponent(0x05 / 255)) }
            for h in 0..<24 { CalendarDraw.hLine(y: CGFloat(h) * hh, x0: x, x1: x + w, CalendarStyle.line) }
            CalendarDraw.vLine(x: x, y0: 0, y1: bounds.height, CalendarStyle.line)

            let visible = model.selection.on(d, days: model.days)
            for b in TimeGridLayout.blocks(day: d, events: visible, days: model.days) {
                let slot = w / CGFloat(b.columns)
                let r = NSRect(x: x + CGFloat(b.column) * slot + 2, y: CGFloat(b.top), width: slot - 4, height: CGFloat(b.height))
                drawBlock(b, in: r, model: model)
                let e = b.event
                regions.append(Region(rect: r, key: e.id + "@\(i)", action: { [weak self] in self?.onOpen?(e) }))
            }
            if isToday {
                let y = CGFloat(TimeGridLayout.nowOffset(now: model.now, days: model.days))
                CalendarDraw.fill(NSRect(x: x, y: y - 1, width: w, height: 2), CalendarStyle.red)
                CalendarStyle.red.setFill()
                NSBezierPath(ovalIn: NSRect(x: x - 4, y: y - 4, width: 8, height: 8)).fill()
            }
        }
    }

    private func drawBlock(_ b: PlacedBlock, in r: NSRect, model: CalendarPanelModel) {
        let e = b.event
        let c = model.color(e.calendar)
        let state = model.state(e)
        let urgent = CalendarStyle.urgent(state)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        if state == .past { ctx.setAlpha(0.45) }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        var fill = urgent?.fill ?? CalendarStyle.blockFill(c)
        if state == .now && model.flashBright { fill = CalendarStyle.flashed(fill) }
        CalendarDraw.fill(r, fill, radius: 3)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).addClip()
        CalendarDraw.fill(NSRect(x: r.minX, y: r.minY, width: 3, height: r.height), c)

        let timeColor = urgent?.ink ?? c
        let ink = urgent?.ink ?? CalendarStyle.ink
        let tx = r.minX + 6, tw = r.width - 8
        if b.isShort {
            CalendarDraw.text(e.displayTitle, at: NSPoint(x: tx, y: r.minY + max(1, (r.height - Self.lineHeight) / 2 - 1)),
                              font: Self.blockFont, color: ink, maxWidth: tw)
        } else {
            CalendarDraw.text(CalendarText.span(e, model.days.calendar, separator: "–"), at: NSPoint(x: tx, y: r.minY + 1),
                              font: Self.blockFont, color: timeColor, maxWidth: tw)
            let room = Int((r.height - 2 - Self.lineHeight) / Self.lineHeight)
            var y = r.minY + 1 + Self.lineHeight
            let lines = PanelDrawing.wrapped(e.displayTitle, width: tw, font: Self.blockFont, maxLines: max(1, room))
            var lastWidth: CGFloat = 0
            for line in lines {
                lastWidth = CalendarDraw.text(line, at: NSPoint(x: tx, y: y), font: Self.blockFont, color: ink)
                y += Self.lineHeight
            }
            if e.ownReply == .pending {
                // After the title on its last line when it fits there (the
                // mock's inline tag), else on the next line when there is one.
                let tag = "not answered", tagColor = urgent?.ink ?? CalendarStyle.amber
                let tagW = CalendarDraw.width(tag, Self.tagFont)
                if lastWidth + 5 + tagW <= tw {
                    CalendarDraw.text(tag, at: NSPoint(x: tx + lastWidth + 5, y: y - Self.lineHeight + 0.5), font: Self.tagFont, color: tagColor)
                } else if lines.count < room {
                    CalendarDraw.text(tag, at: NSPoint(x: tx, y: y), font: Self.tagFont, color: tagColor, maxWidth: tw)
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        if hoverKey?.hasPrefix(e.id + "@") == true { CalendarDraw.stroke(r.insetBy(dx: -1, dy: -1), CalendarStyle.amber, radius: 3) }
    }
}

/// The month view: weekday names and 6 rows of 7 days; each day shows one
/// dot per calendar with meetings and the number of meetings.
@MainActor
final class CalendarMonthView: CalendarCanvas {
    var onPick: ((Date) -> Void)?
    private var model: CalendarPanelModel?

    static let font = CalendarStyle.mono(10)
    static let headHeight: CGFloat = 20

    func show(_ model: CalendarPanelModel) {
        self.model = model
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        regions.removeAll()
        guard let model else { return }
        CalendarDraw.fill(bounds, CalendarStyle.line)            // the 1-point gaps between cells
        let cells = MonthCell.grid(month: model.nav.anchor, selection: model.selection, now: model.now, days: model.days,
                                   group: model.name)
        let cw = (bounds.width - 6) / 7
        let rowH = (bounds.height - Self.headHeight - 1 - 6) / 6
        for (i, name) in ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].enumerated() {
            let r = NSRect(x: CGFloat(i) * (cw + 1), y: 0, width: cw, height: Self.headHeight)
            CalendarDraw.fill(r, CalendarStyle.bg)
            CalendarDraw.text(name, at: NSPoint(x: r.minX + 6, y: 4), font: Self.font, color: CalendarStyle.faint)
        }
        for (i, cell) in cells.enumerated() {
            let col = i % 7, row = i / 7
            let r = NSRect(x: CGFloat(col) * (cw + 1), y: Self.headHeight + 1 + CGFloat(row) * (rowH + 1), width: cw, height: rowH)
            CalendarDraw.fill(r, CalendarStyle.bg)
            let picked = model.days.isSameDay(cell.day, model.nav.picked)
            let alpha: CGFloat = cell.inMonth ? 1 : 0.4
            let num = CalendarText.format(cell.day, "d", model.days.calendar)
            if cell.isToday {
                let nw = CalendarDraw.width(num, Self.font)
                CalendarDraw.fill(NSRect(x: r.minX + 4, y: r.minY + 3, width: nw + 8, height: 13), CalendarStyle.amber.withAlphaComponent(alpha), radius: 3)
                CalendarDraw.text(num, at: NSPoint(x: r.minX + 8, y: r.minY + 3), font: Self.font, color: NSColor.black.withAlphaComponent(alpha))
            } else {
                CalendarDraw.text(num, at: NSPoint(x: r.minX + 4, y: r.minY + 3), font: Self.font, color: CalendarStyle.muted.withAlphaComponent(alpha))
            }
            // Dots and count at the bottom of the cell.
            var x = r.minX + 4
            let y = r.maxY - 4 - 11
            // 7 points per dot; closer when many calendars must share the
            // room left of the count.
            let room = r.width - 8 - 24
            let step = min(7, max(5.5, room / CGFloat(max(1, cell.calendars.count))))
            for calendar in cell.calendars {
                if x + 5 > r.maxX - 24 { break }
                model.color(calendar).withAlphaComponent(alpha).setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: y + 3, width: 5, height: 5)).fill()
                x += step
            }
            if cell.count > 0 {
                CalendarDraw.text("\(cell.count)", at: NSPoint(x: x + 1, y: y - 1), font: CalendarStyle.mono(9),
                                  color: CalendarStyle.faint.withAlphaComponent(alpha))
            }
            if picked {
                CalendarDraw.stroke(r, CalendarStyle.amber, radius: 0)
            } else if hoverKey == "cell\(i)" {
                CalendarDraw.stroke(r, CalendarStyle.amber.withAlphaComponent(0.45), radius: 0)
            }
            let day = cell.day
            regions.append(Region(rect: r, key: "cell\(i)", action: { [weak self] in self?.onPick?(day) }))
        }
    }
}
