import AppKit
import FreeDeskCore

/// Drawing helpers shared by the notch pages, the Dock panels and the tiles.
/// Every widget surface uses the same type, chips and tiles, so a panel looks
/// the same above the Dock and in the notch.
enum PanelDrawing {
    static func text(_ s: String, _ p: NSPoint, _ font: NSFont, _ color: NSColor, kern: CGFloat = 0) {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .kern: kern]).draw(at: p)
    }

    static func width(_ s: String, _ font: NSFont) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: font]).width
    }

    /// The width of `s` drawn with letter spacing `kern` (as `text` draws it).
    static func width(_ s: String, _ font: NSFont, kern: CGFloat) -> CGFloat {
        NSAttributedString(string: s, attributes: [.font: font, .kern: kern]).size().width
    }

    /// `s` with every digit replaced by 0. Tile widths use it, so a width
    /// does not change while a time's digits change (the tile fonts have
    /// digits of one width; this also holds for a font without that).
    static func digitTemplate(_ s: String) -> String {
        String(s.map { $0.isNumber ? "0" : $0 })
    }

    static func centerText(_ s: String, cx: CGFloat, y: CGFloat, _ font: NSFont, _ color: NSColor) {
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        a.draw(at: NSPoint(x: cx - a.size().width / 2, y: y))
    }

    /// `s` shortened with `…` to fit `w` points.
    static func truncate(_ s: String, _ w: CGFloat, _ font: NSFont) -> String {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        if (s as NSString).size(withAttributes: attrs).width <= w { return s }
        var t = s
        while t.count > 1 && ((t + "…") as NSString).size(withAttributes: attrs).width > w { t.removeLast() }
        return t + "…"
    }

    /// Greedy word wrap; the last line ends with `…` when the text needs more
    /// than `maxLines` lines.
    static func wrapped(_ s: String, width: CGFloat, font: NSFont, maxLines: Int) -> [String] {
        guard width > 0, maxLines > 0 else { return [] }
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        func w(_ t: String) -> CGFloat { (t as NSString).size(withAttributes: attrs).width }

        var lines: [String] = []
        var line = ""
        for word in s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init) {
            let candidate = line.isEmpty ? word : line + " " + word
            if w(candidate) <= width { line = candidate; continue }
            if !line.isEmpty { lines.append(line); line = "" }
            var rest = word                       // a single word wider than the line
            while w(rest) > width && rest.count > 1 {
                var head = rest
                while head.count > 1 && w(head) > width { head.removeLast() }
                lines.append(head)
                rest = String(rest.dropFirst(head.count))
            }
            line = rest
        }
        if !line.isEmpty { lines.append(line) }
        guard lines.count > maxLines else { return lines }

        var clipped = Array(lines.prefix(maxLines))
        var last = clipped.removeLast()
        while last.count > 1 && w(last + "…") > width { last.removeLast() }
        clipped.append(last + "…")
        return clipped
    }

    /// The rounded surface tile used for a brief, a card or a tile.
    static func tile(_ r: NSRect, fill: NSColor = Theme.surface, border: NSColor = Theme.border, radius: CGFloat = 11) {
        fill.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        b.lineWidth = 1
        border.setStroke(); b.stroke()
    }

    /// Where a chip lands, measured before it is drawn.
    static func chipRect(_ s: String, at p: NSPoint, font: NSFont, padX: CGFloat) -> NSRect {
        let sz = (s as NSString).size(withAttributes: [.font: font])
        return NSRect(x: p.x, y: p.y - 2, width: ceil(sz.width) + padX * 2, height: ceil(sz.height) + 4)
    }

    static func drawChip(_ s: String, in r: NSRect, font: NSFont, ink: NSColor, border: NSColor, fill: NSColor? = nil) {
        if let fill { fill.setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill() }
        let b = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5); b.lineWidth = 1
        border.setStroke(); b.stroke()
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: ink])
        a.draw(at: NSPoint(x: r.minX + (r.width - a.size().width) / 2, y: r.minY + 2))
    }

    /// A faint chip (the source of a news item); returns its right edge.
    @discardableResult
    static func chip(_ s: String, at p: NSPoint) -> CGFloat {
        let f = Theme.mono(9.5)
        let r = chipRect(s, at: p, font: f, padX: 5)
        drawChip(s, in: r, font: f, ink: Theme.faint, border: Theme.border)
        return r.maxX
    }

    /// Compact age of a time: `now`, `42m`, `3h`, `2d`.
    static func relativeAge(_ d: Date?, now: Date = Date()) -> String {
        guard let d else { return "" }
        return WidgetFreshness.ageText(now.timeIntervalSince(d))
    }

    /// The color of a level: blue, amber, red; no level is the text color.
    static func color(_ level: WidgetLevel?) -> NSColor {
        switch level {
        case .ok?: return Theme.blue
        case .warn?: return Theme.warn
        case .bad?: return Theme.down
        case nil: return Theme.ink
        }
    }

    /// The panel header of every FreeDesk panel (the Dock panels and the
    /// notch pages): `┌── TITLE` in amber at the left, optional text at the
    /// right, a divider below across the whole width. Height
    /// `dockHeaderHeight`. `inset` is the distance of the title and the
    /// right text from the sides of `bounds`.
    static let dockHeaderHeight: CGFloat = 34

    static func dockHeader(_ title: String, right: String?, in bounds: NSRect, inset: CGFloat = 10) {
        let top = bounds.maxY
        let tagFont = Theme.mono(11, .semibold)
        let tag = NSAttributedString(string: "┌── " + title.uppercased(),
                                     attributes: [.font: tagFont, .foregroundColor: Theme.amber, .kern: 1.1])
        let ts = tag.size()
        let midY = top - dockHeaderHeight / 2
        tag.draw(at: NSPoint(x: bounds.minX + inset, y: midY - ts.height / 2))
        if let right, !right.isEmpty {
            let avail = bounds.width - 2 * inset - 10 - ts.width
            // A long line of counts is drawn smaller before it is cut.
            let f = [11, 10.5, 10, 9.5, 9].lazy.map { Theme.mono($0) }.first { width(right, $0) <= avail } ?? Theme.mono(9)
            let s = NSAttributedString(string: truncate(right, avail, f), attributes: [.font: f, .foregroundColor: Theme.muted])
            let z = s.size()
            s.draw(at: NSPoint(x: bounds.maxX - inset - z.width, y: midY - z.height / 2))
        }
        let d = NSBezierPath()
        d.move(to: NSPoint(x: bounds.minX, y: top - dockHeaderHeight + 0.5))
        d.line(to: NSPoint(x: bounds.maxX, y: top - dockHeaderHeight + 0.5))
        d.lineWidth = 1
        Theme.border2.setStroke(); d.stroke()
    }
}

/// A view that shows a widget panel's content. The same view is placed in a
/// notch page (between the page arrows) and in a panel above the Dock.
protocol WidgetPanelContent: NSView {
    /// The height the content needs at `width`.
    func preferredHeight(width: CGFloat) -> CGFloat
    /// A click landed on the surrounding panel, outside this view.
    func surroundingClicked()
    /// Esc: returns true when the content used it (for example to close a
    /// details box); the panel closes otherwise.
    func handleCancel() -> Bool
    /// The surface that shows this view closed (the notch collapsed); the
    /// view drops state that lasts only while it is open.
    func panelClosed()
}

extension WidgetPanelContent {
    func surroundingClicked() {}
    func handleCancel() -> Bool { false }
    func panelClosed() {}
}

/// Colors of the approved mock that the notch did not use before the Dock
/// panels: `--muted` for secondary text and `--line2` for panel borders.
extension Theme {
    static let muted = NSColor(hex: 0xababab)
    static let border2 = NSColor(hex: 0x303030)
}
