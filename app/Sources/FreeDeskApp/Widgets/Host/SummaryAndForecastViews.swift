import AppKit
import FreeDeskCore

/// The `summary` panel: a large number, its change, secondary lines, a line
/// chart and the values that changed most. This is the notch finance page;
/// the drawing is the same as before the widget format.
final class SummaryPanelView: NSView, WidgetPanelContent {
    private var panel = SummaryPanel(value: 0)

    func show(_ panel: SummaryPanel) {
        self.panel = panel
        needsDisplay = true
    }

    /// The first baseline is this far below the top.
    static let topInset: CGFloat = 28
    /// The chart's height, and the space it takes with the gap below it.
    /// A mover row's text rises about 14 points above its origin, so the
    /// first row starts 20 points below the chart (6 points of free space);
    /// with a 10-point gap the chart's fill reached into that row.
    static let chartHeight: CGFloat = 34
    static let chartBlock: CGFloat = chartHeight + 20

    func preferredHeight(width: CGFloat) -> CGFloat {
        // The same heights as the notch finance page before the widget
        // format: the number, one row per line, the change, the chart, up to
        // three movers.
        var h: CGFloat = 34 + 22 * CGFloat(panel.lines.count)
        if panel.delta != nil { h += 28 }
        if panel.series.count > 1 { h += Self.chartBlock }
        h += CGFloat(min(3, panel.movers.count)) * 22
        return h
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let c = bounds
        var y = bounds.maxY - Self.topInset
        let f = NumberFormatting(panel.number)

        PanelDrawing.text(f.string(panel.value), NSPoint(x: c.minX, y: y), Theme.mono(28, .bold), Theme.ink)
        y -= 30

        if let d = panel.delta {
            let up = d.abs >= 0
            let col = up ? Theme.ok : Theme.down
            var s = "\(up ? "▲" : "▼") \(up ? "+" : "−")\(f.string(abs(d.abs)))"
            if let p = d.pct { s += "  \(up ? "+" : "−")\(String(format: "%.2f", abs(p)))%" }
            let font = Theme.mono(12, .semibold)
            let sz = (s as NSString).size(withAttributes: [.font: font])
            let pr = NSRect(x: c.minX, y: y - 3, width: sz.width + 16, height: 20)
            col.withAlphaComponent(0.13).setFill(); NSBezierPath(roundedRect: pr, xRadius: 6, yRadius: 6).fill()
            PanelDrawing.text(s, NSPoint(x: pr.minX + 8, y: pr.midY - sz.height / 2), font, col)
            y -= 28
        }

        for line in panel.lines {
            PanelDrawing.text("\(line.label) · \(f.string(line.value))", NSPoint(x: c.minX, y: y), Theme.mono(11), Theme.faint)
            y -= 22
        }

        if panel.series.count > 1 {
            drawSparkline(panel.series, in: NSRect(x: c.minX, y: y - Self.chartHeight, width: c.width, height: Self.chartHeight))
            y -= Self.chartBlock
        }
        for m in panel.movers.prefix(3) { drawMover(m, at: y, width: c.width, x: c.minX); y -= 22 }
    }

    private func drawMover(_ m: SummaryPanel.Mover, at y: CGFloat, width: CGFloat, x: CGFloat) {
        PanelDrawing.text(PanelDrawing.truncate(m.name, 70, Theme.mono(11)), NSPoint(x: x, y: y), Theme.mono(11), Theme.ink)
        let up = m.deltaAbs >= 0
        let col = up ? Theme.ok : Theme.down
        let barX = x + 66, barW = width - 66 - 52, barMid = barX + barW / 2
        let track = NSRect(x: barX, y: y + 2, width: barW, height: 6)
        Theme.surface2.setFill(); NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()
        let frac = min(0.5, abs(m.deltaPct) / 6)   // 3 % fills half the bar
        let len = barW / 2 * frac
        let fill = up ? NSRect(x: barMid, y: y + 2, width: len, height: 6) : NSRect(x: barMid - len, y: y + 2, width: len, height: 6)
        col.setFill(); NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
        let pct = "\(up ? "+" : "−")\(String(format: "%.1f", abs(m.deltaPct)))%"
        let a = NSAttributedString(string: pct, attributes: [.font: Theme.mono(11), .foregroundColor: col])
        a.draw(at: NSPoint(x: x + width - a.size().width, y: y))
    }

