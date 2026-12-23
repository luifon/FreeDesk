import AppKit
import FreeDeskCore

/// The notch's meetings: the cards of the meetings page, read through
/// `CalendarService` (the reader the calendar widget uses too), with the
/// calendar names and colors of `CalendarService.appearance()`. The cards
/// and their colors are built in FreeDeskCore (`NotchMeetings`).
final class MeetingSource {
    private let service = CalendarService.shared

    /// The next meetings at the time `now`: upcoming or running, within 18
    /// hours, all-day events left out.
    func cards(now: Date) -> [NotchMeetingCard] {
        let end = now.addingTimeInterval(18 * 3600)
        return NotchMeetings.cards(events: service.events(from: now.addingTimeInterval(-86400), to: end),
                                   now: now, days: service.days, rules: service.rules,
                                   appearance: service.appearance())
    }
}

/// The App-side colors of `MeetingPalette`.
enum MeetingColors {
    static func ns(_ c: HexColor) -> NSColor { CalendarStyle.color(c) }

    /// The fill of a state; `bright` is the flash step of a red meeting.
    static func fill(_ u: MeetingUrgency, on surface: MeetingSurface, bright: Bool = false) -> NSColor {
        let base = MeetingPalette.background(u, on: surface)
        return ns(bright ? MeetingPalette.flashed(base) : base)
    }

    /// Title, calendar and people colors, readable on every fill of the
    /// state (`MeetingPalette.text`).
    /// `calendarName` is the color of the calendar name; `nameLabelled` is
    /// true when the name is drawn inside its label (`CalendarDraw.calendarName`).
    static func text(_ calendar: HexColor, _ u: MeetingUrgency, on surface: MeetingSurface)
        -> (title: NSColor, calendar: NSColor, calendarName: NSColor, nameLabelled: Bool, people: NSColor) {
        let t = MeetingPalette.text(calendar: calendar, urgency: u, on: surface)
        return (ns(t.title), ns(t.calendar), ns(t.calendarName), t.calendarNameLabel != nil, ns(t.people))
    }

    /// The recording text: the mock's `#ff5b4f`.
    static let recording = NSColor(hex: 0xff5b4f)
}
