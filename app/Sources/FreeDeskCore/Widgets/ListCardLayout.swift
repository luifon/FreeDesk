import CoreGraphics
import Foundation

/// The geometry of one card of a `list` panel in the cards style. The app
/// draws what this computes; the text measurement comes from the app (fonts
/// are AppKit), so tests can use a fixed character width.
///
/// A card, from top to bottom (coordinates relative to the card, y grows
/// downward):
/// - the whole title, wrapped over as many lines as it needs;
/// - the info line: the tag chip, the meta text, the badge chip, and the
///   buttons at the right. When the tag, meta and badge do not fit to the
///   left of the buttons, they continue on more lines; the buttons stay on
///   the first info line;
/// - when the card is expanded: the body text (paragraphs kept, every line
///   wrapped), or the empty-body text, and an "Open" button when the item
///   has an open target.
/// An open inline editor (`ItemEditorLayout`) sits between the info line
/// and the body.
public struct ListCardLayout: Equatable, Sendable {
    /// The text styles the app measures.
    public enum Font: Sendable { case title, meta, chip, body, button }

    /// How the app measures text.
    public struct Measure {
        /// The width of a single-line text.
        public var width: (String, Font) -> CGFloat
        public init(width: @escaping (String, Font) -> CGFloat) { self.width = width }
    }

    public enum Metrics {
        /// The colored edge at the left of the card.
        public static let edge: CGFloat = 3
        public static let padX: CGFloat = 10
        public static let padY: CGFloat = 8
        public static let titleLine: CGFloat = 16
        /// Space between the title and the info line.
        public static let infoGap: CGFloat = 5
        /// The height of one info line (the button height).
        public static let infoLine: CGFloat = 20
        public static let chipH: CGFloat = 16
        public static let chipPadX: CGFloat = 5
        public static let buttonH: CGFloat = 20
        public static let buttonPadX: CGFloat = 7
        public static let buttonGap: CGFloat = 4
        /// Space between pieces of the info line (chips, text, buttons).
        public static let pieceGap: CGFloat = 6
        /// Space between the info line and the body.
        public static let bodyGap: CGFloat = 7
        public static let bodyLine: CGFloat = 15
        /// Space between two cards.
        public static let cardGap: CGFloat = 6
    }

    public enum PieceKind: Equatable, Sendable {
        case tag
        /// A word of the meta text (or of the status text that replaces it).
        case text
        case badge
    }

    /// A drawn piece of the info line.
    public struct Piece: Equatable, Sendable {
        public var kind: PieceKind
        public var text: String
        public var rect: CGRect
    }

    /// A line of the expanded text.
    public struct BodyLine: Equatable, Sendable {
        public var text: String
        public var y: CGFloat
    }

    public var width: CGFloat
    public var height: CGFloat
    /// The title lines; each starts at `contentX`.
    public var titleLines: [String]
    public var titleY: CGFloat
    public var pieces: [Piece]
    /// One rectangle per action, in the item's order.
    public var buttons: [CGRect]
    public var expanded: Bool
    public var bodyLines: [BodyLine]
    /// True when the body lines are the empty-body text.
    public var bodyIsEmptyText: Bool
    /// The "Open" button of an expanded card whose item has an open target.
    public var openButton: CGRect?
    /// The area of the open inline editor (`ItemEditorLayout`), below the
    /// info line and above the body; `nil` when no editor is open.
    public var editor: CGRect?

    public static let openLabel = "Open"

    /// The left edge of the title, info line and body.
    public static var contentX: CGFloat { Metrics.edge + Metrics.padX }

