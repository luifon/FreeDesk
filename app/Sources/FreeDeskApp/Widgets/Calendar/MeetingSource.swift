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

    static func background(_ u: MeetingUrgency, on surface: MeetingSurface) -> NSColor {
        ns(MeetingPalette.background(u, on: surface))
    }

    static func ink(_ u: MeetingUrgency) -> NSColor { ns(MeetingPalette.ink(u)) }

    /// Secondary text (the people line) on each background, from the
    /// approved mock.
    static func secondary(_ u: MeetingUrgency) -> NSColor {
        switch u {
        case .calm: return CalendarStyle.faint
        case .soon: return CalendarStyle.onAmberSecondary
        case .now: return CalendarStyle.onRedSecondary
        }
    }

    /// The calendar-colored text (time, calendar name) on each background.
    static func calendarText(_ c: HexColor, _ u: MeetingUrgency, on surface: MeetingSurface) -> NSColor {
        ns(MeetingPalette.calendarText(c, urgency: u, on: surface))
    }

    /// The recording text: the mock's `#ff5b4f`.
    static let recording = NSColor(hex: 0xff5b4f)
}
