import CoreGraphics
import Foundation

/// How a Dock tile fits "title · detail" without cutting text with "…"
/// (decided 2026-12-10): the whole text on one line when it fits; else the
/// detail is dropped (the tool tip keeps it) and the title is on one line;
/// else the title is wrapped onto two lines. The tile grows up to its
/// largest width before it wraps. A title that needs more than two lines at
/// the largest width is the only case that is shortened: the second line
/// ends at a word (or character) boundary, without "…", and the tool tip
/// has the whole text.
public enum TileTextFit {
    public struct Layout: Equatable, Sendable {
        /// The tile width.
        public var width: CGFloat
        /// One or two value lines.
        public var lines: [String]
        /// False when the detail was dropped.
        public var showsDetail: Bool
        /// False only when the title needed more than two lines.
        public var complete: Bool
    }

    public static let separator = " · "

    /// `measure` gives a text's width in the value font; `padding` is the
    /// space left and right of the text inside the tile; `minWidth` and
    /// `maxWidth` bound the tile.
    public static func layout(title: String, detail: String?, minWidth: CGFloat, maxWidth: CGFloat,
                              padding: CGFloat, measure: (String) -> CGFloat) -> Layout {
        let room = maxWidth - padding
        let widthFor: (CGFloat) -> CGFloat = { min(maxWidth, max(minWidth, ceil($0) + padding)) }
        if let detail, !detail.isEmpty {
            let full = title + separator + detail
            let w = measure(full)
            if w <= room { return Layout(width: widthFor(w), lines: [full], showsDetail: true, complete: true) }
        }
        let tw = measure(title)
        if tw <= room { return Layout(width: widthFor(tw), lines: [title], showsDetail: detail == nil || detail!.isEmpty, complete: true) }
        // Two lines: the narrowest tile in which the title wraps onto two.
        var w = max(minWidth, ceil(tw / 2) + padding)
        while w <= maxWidth {
            if let lines = wrap(title, width: w - padding, maxLines: 2, measure: measure) {
                let used = lines.map(measure).max() ?? 0
                return Layout(width: widthFor(used), lines: lines, showsDetail: false, complete: true)
            }
            w += 4
        }
        return Layout(width: maxWidth, lines: forced(title, width: room, lines: 2, measure: measure),
                      showsDetail: false, complete: false)
    }

    /// The text wrapped at spaces onto at most `maxLines` lines of `width`;
    /// a word wider than a line is broken between characters. `nil` when
    /// the text needs more lines.
    public static func wrap(_ text: String, width: CGFloat, maxLines: Int, measure: (String) -> CGFloat) -> [String]? {
        let all = lines(text, width: width, measure: measure)
        return all.count <= maxLines ? all : nil
    }

    /// The first `lines` lines of the wrapped text.
    static func forced(_ text: String, width: CGFloat, lines n: Int, measure: (String) -> CGFloat) -> [String] {
        Array(lines(text, width: width, measure: measure).prefix(n))
    }

    static func lines(_ text: String, width: CGFloat, measure: (String) -> CGFloat) -> [String] {
        var out: [String] = []
        var current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let candidate = current.isEmpty ? word : current + " " + word
            if measure(candidate) <= width {
                current = candidate
                continue
            }
            if !current.isEmpty { out.append(current) }
            // A word wider than the line is broken between characters.
            var rest = word
            while measure(rest) > width, rest.count > 1 {
                var cut = rest.count - 1
                while cut > 1, measure(String(rest.prefix(cut))) > width { cut -= 1 }
                out.append(String(rest.prefix(cut)))
                rest = String(rest.dropFirst(cut))
            }
            current = rest
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// A label line "name · rest" (for example "WORK · 13:00 · IN 12M"): the
    /// whole label when it fits, else `rest` alone (the name is dropped, not
    /// shortened).
    public static func label(name: String, rest: String, width: CGFloat, measure: (String) -> CGFloat) -> String {
        let full = name.isEmpty ? rest : name + separator + rest
        return measure(full) <= width ? full : rest
    }

    /// The same rule when the name is drawn apart from the rest (inside the
    /// calendar name label, `CalendarNameLabel`): `nameWidth` gives the
    /// width the name takes as drawn, the label included, and `measure` the
    /// width of `separator + rest`. Returns the name when the whole line
    /// fits, else `nil` (the name is dropped, not shortened).
    public static func labelName(name: String, rest: String, width: CGFloat, nameWidth: (String) -> CGFloat,
                                 measure: (String) -> CGFloat) -> String? {
        guard !name.isEmpty else { return nil }
        return nameWidth(name) + measure(separator + rest) <= width ? name : nil
    }

    // MARK: A title with a name at its right

    /// The largest share of a line that a name at the right of a title
    /// (the calendar name on a notch card or a calendar panel row) may
    /// take. A wider name is left out whole, not shortened.
    public static let maxNameShare: CGFloat = 0.5

    /// Whether a name `nameWidth` wide (its label included) is shown at the
    /// right of a line `width` wide.
    public static func keepsName(nameWidth: CGFloat, width: CGFloat, maxShare: CGFloat = maxNameShare) -> Bool {
        nameWidth > 0 && nameWidth <= width * maxShare
    }

    /// How a title and a name share a line that is `width` wide.
    public struct TitleWithName: Equatable, Sendable {
        /// False when the name is left out.
        public var showsName: Bool
        /// One or two title lines.
        public var lines: [String]
        /// True when the lines are in the smaller font.
        public var small: Bool
        /// False only when the title needed more than two small lines.
        public var complete: Bool
    }

    /// A title on one line in its font, else wrapped onto two lines in the
    /// smaller font (`measureSmall`), with the name (`nameWidth` wide, nil
    /// when there is none) at the right and `gap` between them. The name is
    /// kept while it takes at most `maxNameShare` of the line and the title
    /// fits on two lines beside it; else it is left out whole and the title
    /// takes the whole line. Nothing is cut with "…"; only a title that
    /// needs more than two small lines at the whole width ends after the
    /// second line, at a word.
    public static func titleWithName(title: String, nameWidth: CGFloat?, width: CGFloat, gap: CGFloat,
                                     measure: (String) -> CGFloat,
                                     measureSmall: (String) -> CGFloat) -> TitleWithName {
        var tries: [Bool] = []
        if let nameWidth, keepsName(nameWidth: nameWidth, width: width) { tries.append(true) }
        tries.append(false)
        for withName in tries {
            let room = withName ? width - (nameWidth ?? 0) - gap : width
            if measure(title) <= room {
                return TitleWithName(showsName: withName, lines: [title], small: false, complete: true)
            }
            if let lines = wrap(title, width: room, maxLines: 2, measure: measureSmall) {
                return TitleWithName(showsName: withName, lines: lines, small: true, complete: true)
            }
        }
        return TitleWithName(showsName: false, lines: forced(title, width: width, lines: 2, measure: measureSmall),
                             small: true, complete: false)
    }
}
