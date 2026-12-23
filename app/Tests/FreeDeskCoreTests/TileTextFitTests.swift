import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

/// Every character is 7 points wide.
private func measure(_ s: String) -> CGFloat { CGFloat(s.count) * 7 }

@Suite("Tile text without \"…\"")
struct TileTextFitTests {
    @Test("The whole text on one line when it fits; the tile is as wide as the text")
    func oneLine() {
        let l = TileTextFit.layout(title: "Pay rent", detail: "today", minWidth: 80, maxWidth: 240, padding: 16, measure: measure)
        #expect(l.lines == ["Pay rent · today"] && l.showsDetail && l.complete)
        #expect(l.width == CGFloat("Pay rent · today".count * 7 + 16))
    }

    @Test("The detail is dropped before the title wraps")
    func dropDetail() {
        // 30 characters fit in 240 - 16 = 224 points (32 characters).
        let title = String(repeating: "a", count: 30)
        let l = TileTextFit.layout(title: title, detail: "overdue 2 d", minWidth: 80, maxWidth: 240, padding: 16, measure: measure)
        #expect(l.lines == [title] && !l.showsDetail && l.complete)
    }

    @Test("A long title wraps onto two lines at a space, no character is lost")
    func twoLines() {
        let title = "Pay the electricity bill before the end of the month"
        let l = TileTextFit.layout(title: title, detail: "overdue 2 d", minWidth: 80, maxWidth: 240, padding: 16, measure: measure)
        #expect(l.lines.count == 2 && l.complete && !l.showsDetail)
        #expect(l.lines.joined(separator: " ") == title)
        #expect(l.lines.allSatisfy { measure($0) <= l.width - 16 })
        #expect(!l.lines.joined().contains("…"))
    }

    @Test("A title longer than two lines at the largest width is shortened without \"…\"")
    func tooLong() {
        let title = Array(repeating: "word", count: 30).joined(separator: " ")
        let l = TileTextFit.layout(title: title, detail: nil, minWidth: 80, maxWidth: 240, padding: 16, measure: measure)
        #expect(l.lines.count == 2 && !l.complete && l.width == 240)
        #expect(!l.lines.joined().contains("…"))
    }

    @Test("A word wider than a line is broken between characters")
    func longWord() {
        #expect(TileTextFit.wrap("abcdefghij", width: 35, maxLines: 2, measure: measure) == ["abcde", "fghij"])
        #expect(TileTextFit.wrap("abcdefghijk", width: 35, maxLines: 2, measure: measure) == nil)
    }

    @Test("A label drops its name, not part of it")
    func label() {
        #expect(TileTextFit.label(name: "WORK", rest: "13:00", width: 100, measure: measure) == "WORK · 13:00")
        #expect(TileTextFit.label(name: "EXAMPLECO", rest: "13:00 · IN 21M", width: 120, measure: measure) == "13:00 · IN 21M")
    }

    @Test("A name inside its label counts the label's padding, and is dropped whole when the line does not fit")
    func labelName() {
        let padded: (String) -> CGFloat = { measure($0) + CalendarNameLabel.paddingX * 2 }
        // "WORK" 28 + 14 padding, " · 13:00" 56: 98.
        #expect(TileTextFit.labelName(name: "WORK", rest: "13:00", width: 98, nameWidth: padded, measure: measure) == "WORK")
        #expect(TileTextFit.labelName(name: "WORK", rest: "13:00", width: 97, nameWidth: padded, measure: measure) == nil)
        // Without the label the same line fits in 84.
        #expect(TileTextFit.label(name: "WORK", rest: "13:00", width: 84, measure: measure) == "WORK · 13:00")
        #expect(TileTextFit.labelName(name: "", rest: "13:00", width: 200, nameWidth: padded, measure: measure) == nil)
    }

    @Test("The label's padding alone can make the name be left out whole")
    func labelPaddingDropsName() {
        let padded: (String) -> CGFloat = { measure($0) + CalendarNameLabel.paddingX * 2 }
        // Plain "TEAM · IN 3M" is 84 and fits in 90; with the label it is 98.
        #expect(TileTextFit.label(name: "TEAM", rest: "IN 3M", width: 90, measure: measure) == "TEAM · IN 3M")
        #expect(TileTextFit.labelName(name: "TEAM", rest: "IN 3M", width: 90, nameWidth: padded, measure: measure) == nil)
        #expect(TileTextFit.labelName(name: "TEAM", rest: "IN 3M", width: 98, nameWidth: padded, measure: measure) == "TEAM")
    }

    // MARK: A title with a name at its right (notch cards, calendar panel rows)

    private func small(_ s: String) -> CGFloat { CGFloat(s.count) * 6 }

    @Test("Title and name on one line when both fit")
    func titleAndNameOneLine() {
        let f = TileTextFit.titleWithName(title: "Design review", nameWidth: 60, width: 200, gap: 10,
                                          measure: measure, measureSmall: small)
        #expect(f == .init(showsName: true, lines: ["Design review"], small: false, complete: true))
    }

    @Test("A long title wraps onto two small lines and the name stays whole")
    func titleWrapsBesideName() {
        // 39 characters: 273 at 7, too wide for 200 - 60 - 10 = 130; two lines at 6 per character.
        let title = "Quarterly planning with the design team"
        let f = TileTextFit.titleWithName(title: title, nameWidth: 60, width: 200, gap: 10,
                                          measure: measure, measureSmall: small)
        #expect(f.showsName && f.small && f.complete)
        #expect(f.lines == ["Quarterly planning", "with the design team"])
        #expect(!f.lines.joined().contains("…"))
    }

    @Test("The name is left out whole when the title does not fit on two lines beside it")
    func nameLeftOutForTitle() {
        // Two small lines of 130 hold 42 characters; this title needs more,
        // and fits on two lines of the whole 200.
        let title = "Quarterly planning review with the whole design team"
        let f = TileTextFit.titleWithName(title: title, nameWidth: 60, width: 200, gap: 10,
                                          measure: measure, measureSmall: small)
        #expect(!f.showsName && f.small && f.complete && f.lines.count == 2)
    }

    @Test("A name wider than half the line is left out whole, not shortened")
    func wideNameLeftOut() {
        #expect(TileTextFit.keepsName(nameWidth: 100, width: 200))
        #expect(!TileTextFit.keepsName(nameWidth: 101, width: 200))
        let f = TileTextFit.titleWithName(title: "Sync", nameWidth: 120, width: 200, gap: 10,
                                          measure: measure, measureSmall: small)
        #expect(f == .init(showsName: false, lines: ["Sync"], small: false, complete: true))
    }

    @Test("Only a title longer than two small lines at the whole width ends after the second, without …")
    func titleTooLong() {
        let title = String(repeating: "word ", count: 30)
        let f = TileTextFit.titleWithName(title: title, nameWidth: nil, width: 100, gap: 10,
                                          measure: measure, measureSmall: small)
        #expect(!f.complete && f.lines.count == 2 && !f.showsName)
        #expect(!f.lines.joined().contains("…"))
    }
}