    /// The layout of `item` at `width`. `infoText` replaces the meta text
    /// (the status of a running or failed action); `emptyBody` is shown
    /// when an expanded item has no body. `editorHeight` (more than 0 while
    /// an inline editor is open on the card) reserves the editor's area.
    public static func card(_ item: ListPanel.Item, width: CGFloat, expanded: Bool, infoText: String? = nil,
                            emptyBody: String = ListPanel.defaultBodyEmpty, editorHeight: CGFloat = 0,
                            measure m: Measure) -> ListCardLayout {
        let left = contentX
        let right = width - Metrics.padX
        let inner = max(40, right - left)

        // Title.
        let titleLines = wrap(item.title, width: inner, font: .title, measure: m)
        var y = Metrics.padY
        let titleY = y
        y += CGFloat(max(1, titleLines.count)) * Metrics.titleLine + Metrics.infoGap

        // Buttons at the right of the first info line.
        var buttons: [CGRect] = []
        var x = right
        for action in item.actions.reversed() {
            let w = ceil(m.width(action.label, .button)) + Metrics.buttonPadX * 2
            x -= w
            buttons.insert(CGRect(x: x, y: y, width: w, height: Metrics.buttonH), at: 0)
            x -= Metrics.buttonGap
        }
        let firstLineRight = buttons.isEmpty ? right : (buttons[0].minX - Metrics.pieceGap)

        // Tag, meta words and badge, flowing over the info lines.
        var tokens: [(PieceKind, String)] = []
        if let tag = item.tag { tokens.append((.tag, tag)) }
        let text = infoText ?? item.meta ?? ""
        for word in text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }) { tokens.append((.text, String(word))) }
        if let b = item.badge { tokens.append((.badge, b.text)) }

        var pieces: [Piece] = []
        var lineY = y
        var px = left
        var lineRight = firstLineRight
        let space = m.width(" ", .meta)
        for (i, (kind, s)) in tokens.enumerated() {
            let isChip = kind != .text
            let natural = isChip ? ceil(m.width(s, .chip)) + Metrics.chipPadX * 2 : ceil(m.width(s, .meta))
            let gap: CGFloat
            if px == left { gap = 0 }
            else if kind == .text, i > 0, tokens[i - 1].0 == .text { gap = space }
            else { gap = Metrics.pieceGap }
            if px > left, px + gap + natural > lineRight {
                lineY += Metrics.infoLine
                px = left
                lineRight = right
            }
            let start = px == left ? left : px + gap
            // A single piece wider than a whole line keeps the line width;
            // the app draws it shortened (only possible for one very long
            // word or tag).
            let w = min(natural, lineRight - start)
            let h = isChip ? Metrics.chipH : Metrics.infoLine
            pieces.append(Piece(kind: kind, text: s, rect: CGRect(x: start, y: lineY + (Metrics.infoLine - h) / 2, width: w, height: h)))
            px = start + w
        }
        y = lineY + Metrics.infoLine

        // The inline editor, when one is open on this card.
        var editor: CGRect?
        if editorHeight > 0 {
            editor = CGRect(x: left, y: y, width: inner, height: editorHeight)
            y += editorHeight
        }

        // Body.
        var bodyLines: [BodyLine] = []
        var bodyIsEmptyText = false
        var openButton: CGRect?
        if expanded {
            y += Metrics.bodyGap
            let source: String
            if let b = item.body, !b.isEmpty { source = b } else { source = emptyBody; bodyIsEmptyText = true }
            for paragraph in source.components(separatedBy: "\n") {
                let lines = paragraph.trimmingCharacters(in: .whitespaces).isEmpty
                    ? [""] : wrap(paragraph, width: inner, font: .body, measure: m)
                for line in lines {
                    bodyLines.append(BodyLine(text: line, y: y))
                    y += Metrics.bodyLine
                }
            }
            if item.hasOpenTarget {
                y += 4
                let w = ceil(m.width(openLabel, .button)) + Metrics.buttonPadX * 2
                openButton = CGRect(x: right - w, y: y, width: w, height: Metrics.buttonH)
                y += Metrics.buttonH
            }
        }
        y += Metrics.padY

        return ListCardLayout(width: width, height: y, titleLines: titleLines, titleY: titleY, pieces: pieces,
                              buttons: buttons, expanded: expanded, bodyLines: bodyLines,
                              bodyIsEmptyText: bodyIsEmptyText, openButton: openButton, editor: editor)
    }

    /// Greedy word wrap without a line limit. A word wider than the line is
    /// split at the character that no longer fits.
    public static func wrap(_ s: String, width: CGFloat, font: Font, measure m: Measure) -> [String] {
        guard width > 0 else { return [s] }
        var lines: [String] = []
        var line = ""
        for word in s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init) {
            let candidate = line.isEmpty ? word : line + " " + word
            if m.width(candidate, font) <= width { line = candidate; continue }
            if !line.isEmpty { lines.append(line); line = "" }
            var rest = word
            while m.width(rest, font) > width && rest.count > 1 {
                var head = rest
                while head.count > 1 && m.width(head, font) > width { head.removeLast() }
                lines.append(head)
                rest = String(rest.dropFirst(head.count))
            }
            line = rest
        }
        if !line.isEmpty { lines.append(line) }
        return lines.isEmpty ? [""] : lines
    }
}
