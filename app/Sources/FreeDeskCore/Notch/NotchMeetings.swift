import Foundation

// The notch's meetings (P6): the cards of the meetings page and the
// collapsed bar. Both use the calendar colors of the calendar widget (W1,
// `CalendarAppearance`) for the line, the time text and the calendar name in
// every state; the urgency sets the background (amber at 15 minutes or less,
// red at 5 minutes or less and while live).

// MARK: Colors

extension HexColor {
    /// Relative luminance as WCAG 2 defines it (0 for black, 1 for white).
    public var luminance: Double {
        func channel(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    /// The WCAG 2 contrast ratio between two colors, from 1 to 21.
    public func contrast(with other: HexColor) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This color moved by `t` (0 to 1) toward `other`, in sRGB.
    public func mixed(with other: HexColor, _ t: Double) -> HexColor {
        let k = max(0, min(1, t))
        func part(_ a: UInt8, _ b: UInt8) -> Double { (Double(a) + (Double(b) - Double(a)) * k) / 255 }
        return HexColor(unitRed: part(red, other.red), green: part(green, other.green), blue: part(blue, other.blue))
    }

    /// This color when it has at least `minimum` contrast with `background`;
    /// else the smallest step toward `ink` that has it (so the color keeps
    /// as much of its hue as the contrast allows); else `ink`.
    public func readable(on background: HexColor, toward ink: HexColor, minimum: Double) -> HexColor {
        if contrast(with: background) >= minimum { return self }
        for step in 1...20 {
            let c = mixed(with: ink, Double(step) / 20)
            if c.contrast(with: background) >= minimum { return c }
        }
        return ink
    }
}

/// Where a meeting is drawn: its background differs in the calm state.
public enum MeetingSurface: Sendable {
    /// The collapsed notch bar: black, the color of the camera housing.
    case bar
    /// A card on the meetings page.
    case card
}

/// The colors of the notch's meeting bar and cards. The values are the
/// approved mock's (`--urg`, `--red`, the card `#151517`).
public enum MeetingPalette {
    public static let amber = HexColor(red: 0xe6, green: 0xb7, blue: 0x2e)
    public static let red = HexColor(red: 0xd2, green: 0x4b, blue: 0x3b)
    public static let card = HexColor(red: 0x15, green: 0x15, blue: 0x17)
    public static let bar = HexColor(red: 0, green: 0, blue: 0)
    /// Main text on amber, on red and on the dark calm backgrounds.
    public static let onAmber = HexColor(red: 0x1a, green: 0x14, blue: 0x00)
    public static let onRed = HexColor(red: 0xff, green: 0xff, blue: 0xff)
    public static let onDark = HexColor(red: 0xee, green: 0xee, blue: 0xee)
    /// The minimum contrast of calendar-colored text with its background
    /// (WCAG 2 level for user-interface text and large text).
    public static let minimumTextContrast = 3.0

    public static func background(_ urgency: MeetingUrgency, on surface: MeetingSurface) -> HexColor {
        switch urgency {
        case .calm: return surface == .bar ? bar : card
        case .soon: return amber
        case .now: return red
        }
    }

    public static func ink(_ urgency: MeetingUrgency) -> HexColor {
        switch urgency {
        case .calm: return onDark
        case .soon: return onAmber
        case .now: return onRed
        }
    }

    /// The color of the time text and the calendar name: the calendar's
    /// color, moved toward the state's main text color only as far as
    /// needed to reach `minimumTextContrast` on the state's background (a
    /// yellow calendar on the amber background, for example).
    public static func calendarText(_ calendar: HexColor, urgency: MeetingUrgency, on surface: MeetingSurface) -> HexColor {
        calendar.readable(on: background(urgency, on: surface), toward: ink(urgency), minimum: minimumTextContrast)
    }
}

// MARK: Cards

/// One meeting card on the notch's meetings page.
public struct NotchMeetingCard: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// The calendar's shown name (`CalendarAppearance.name`).
    public var calendarName: String
    /// The calendar's color (`CalendarAppearance.color`).
    public var color: HexColor
    /// "10:00 – 10:30".
    public var span: String
    /// "in 12m", "live", "Mon".
    public var countdown: String
    /// "with Ana Example, Ben Sample +2"; `nil` without invited people.
    public var people: String?
    public var urgency: MeetingUrgency

    public init(id: String, title: String, calendarName: String, color: HexColor, span: String, countdown: String,
                people: String?, urgency: MeetingUrgency) {
        self.id = id
        self.title = title
        self.calendarName = calendarName
        self.color = color
        self.span = span
        self.countdown = countdown
        self.people = people
        self.urgency = urgency
    }

    /// "10:00 – 10:30 · in 12m".
    public var timeLine: String { "\(span) · \(countdown)" }

    /// A red card flashes (5 minutes or less before the start, or live).
    public var flashes: Bool { urgency == .now }
}

public enum NotchMeetings {
    /// The meetings page shows at most this many cards.
    public static let maxCards = 4
    /// Names on a card's people line before "+N".
    public static let maxNames = 3