    private func drawSparkline(_ series: [Double], in rect: NSRect) {
        let mn = series.min()!, mx = series.max()!, span = (mx - mn) == 0 ? 1 : (mx - mn)
        let n = series.count, pad: CGFloat = 2
        func X(_ i: Int) -> CGFloat { rect.minX + pad + CGFloat(i) * (rect.width - 2 * pad) / CGFloat(n - 1) }
        func Y(_ v: Double) -> CGFloat { rect.minY + pad + CGFloat((v - mn) / span) * (rect.height - 2 * pad) }
        let line = NSBezierPath(); line.move(to: NSPoint(x: X(0), y: Y(series[0])))
        for i in 1..<n { line.line(to: NSPoint(x: X(i), y: Y(series[i]))) }
        let fill = line.copy() as! NSBezierPath
        fill.line(to: NSPoint(x: X(n - 1), y: rect.minY)); fill.line(to: NSPoint(x: X(0), y: rect.minY)); fill.close()
        Theme.amber.withAlphaComponent(0.16).setFill(); fill.fill()
        line.lineWidth = 2; line.lineJoinStyle = .round; Theme.amber.setStroke(); line.stroke()
        let end = NSRect(x: X(n - 1) - 3, y: Y(series[n - 1]) - 3, width: 6, height: 6)
        Theme.amber.setFill(); NSBezierPath(ovalIn: end).fill()
    }
}

/// Writes `summary` numbers with the panel's currency, locale and fraction
/// digits.
struct NumberFormatting {
    private let formatter: NumberFormatter

    init(_ style: NumberStyle) {
        let f = NumberFormatter()
        if let currency = style.currency {
            f.numberStyle = .currency
            f.currencyCode = currency
        } else {
            f.numberStyle = .decimal
        }
        if let locale = style.locale { f.locale = Locale(identifier: locale) }
        f.minimumFractionDigits = style.fractionDigits
        f.maximumFractionDigits = style.fractionDigits
        formatter = f
    }

    func string(_ v: Double) -> String { formatter.string(from: NSNumber(value: v)) ?? "—" }
}

/// The `forecast` panel: the current temperature and condition, feels-like,
/// high and low, and an hourly strip. This is the notch weather page; the
/// drawing is the same as before the widget format.
final class ForecastPanelView: NSView, WidgetPanelContent {
    private var panel = ForecastPanel(current: .init(temperature: 0, condition: .clear))

    func show(_ panel: ForecastPanel) {
        self.panel = panel
        needsDisplay = true
    }

    func preferredHeight(width: CGFloat) -> CGFloat { panel.hourly.isEmpty ? 70 : 140 }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let c = bounds
        let top = bounds.maxY
        let deg = "°"
        drawIcon(NSRect(x: c.minX, y: top - 48, width: 48, height: 48), condition: panel.current.condition)
        let temp = "\(Self.whole(panel.current.temperature))\(deg)"
        PanelDrawing.text(temp, NSPoint(x: c.minX + 58, y: top - 36), Theme.mono(34, .bold), Theme.ink)
        let tw = PanelDrawing.width(temp, Theme.mono(34, .bold))
        PanelDrawing.text(panel.current.text, NSPoint(x: c.minX + 58 + tw + 14, y: top - 26), Theme.mono(14), Theme.ink)
        var parts: [String] = []
        if let f = panel.current.feelsLike { parts.append("feels \(Self.whole(f))\(deg)") }
        if let h = panel.high { parts.append("H \(Self.whole(h))\(deg)") }
        if let l = panel.low { parts.append("L \(Self.whole(l))\(deg)") }
        PanelDrawing.text(parts.joined(separator: "     "), NSPoint(x: c.minX, y: top - 62), Theme.mono(12), Theme.faint)

