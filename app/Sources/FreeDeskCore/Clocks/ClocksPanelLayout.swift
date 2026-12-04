import Foundation

/// The vertical layout of the clocks panel's rows: where each row starts,
/// its height, and the height of the whole list with the note below it.
/// The panel's list scrolls when `contentHeight` is more than the height
/// the panel gets (the host limits a panel to the space above the Dock), so
/// every city stays reachable.
public struct ClocksPanelLayout: Equatable, Sendable {
    /// Text heights and spacing, measured by the view from its fonts.
    public struct Metrics: Equatable, Sendable {
        public var titleHeight: CGFloat
        public var detailLineHeight: CGFloat
        public var timeHeight: CGFloat
        public var rowPad: CGFloat
        public var noteGap: CGFloat
        public var noteHeight: CGFloat
        public init(titleHeight: CGFloat, detailLineHeight: CGFloat, timeHeight: CGFloat,
                    rowPad: CGFloat, noteGap: CGFloat, noteHeight: CGFloat) {
            self.titleHeight = titleHeight
            self.detailLineHeight = detailLineHeight
            self.timeHeight = timeHeight
            self.rowPad = rowPad
            self.noteGap = noteGap
            self.noteHeight = noteHeight
        }
    }

    public struct Row: Equatable, Sendable {
        /// Distance from the top of the list.
        public let y: CGFloat
        public let height: CGFloat
    }

    public let rows: [Row]
    /// Distance of the note from the top of the list.
    public let noteY: CGFloat
    public let contentHeight: CGFloat

    /// - Parameter detailLines: the number of detail lines of each row (the
    ///   detail text wraps to at most two lines).
    public static func make(detailLines: [Int], metrics m: Metrics) -> ClocksPanelLayout {
        var y: CGFloat = 0
        var rows: [Row] = []
        for lines in detailLines {
            let text = m.titleHeight + CGFloat(max(0, lines)) * m.detailLineHeight
            let h = m.rowPad * 2 + max(text, m.timeHeight)
            rows.append(Row(y: y, height: h))
            y += h
        }
        let noteY = y + m.noteGap
        return ClocksPanelLayout(rows: rows, noteY: noteY, contentHeight: noteY + m.noteHeight)
    }

    /// The list does not fit in `visibleHeight` and must scroll.
    public func scrolls(visibleHeight: CGFloat) -> Bool {
        contentHeight > visibleHeight
    }

    /// The indexes of the rows that intersect the band from `top` to
    /// `bottom` (for drawing only what is visible).
    public func rows(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        let first = rows.firstIndex { $0.y + $0.height > top } ?? rows.count
        let end = rows[first...].firstIndex { $0.y >= bottom } ?? rows.count
        return first..<end
    }
}
