import Foundation
import Testing
@testable import FreeDeskCore

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()
private let days = CalendarDays(calendar: utc)
/// 2027-01-15 10:00:00 UTC.
private let t0 = utc.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 10))!

private func event(_ id: String, start: TimeInterval, minutes: Double = 30, calendar: String = "Work",
                   title: String = "Example meeting", allDay: Bool = false,
                   people: [CalendarPerson] = []) -> CalendarEvent {
    let s = t0.addingTimeInterval(start)
    return CalendarEvent(id: id, title: title, start: s, end: s.addingTimeInterval(minutes * 60), isAllDay: allDay,
                         calendar: calendar, attendees: people)
}

private let look = CalendarAppearance(
    file: CalendarColors.parse(Data(##"{ "Work": "#78aaff", "Team": "#f4be52" }"##.utf8)).colors,
    overrides: [CalendarOverride(title: "team@example.com", name: "Team", color: "#f4be52")],
    own: ["Personal": HexColor(hex: "#34c759")!])

@Suite("Notch meeting colors")
struct NotchColorTests {
    @Test("Contrast ratio matches WCAG 2 for black and white")
    func contrast() {
        let black = HexColor(hex: "#000")!, white = HexColor(hex: "#fff")!
        #expect(abs(black.contrast(with: white) - 21) < 0.01)
        #expect(abs(white.contrast(with: white) - 1) < 0.001)
    }

    @Test("A readable calendar color is kept unchanged on the calm card and bar")
    func calmKeepsColor() {
        let blue = HexColor(hex: "#78aaff")!
        #expect(MeetingPalette.text(calendar: blue, urgency: .calm, on: .card).calendar == blue)
        #expect(MeetingPalette.text(calendar: blue, urgency: .calm, on: .bar).calendar == blue)
    }

    @Test("Red has two fills: the base and the 1.45 brighter flash step")
    func redFrames() {
        let frames = MeetingPalette.backgrounds(.now, on: .card)
        #expect(frames.count == 2)
        #expect(frames[0] == HexColor(hex: "#d24b3b"))
        #expect(frames[1] == HexColor(red: 0xff, green: 0x6d, blue: 0x56))
        #expect(MeetingPalette.backgrounds(.soon, on: .card).count == 1)
    }

    @Test("Title, calendar text and people reach 4.5:1 on every fill of every state", arguments: [
        "#78aaff", "#4d9fff", "#f4be52", "#73e9ac", "#e6b72e", "#d24b3b", "#ffffff", "#000000", "#6c6a63", "#ff9500",
    ])
    func everyStateReadable(hex: String) {
        let c = HexColor(hex: hex)!
        for u in [MeetingUrgency.calm, .soon, .now] {
            for s in [MeetingSurface.bar, .card] {
                let t = MeetingPalette.text(calendar: c, urgency: u, on: s)
                for fill in MeetingPalette.backgrounds(u, on: s) {
                    for (role, color) in [("title", t.title), ("calendar", t.calendar), ("people", t.people)] {
                        #expect(color.contrast(with: fill) >= 4.5, "\(hex) \(u) \(s) \(role) on \(fill)")
                    }
                }
            }
        }
    }

    @Test("The blue calendar text on red is readable on both flash steps (it was 1.94:1 on the bright step)")
    func blueOnRed() {
        let blue = HexColor(hex: "#78aaff")!
        let t = MeetingPalette.text(calendar: blue, urgency: .now, on: .bar)
        #expect(t.calendar.luminance < MeetingPalette.red.luminance)   // dark text on red
        #expect(t.calendar.contrast(with: MeetingPalette.red) >= 4.5)
        #expect(t.calendar.contrast(with: MeetingPalette.flashed(MeetingPalette.red)) >= 4.5)
    }

    @Test("On amber, a yellow calendar is darkened toward the amber ink, not replaced")
    func amberKeepsHue() {
        let yellow = HexColor(hex: "#f4be52")!
        let text = MeetingPalette.text(calendar: yellow, urgency: .soon, on: .card).calendar
        #expect(text != yellow)
        #expect(text != MeetingPalette.onAmber)
        #expect(text.red > text.blue)   // still a yellow-brown, not grey or blue
    }

    @Test("The calendar name is in a near-black label on amber and red only, in the calendar's own color", arguments: [
        "#78aaff", "#ff7417", "#f4be52", "#e6b72e", "#ffffff",
    ])
    func calendarNameLabel(hex: String) {
        let c = HexColor(hex: hex)!
        for s in [MeetingSurface.bar, .card] {
            let calm = MeetingPalette.text(calendar: c, urgency: .calm, on: s)
            #expect(calm.calendarNameLabel == nil)
            #expect(calm.calendarName == calm.calendar)   // plain text, as before
            for u in [MeetingUrgency.soon, .now] {
                let t = MeetingPalette.text(calendar: c, urgency: u, on: s)
                #expect(t.calendarNameLabel == HexColor(hex: "#111111"), "\(hex) \(u) \(s)")
                #expect(t.calendarName == c, "\(hex) \(u) \(s): a readable color is unchanged inside the label")
            }
        }
        #expect(CalendarNameLabel.textColor(calendar: c) == c)
    }

    @Test("Inside the label every calendar color reaches 4.5:1; a dark one is lightened only as far as needed",
          arguments: ["#000000", "#111111", "#1a1a1a", "#2a1c00", "#3b2a6e", "#6c6a63", "#d24b3b", "#78aaff", "#ff7417"])
    func labelContrast(hex: String) {
        let c = HexColor(hex: hex)!
        let text = CalendarNameLabel.textColor(calendar: c)
        #expect(text.contrast(with: CalendarNameLabel.fill) >= 4.5, "\(hex) → \(text)")
        if c.contrast(with: CalendarNameLabel.fill) >= 4.5 {
            #expect(text == c)
        } else {
            #expect(text != c)
            // The smallest step: one step less toward the light ink is below 4.5:1.
            var step = 1.0
            while step <= 40, c.mixed(with: CalendarNameLabel.lightInk, step / 40) != text { step += 1 }
            #expect(step <= 40)
            if step > 1 {
                #expect(c.mixed(with: CalendarNameLabel.lightInk, (step - 1) / 40).contrast(with: CalendarNameLabel.fill) < 4.5)
            }
        }
        // The notch colors use the same rule.
        for u in [MeetingUrgency.soon, .now] {
            #expect(MeetingPalette.text(calendar: c, urgency: u, on: .card).calendarName == text)
        }
    }

    @Test("A dark purple calendar keeps its hue inside the label")
    func labelKeepsHue() {
        let purple = HexColor(hex: "#3b2a6e")!
        let text = CalendarNameLabel.textColor(calendar: purple)
        #expect(text != purple)
        #expect(text.blue > text.red && text.blue > text.green)
    }

    @Test("Which states draw the calendar name label")
    func calendarNameLabelStates() {
        #expect(!CalendarNameLabel.shown(MeetingUrgency.calm))
        #expect(CalendarNameLabel.shown(MeetingUrgency.soon))
        #expect(CalendarNameLabel.shown(MeetingUrgency.now))
        #expect(!CalendarNameLabel.shown(EventTimeState.later))
        #expect(!CalendarNameLabel.shown(EventTimeState.past))
        #expect(CalendarNameLabel.shown(EventTimeState.soon))
        #expect(CalendarNameLabel.shown(EventTimeState.now))
        #expect(CalendarNameLabel.fill == HexColor(hex: "#111111"))
        #expect(CalendarNameLabel.cornerRadius == 4 && CalendarNameLabel.paddingX == 7 && CalendarNameLabel.paddingY == 2)
    }

    @Test("The time text on red stays dark; only the name moves into the label")
    func timeStaysDarkOnRed() {
        let orange = HexColor(hex: "#ff7417")!
        let t = MeetingPalette.text(calendar: orange, urgency: .now, on: .card)
        #expect(t.calendar != orange)
        #expect(t.calendar.contrast(with: MeetingPalette.red) >= 4.5)
    }

    @Test("Urgency sets the background; the calm bar is black and the calm card dark")
    func backgrounds() {
        #expect(MeetingPalette.background(.calm, on: .bar) == HexColor(hex: "#000000"))
        #expect(MeetingPalette.background(.calm, on: .card) == HexColor(hex: "#151517"))
        #expect(MeetingPalette.background(.soon, on: .bar) == HexColor(hex: "#e6b72e"))
        #expect(MeetingPalette.background(.now, on: .card) == HexColor(hex: "#d24b3b"))
    }
}

@Suite("Notch meeting cards")
struct NotchCardTests {
    @Test("Cards: next timed meetings, ended and all-day left out, at most four, calendar order")
    func selection() {
        let events = [
            event("ended", start: -3600),
            event("allday", start: 0, minutes: 1440, allDay: true),
            event("c", start: 3 * 3600),
            event("a", start: 12 * 60),
            event("live", start: -10 * 60),
            event("b", start: 2 * 3600),
            event("d", start: 4 * 3600),
        ]
        let cards = NotchMeetings.cards(events: events, now: t0, days: days, appearance: look)
        #expect(cards.map(\.id) == ["live", "a", "b", "c"])
    }

    @Test("Each copy of a meeting in two calendars gets its own card with its calendar's name and color")
    func copies() {
        let events = [event("w", start: 600, calendar: "Work"), event("t", start: 600, calendar: "team@example.com")]
        let cards = NotchMeetings.cards(events: events, now: t0, days: days, appearance: look)
        #expect(cards.map(\.calendarName) == ["Work", "Team"])
        #expect(cards.map(\.color) == [HexColor(hex: "#78aaff")!, HexColor(hex: "#f4be52")!])
    }

    @Test("Card urgency, countdown and time line at the agreed thresholds")
    func urgency() {
        let e = [event("m", start: 0)]
        func card(_ secondsBefore: TimeInterval) -> NotchMeetingCard {
            NotchMeetings.cards(events: e, now: t0.addingTimeInterval(-secondsBefore), days: days, appearance: look)[0]
        }
        #expect(card(16 * 60).urgency == .calm)
        #expect(card(12 * 60).urgency == .soon)
        #expect(card(12 * 60).timeLine == "10:00 – 10:30 · in 12m")
        #expect(card(3 * 60).urgency == .now)
        #expect(card(3 * 60).flashes)
        #expect(!card(12 * 60).flashes)
        #expect(card(-4 * 60).countdown == "live")
        #expect(card(-4 * 60).urgency == .now)
    }

    @Test("A calendar without a configured color uses its own color, else the fallback blue")
    func colorFallback() {
        let events = [event("p", start: 600, calendar: "Personal"), event("x", start: 700, calendar: "Other")]
        let cards = NotchMeetings.cards(events: events, now: t0, days: days, appearance: look)
        #expect(cards.map(\.color) == [HexColor(hex: "#34c759")!, .fallback])
    }

    @Test("People line: three names, then +N; address before the @ when there is no name")
    func people() {
        let p = [CalendarPerson(name: "Ana Example"), CalendarPerson(email: "ben@example.com"),
                 CalendarPerson(name: " "), CalendarPerson(name: "Chloe Test"), CalendarPerson(name: "Dev Placeholder")]
        #expect(NotchMeetings.peopleLine(p) == "with Ana Example, ben, Chloe Test +1")
        #expect(NotchMeetings.peopleLine([CalendarPerson(name: "Ana Example")]) == "with Ana Example")
        #expect(NotchMeetings.peopleLine([]) == nil)
    }
}

@Suite("Notch bar")
struct NotchBarTests {
    let next = NotchMeetingCard(id: "m1", title: "Design review with a long title", calendarName: "Team calendar long",
                                color: HexColor(hex: "#78aaff")!, span: "10:00 – 10:30", countdown: "in 3m",
                                people: nil, urgency: .now)

    @Test("Meeting: the whole title at the left, calendar name and countdown at the right, urgency and color; no \"…\"")
    func meeting() {
        let s = NotchBarState.make(dictation: .idle, next: next, showsMeetings: true, message: nil, now: t0)
        #expect(s.kind == .meeting)
        #expect(s.left == "Design review with a long title")
        #expect(s.right == "Team calendar long · in 3m")
        // The bar leaves out the name first when the right side is too wide.
        #expect(s.rightName == "Team calendar long" && s.rightRest == "in 3m")
        #expect(!s.left.contains("…") && !s.right.contains("…"))
        #expect(s.urgency == .now)
        #expect(s.calendarColor == HexColor(hex: "#78aaff"))
        #expect(s.flashes(MeetingAcknowledgements()))
        var ack = MeetingAcknowledgements()
        ack.acknowledge(next)
        #expect(!s.flashes(ack))
    }

    @Test("Recording comes before the meeting, on the black bar, with the elapsed time")
    func recording() {
        let s = NotchBarState.make(dictation: .recording(.pt, since: t0.addingTimeInterval(-12)), next: next,
                                   showsMeetings: true, message: nil, now: t0)
        #expect(s.kind == .recording)
        #expect(s.left == "● REC pt")
        #expect(s.right == "00:12")
        #expect(s.urgency == .calm)
        #expect(!s.flashes(MeetingAcknowledgements()))
    }

    @Test("Transcribing after the recording stops")
    func transcribing() {
        let s = NotchBarState.make(dictation: .transcribing(.en, since: t0), next: nil, showsMeetings: true,
                                   message: nil, now: t0)
        #expect(s.kind == .transcribing)
        #expect(s.left == "dictation en")
        #expect(s.right == "transcribing…")
    }

    @Test("Messages and the empty bar")
    func messages() {
        #expect(NotchBarState.make(dictation: .idle, next: nil, showsMeetings: true, message: nil, now: t0).left
                == "no more meetings")
        let denied = NotchBarState.make(dictation: .idle, next: next, showsMeetings: true, message: "No calendar access", now: t0)
        #expect(denied.kind == .message && denied.left == "No calendar access" && denied.urgency == .calm)
        #expect(NotchBarState.make(dictation: .idle, next: nil, showsMeetings: false, message: nil, now: t0).kind == .empty)
    }

    @Test("Elapsed time format", arguments: [(0.0, "00:00"), (12.0, "00:12"), (75.0, "01:15"), (3723.0, "1:02:03")])
    func elapsed(seconds: Double, text: String) {
        #expect(NotchBarState.elapsed(since: t0, now: t0.addingTimeInterval(seconds)) == text)
    }
}

@Suite("Notch acknowledgements and flash timer")
struct NotchAcknowledgementTests {
    func card(_ id: String, _ urgency: MeetingUrgency, endsIn minutes: Double = 30) -> NotchMeetingCard {
        NotchMeetingCard(id: id, title: "Example", calendarName: "Work", color: .fallback, span: "10:00 – 10:30",
                         countdown: "in 3m", people: nil, urgency: urgency, end: t0.addingTimeInterval(minutes * 60))
    }

    @Test("A click during amber records nothing: the red flash still starts at 5 minutes")
    func amberDoesNotSuppress() {
        var ack = MeetingAcknowledgements()
        let amber = ack.acknowledge(card("m", .soon))
        let calm = ack.acknowledge(card("m", .calm))
        #expect(!amber && !calm)
        #expect(ack.flashes(card("m", .now)))
    }

    @Test("A red click stops the flash of that occurrence only")
    func redStops() {
        var ack = MeetingAcknowledgements()
        let recorded = ack.acknowledge(card("m", .now))
        #expect(recorded)
        #expect(!ack.flashes(card("m", .now)))
        #expect(ack.flashes(card("other", .now)))
    }

    @Test("Kept while the meeting is not among the shown cards, dropped when the occurrence ends")
    func keptUntilEnd() {
        var ack = MeetingAcknowledgements()
        ack.acknowledge(card("m", .now, endsIn: 30))
        ack.prune(now: t0.addingTimeInterval(10 * 60))      // the card list no longer has "m"
        #expect(ack.contains("m"))
        #expect(!ack.flashes(card("m", .now)))
        ack.prune(now: t0.addingTimeInterval(30 * 60))
        #expect(!ack.contains("m"))
    }

    @Test("Flash timer: on for a flashing bar; for cards only while the meetings page is open")
    func timerGate() {
        let none = MeetingAcknowledgements()
        let red = card("m", .now)
        let redBar = NotchBarState(kind: .meeting, left: "Example", right: "in 3m", urgency: .now, meetingId: "m")
        let recording = NotchBarState(kind: .recording, left: "● REC pt", right: "00:01")
        #expect(NotchFlash.needsTimer(bar: redBar, cards: [red], acknowledged: none, expanded: false, meetingsPageShown: false))
        #expect(!NotchFlash.needsTimer(bar: recording, cards: [red], acknowledged: none, expanded: false, meetingsPageShown: true))
        #expect(!NotchFlash.needsTimer(bar: recording, cards: [red], acknowledged: none, expanded: true, meetingsPageShown: false))
        #expect(NotchFlash.needsTimer(bar: recording, cards: [red], acknowledged: none, expanded: true, meetingsPageShown: true))
        var ack = MeetingAcknowledgements()
        ack.acknowledge(red)
        #expect(!NotchFlash.needsTimer(bar: redBar, cards: [red], acknowledged: ack, expanded: true, meetingsPageShown: true))
        // A fifth red card is not drawn, so it does not need the timer.
        let hidden = (1...4).map { card("c\($0)", .calm) } + [card("late", .now)]
        #expect(!NotchFlash.needsTimer(bar: recording, cards: hidden, acknowledged: none, expanded: true, meetingsPageShown: true))
    }
}