    /// The next timed meetings that have not ended, in calendar order
    /// (`CalendarSelection.order`), every copy of a meeting in several
    /// calendars included, as the calendar widget shows them.
    public static func cards(events: [CalendarEvent], now: Date, days: CalendarDays,
                             rules: MeetingUrgencyRules = .init(), appearance: CalendarAppearance,
                             limit: Int = maxCards) -> [NotchMeetingCard] {
        events.filter { !$0.isAllDay && $0.end > now }
            .sorted(by: CalendarSelection.order)
            .prefix(max(0, limit))
            .map { e in
                NotchMeetingCard(
                    id: e.id, title: e.displayTitle, calendarName: appearance.name(e.calendar),
                    color: appearance.color(e.calendar),
                    span: CalendarText.span(e, days.calendar, separator: " – "),
                    countdown: CalendarTileModel.when(e, now: now, days: days),
                    people: peopleLine(e.attendees),
                    urgency: rules.urgency(start: e.start, end: e.end, now: now))
            }
    }

    /// "with A, B, C +2": the first `maxNames` invited people (the organizer
    /// first; the operator is already left out by `Invitees`), by name, else
    /// by the part of the address before the "@".
    public static func peopleLine(_ people: [CalendarPerson], maxNames: Int = maxNames) -> String? {
        let names = people.compactMap { p -> String? in
            if let n = p.name?.trimmingCharacters(in: .whitespaces), !n.isEmpty { return n }
            guard let e = p.email, let local = e.split(separator: "@").first, !local.isEmpty else { return nil }
            return String(local)
        }
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(maxNames).joined(separator: ", ")
        let rest = names.count - min(names.count, maxNames)
        return "with " + shown + (rest > 0 ? " +\(rest)" : "")
    }
}

// MARK: Bar

/// What the collapsed notch bar shows. A dictation recording comes first;
/// then the next meeting; then a message.
public struct NotchBarState: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The meetings page is not configured: an empty black bar.
        case empty
        /// "no more meetings", "No calendar access".
        case message
        /// The next meeting: the calendar-color line and the title at the
        /// left, the calendar name and the countdown at the right in the
        /// calendar color.
        case meeting
        /// "● REC pt" and the elapsed time, in red on the black bar.
        case recording
        /// The recording stopped and the dictation command is turning it
        /// into text.
        case transcribing
    }

    public var kind: Kind
    public var left: String
    public var right: String
    /// The background: the meeting's urgency; `.calm` (black) for the other
    /// kinds, so the red recording text stays readable.
    public var urgency: MeetingUrgency
    /// The next meeting's calendar color (only for `.meeting`).
    public var calendarColor: HexColor?
    /// The next meeting's id (only for `.meeting`): an acknowledged meeting
    /// stops the flash.
    public var meetingId: String?

    public init(kind: Kind, left: String, right: String, urgency: MeetingUrgency = .calm,
                calendarColor: HexColor? = nil, meetingId: String? = nil) {
        self.kind = kind
        self.left = left
        self.right = right
        self.urgency = urgency
        self.calendarColor = calendarColor
        self.meetingId = meetingId
    }

    /// The title at the left is cut to this many characters.
    public static let maxTitle = 16
    /// The calendar name at the right is cut to this many characters.
    public static let maxCalendarName = 12
    public static let noMeetings = "no more meetings"

    /// `message` is shown when there is no meeting to show (for example
    /// "No calendar access"); `nil` with `showsMeetings` false gives an
    /// empty bar.
    public static func make(dictation: DictationPhase, next: NotchMeetingCard?, showsMeetings: Bool,
                            message: String?, now: Date) -> NotchBarState {
        switch dictation {
        case .recording(let language, let since):
            return NotchBarState(kind: .recording, left: "● REC \(language.rawValue)", right: elapsed(since: since, now: now))
        case .transcribing(let language, _):
            return NotchBarState(kind: .transcribing, left: "dictation \(language.rawValue)", right: "transcribing…")
        case .idle:
            break
        }
        if let message { return NotchBarState(kind: .message, left: message, right: "") }
        guard showsMeetings else { return NotchBarState(kind: .empty, left: "", right: "") }
        guard let m = next else { return NotchBarState(kind: .message, left: noMeetings, right: "") }
        return NotchBarState(kind: .meeting, left: cut(m.title, maxTitle),
                             right: "\(cut(m.calendarName, maxCalendarName)) · \(m.countdown)",
                             urgency: m.urgency, calendarColor: m.color, meetingId: m.id)
    }

    /// Recording time as "00:12" (minutes and seconds), "1:02:03" from one
    /// hour.
    public static func elapsed(since: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(since)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static func cut(_ s: String, _ max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max - 1)) + "…"
    }

    /// The bar flashes while its meeting is red and not acknowledged.
    public func flashes(acknowledged: Set<String>) -> Bool {
        guard kind == .meeting, urgency == .now, let id = meetingId else { return false }
        return !acknowledged.contains(id)
    }
}