        guard !panel.hourly.isEmpty else { return }
        let divY = top - 78
        Theme.border.setStroke()
        let div = NSBezierPath(); div.move(to: NSPoint(x: c.minX, y: divY)); div.line(to: NSPoint(x: c.maxX, y: divY)); div.lineWidth = 1; div.stroke()
        let cols = Array(panel.hourly.prefix(5))
        let colW = c.width / CGFloat(cols.count)
        for (i, h) in cols.enumerated() {
            let cx = c.minX + colW * CGFloat(i) + colW / 2
            PanelDrawing.centerText(h.label, cx: cx, y: divY - 20, Theme.mono(10), Theme.faint)
            Self.dotColor(h.condition).setFill()
            NSBezierPath(ovalIn: NSRect(x: cx - 3.5, y: divY - 36, width: 7, height: 7)).fill()
            PanelDrawing.centerText("\(Self.whole(h.temperature))\(deg)", cx: cx, y: divY - 56, Theme.mono(11, .semibold), Theme.ink)
        }
    }

    /// A temperature as a whole number. The decoder admits only
    /// `WidgetLimits.temperatureRange`; the clamp keeps drawing safe for any
    /// value that reaches the view another way.
    static func whole(_ t: Double) -> Int {
        guard t.isFinite else { return 0 }
        return Int(min(max(t, -999), 999).rounded())
    }

    /// Amber: sun. Blue: rain, drizzle, showers, thunder. Light: snow.
    /// Grey: clouds and fog.
    static func dotColor(_ c: WeatherCondition) -> NSColor {
        if c.isClear { return Theme.amber }
        if c.isWet { return Theme.blue }
        if c == .snow { return Theme.ink }
        return Theme.faint
    }

    private func drawIcon(_ r: NSRect, condition: WeatherCondition) {
        let sunR: CGFloat = 11, sc = NSPoint(x: r.minX + 16, y: r.maxY - 16)
        for i in 0..<8 {
            let a = CGFloat(i) / 8 * .pi * 2
            let p = NSBezierPath()
            p.move(to: NSPoint(x: sc.x + cos(a) * (sunR + 3), y: sc.y + sin(a) * (sunR + 3)))
            p.line(to: NSPoint(x: sc.x + cos(a) * (sunR + 7), y: sc.y + sin(a) * (sunR + 7)))
            p.lineWidth = 2; p.lineCapStyle = .round; Theme.amber.setStroke(); p.stroke()
        }
        Theme.amber.setFill(); NSBezierPath(ovalIn: NSRect(x: sc.x - sunR, y: sc.y - sunR, width: sunR * 2, height: sunR * 2)).fill()
        if !condition.isClear {
            NSColor(hex: 0x3a3a3d).setFill()
            NSBezierPath(roundedRect: NSRect(x: r.minX + 6, y: r.minY + 4, width: 40, height: 20), xRadius: 10, yRadius: 10).fill()
            NSBezierPath(ovalIn: NSRect(x: r.minX + 12, y: r.minY + 10, width: 18, height: 18)).fill()
            NSBezierPath(ovalIn: NSRect(x: r.minX + 24, y: r.minY + 12, width: 20, height: 20)).fill()
        }
    }
}

/// A panel that shows one message: the widget file's error, a panel kind
/// this FreeDesk does not know, or a widget without a panel.
final class MessagePanelView: NSView, WidgetPanelContent {
    private var title = ""
    private var detail = ""
    private var isError = false

    func show(title: String, detail: String, isError: Bool) {
        self.title = title
        self.detail = detail
        self.isError = isError
        needsDisplay = true
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        30 + CGFloat(PanelDrawing.wrapped(detail, width: width, font: Theme.mono(11), maxLines: 8).count) * 15 + 8
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let top = bounds.maxY
        PanelDrawing.text(title, NSPoint(x: bounds.minX, y: top - 20), Theme.mono(13, .semibold), isError ? Theme.down : Theme.ink)
        var y = top - 40
        for line in PanelDrawing.wrapped(detail, width: bounds.width, font: Theme.mono(11), maxLines: 8) {
            PanelDrawing.text(line, NSPoint(x: bounds.minX, y: y), Theme.mono(11), Theme.faint)
            y -= 15
        }
    }
}
