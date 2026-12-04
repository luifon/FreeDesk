import AppKit
import FreeDeskCore

/// The collapsed bar: one solid shape filling its window, with text on both
/// sides of the notch gap (`NotchBarState`). The window is sized to the text
/// (`flankWidths`).
///
/// - Meeting: at the left a 3-point line in the calendar's color and the
///   title; at the right the calendar name and the countdown in the
///   calendar's color, made readable (`MeetingPalette.text`: 4.5:1 on
///   every fill; dark text on red). The background is the urgency: black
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

    /// The widths of the left and right sides for `state`, the padding
    /// included.
    static func flankWidths(_ state: NotchBarState, minimum: CGFloat = 40) -> (left: CGFloat, right: CGFloat) {
        let f = state.kind == .recording ? boldFont : font
        var left = width(state.left, f)
        if state.kind == .meeting { left += lineWidth + lineGap }
        return (max(minimum, ceil(left) + textPad * 2), max(minimum, ceil(width(state.right, f)) + textPad * 2))
    }

    private static func width(_ s: String, _ f: NSFont) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: f]).width
    }

    override func draw(_ dirtyRect: NSRect) {
        let u = state.urgency
        // The app sets flashBright only while the bar's meeting flashes.
        MeetingColors.fill(u, on: .bar, bright: flashBright && u == .now).setFill()
        bottomRounded(bounds, radius: cornerRadius).fill()

        let ink: NSColor, accent: NSColor, f: NSFont
        switch state.kind {
        case .recording:
            (ink, accent, f) = (MeetingColors.recording, MeetingColors.recording, Self.boldFont)
        case .meeting:
            let t = MeetingColors.text(state.calendarColor ?? .fallback, u, on: .bar)
            (ink, accent, f) = (t.title, t.calendar, Self.font)
        case .transcribing, .message, .empty:
            (ink, accent, f) = (MeetingColors.ns(MeetingPalette.onDark), CalendarStyle.muted, Self.font)
        }

        let h = bounds.height
        let l = NSAttributedString(string: state.left, attributes: [.font: f, .foregroundColor: ink])
        let ls = l.size()
        let lx = gapMinX - Self.textPad - ls.width
        l.draw(at: NSPoint(x: lx, y: h / 2 - ls.height / 2))
        if state.kind == .meeting, let c = state.calendarColor {
            // The line keeps the calendar's own color in every state.
            MeetingColors.ns(c).setFill()
            let lineH: CGFloat = 16
            NSBezierPath(roundedRect: NSRect(x: lx - Self.lineGap - Self.lineWidth, y: h / 2 - lineH / 2,
                                             width: Self.lineWidth, height: lineH), xRadius: 1.5, yRadius: 1.5).fill()
        }

        let r = NSAttributedString(string: state.right, attributes: [.font: f, .foregroundColor: accent])
        let rs = r.size()
        r.draw(at: NSPoint(x: gapMinX + gapWidth + Self.textPad, y: h / 2 - rs.height / 2))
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
