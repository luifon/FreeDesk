import AppKit
import FreeDeskCore

/// The collapsed bar: one solid shape filling its window, with text on both
/// sides of the notch gap (`NotchBarState`). The window is sized to the text
/// (`flankWidths`).
///
/// - Meeting: at the left a 3-point line in the calendar's color and the
///   title; at the right the calendar name and the countdown in the
///   calendar's color, made readable (`MeetingPalette.text`: 4.5:1 on
///   every fill; dark text on red). On amber and red the calendar name is
///   inside a near-black label in the calendar's own color
///   (`CalendarDraw.calendarName`). The background is the urgency: black
///   when calm (the color of the camera housing), amber at 15 minutes or
///   less, red at 5 minutes or less and while live; red flashes (the mock's
///   brightness step) until the meeting is acknowledged.
/// - Recording: "● REC pt" and the elapsed time in red on black.
/// - Transcribing, messages: light text on black.
final class CollapsedBandView: NSView {
    private(set) var state = NotchBarState(kind: .empty, left: "", right: "")
    var cornerRadius: CGFloat = 11 { didSet { needsDisplay = true } }

    /// Where the notch gap sits inside this view, in local coordinates.
    var gapMinX: CGFloat = 0 { didSet { needsDisplay = true } }
    var gapWidth: CGFloat = 0

    /// The bright step of the ≤5-minute flash.
    var flashBright = false { didSet { if flashBright != oldValue { needsDisplay = true } } }

    /// Padding between text and the notch / outer edge.
    static let textPad: CGFloat = 14
    /// The calendar-color line before the title, and the space after it.
    static let lineWidth: CGFloat = 3
    static let lineGap: CGFloat = 7
    static let font = Theme.mono(11)
    static let boldFont = Theme.mono(11, .semibold)

    override var isFlipped: Bool { false }

    func apply(_ state: NotchBarState) {
        guard state != self.state else { return }
        self.state = state
        needsDisplay = true
    }

    /// The widest each side gets, so the bar does not cover the app's menus
    /// and the menu bar's status items.
    static let maxFlank: CGFloat = 230
    /// The font of a title on two lines.
    static let smallFont = Theme.mono(9.5)
    static let smallLineHeight: CGFloat = 12

    /// What the bar draws on each side. No text is cut with "…": the right
    /// side leaves out the calendar name first; a title that does not fit on
    /// one line goes onto two lines in the smaller font (`TileTextFit`; only
    /// a title longer than two lines ends after the second, at a word).
    struct Layout {
        var leftLines: [String]
        var leftFont: NSFont
        /// The right side. For a meeting whose calendar name is drawn inside
        /// its label (amber and red, `CalendarNameLabel`), `right` is
        /// " · countdown" after `rightLabelName`; else the whole text.
        var right: String
        var rightLabelName: String?
        var leftWidth: CGFloat
        var rightWidth: CGFloat
    }

    static func layout(_ state: NotchBarState, minimum: CGFloat = 40) -> Layout {
        let f = state.kind == .recording ? boldFont : font
        let extra: CGFloat = state.kind == .meeting ? lineWidth + lineGap : 0
        let pad = textPad * 2 + extra
        var lines = [state.left]
        var leftFont = f
        var leftText = width(state.left, f)
        if ceil(leftText) + pad > maxFlank {
            let fit = TileTextFit.layout(title: state.left, detail: nil, minWidth: minimum, maxWidth: maxFlank, padding: pad,
                                         measure: { width($0, smallFont) })
            lines = fit.lines
            leftFont = smallFont
            leftText = lines.map { width($0, smallFont) }.max() ?? 0
        }
        var right = state.right
        var labelName: String?
        if let name = state.rightName, let rest = state.rightRest {
            let room = maxFlank - textPad * 2
            if state.kind == .meeting && CalendarNameLabel.shown(state.urgency) {
                labelName = TileTextFit.labelName(name: name, rest: rest, width: room,
                                                  nameWidth: { CalendarDraw.calendarNameWidth($0, font: f, labelled: true) },
                                                  measure: { width($0, f) })
                right = labelName == nil ? rest : TileTextFit.separator + rest
            } else {
                right = TileTextFit.label(name: name, rest: rest, width: room, measure: { width($0, f) })
            }
        }
        let nameW = labelName.map { CalendarDraw.calendarNameWidth($0, font: f, labelled: true) } ?? 0
        return Layout(leftLines: lines, leftFont: leftFont, right: right, rightLabelName: labelName,
                      leftWidth: max(minimum, ceil(leftText) + pad),
                      rightWidth: max(minimum, ceil(nameW + width(right, f)) + textPad * 2))
    }

    /// The widths of the left and right sides for `state`, the padding
    /// included.
    static func flankWidths(_ state: NotchBarState, minimum: CGFloat = 40) -> (left: CGFloat, right: CGFloat) {
        let l = layout(state, minimum: minimum)
        return (l.leftWidth, l.rightWidth)
    }

    private static func width(_ s: String, _ f: NSFont) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: f]).width
    }

    override func draw(_ dirtyRect: NSRect) {
        let u = state.urgency
        // The app sets flashBright only while the bar's meeting flashes.
        MeetingColors.fill(u, on: .bar, bright: flashBright && u == .now).setFill()
        bottomRounded(bounds, radius: cornerRadius).fill()

        let ink: NSColor, accent: NSColor, nameColor: NSColor, f: NSFont
        switch state.kind {
        case .recording:
            (ink, accent, f) = (MeetingColors.recording, MeetingColors.recording, Self.boldFont)
            nameColor = accent
        case .meeting:
            let t = MeetingColors.text(state.calendarColor ?? .fallback, u, on: .bar)
            (ink, accent, f) = (t.title, t.calendar, Self.font)
            nameColor = t.calendarName
        case .transcribing, .message, .empty:
            (ink, accent, f) = (MeetingColors.ns(MeetingPalette.onDark), CalendarStyle.muted, Self.font)
            nameColor = accent
        }

        let h = bounds.height
        let layout = Self.layout(state)
        let lineH = layout.leftLines.count > 1 ? Self.smallLineHeight : 0
        let leftW = layout.leftLines.map { Self.width($0, layout.leftFont) }.max() ?? 0
        let lx = gapMinX - Self.textPad - ceil(leftW)
        // One line centered; two lines centered as a block.
        for (i, line) in layout.leftLines.enumerated() {
            let a = NSAttributedString(string: line, attributes: [.font: layout.leftFont, .foregroundColor: ink])
            let s = a.size()
            let y = h / 2 - s.height / 2 + lineH / 2 - CGFloat(i) * lineH
            a.draw(at: NSPoint(x: lx, y: y))
        }
        if state.kind == .meeting, let c = state.calendarColor {
            // The line keeps the calendar's own color in every state.
            MeetingColors.ns(c).setFill()
            let lineH: CGFloat = 16
            NSBezierPath(roundedRect: NSRect(x: lx - Self.lineGap - Self.lineWidth, y: h / 2 - lineH / 2,
                                             width: Self.lineWidth, height: lineH), xRadius: 1.5, yRadius: 1.5).fill()
        }

        let r = NSAttributedString(string: layout.right, attributes: [.font: f, .foregroundColor: accent])
        let rs = r.size()
        var rx = gapMinX + gapWidth + Self.textPad
        if let name = layout.rightLabelName {
            // Amber and red: the calendar name in its own color inside the
            // near-black label, then " · countdown".
            let ny = h / 2 - NSAttributedString(string: name, attributes: [.font: CalendarDraw.labelFont(f)]).size().height / 2
            rx += CalendarDraw.calendarName(name, at: NSPoint(x: rx, y: ny), font: f, color: nameColor, labelled: true)
        }
        r.draw(at: NSPoint(x: rx, y: h / 2 - rs.height / 2))
    }

    private func bottomRounded(_ r: NSRect, radius: CGFloat) -> NSBezierPath {
        let rad = min(radius, r.width / 2, r.height / 2)
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r.minX, y: r.maxY))
        p.line(to: NSPoint(x: r.maxX, y: r.maxY))
        p.line(to: NSPoint(x: r.maxX, y: r.minY + rad))
        p.appendArc(withCenter: NSPoint(x: r.maxX - rad, y: r.minY + rad),
                    radius: rad, startAngle: 0, endAngle: 270, clockwise: true)
        p.line(to: NSPoint(x: r.minX + rad, y: r.minY))
        p.appendArc(withCenter: NSPoint(x: r.minX + rad, y: r.minY + rad),
                    radius: rad, startAngle: 270, endAngle: 180, clockwise: true)
        p.line(to: NSPoint(x: r.minX, y: r.maxY))
        p.close()
        return p
    }
}
