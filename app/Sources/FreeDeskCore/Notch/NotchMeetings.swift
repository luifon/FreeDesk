import Foundation

// The notch's meetings (P6): the cards of the meetings page and the
// collapsed bar. Both use the calendar colors of the calendar widget (W1,
// `CalendarAppearance`) for the line, the time text and the calendar name in
// every state (on amber and red the name is inside a near-black label); the
// urgency sets the background (amber at 15 minutes or less, red at 5 minutes
// or less and while live).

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
        readable(on: [background], toward: ink, minimum: minimum)
    }

    /// The same for several backgrounds (the steps of a flash): the result
    /// has `minimum` contrast with each of them.
    public func readable(on backgrounds: [HexColor], toward ink: HexColor, minimum: Double) -> HexColor {
        func ok(_ c: HexColor) -> Bool { backgrounds.allSatisfy { c.contrast(with: $0) >= minimum } }
        if ok(self) { return self }
        for step in 1...40 {
            let c = mixed(with: ink, Double(step) / 40)
            if ok(c) { return c }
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

/// The text colors of one meeting on one surface.
public struct MeetingTextColors: Equatable, Sendable {
    /// The title.
    public var title: HexColor
    /// The time and the countdown: the calendar's color, made readable.
    public var calendar: HexColor
    /// The calendar name: in the calm state the same color as `calendar`;
    /// on amber and red the calendar's own color inside a label filled with
    /// `calendarNameLabel`, made readable on that fill
    /// (`CalendarNameLabel.textColor`).
    public var calendarName: HexColor
    /// The fill of the label around the calendar name; `nil` when the name
    /// is plain text (the calm state).
    public var calendarNameLabel: HexColor?
    /// The invited people.
    public var people: HexColor
}

// MARK: The calendar name label

/// The calendar name on an amber or red fill (both steps of the red flash)
/// is drawn inside a small near-black label, in the calendar's own color
/// (a calendar color below 4.5:1 on the label is lightened as far as needed).
/// Without the label the name would need a color moved toward the dark text
/// of amber or red, and the operator could not tell the calendars apart.
/// In the calm state the name is plain text in the calendar color. The
/// calendar's 3-point line is the same in every state.
public enum CalendarNameLabel {
    /// The label fill.
    public static let fill = HexColor(red: 0x11, green: 0x11, blue: 0x11)
    /// Corner radius and padding around the text, in points. The text in
    /// the label is semibold.
    public static let cornerRadius: CGFloat = 4
    public static let paddingX: CGFloat = 7
    public static let paddingY: CGFloat = 2

    /// Whether the calendar name of a meeting in this urgency is drawn in
    /// the label: on amber and on red.
    public static func shown(_ urgency: MeetingUrgency) -> Bool { urgency != .calm }

    /// The same for the calendar widget's states: amber (`.soon`) and red
    /// (`.now`).
    public static func shown(_ state: EventTimeState) -> Bool { state == .soon || state == .now }

    /// The light text color that a calendar color too dark for the label is
    /// moved toward (the main text color on the dark backgrounds).
    public static let lightInk = MeetingPalette.onDark

    /// The text color inside the label: the calendar's color, unchanged when
    /// it has at least `MeetingPalette.minimumTextContrast` (4.5:1) on the
    /// fill; else moved toward `lightInk` only as far as needed (a
    /// near-black calendar becomes a grey that keeps its hue).
    public static func textColor(calendar: HexColor) -> HexColor {
        calendar.readable(on: fill, toward: lightInk, minimum: MeetingPalette.minimumTextContrast)
    }
}

/// The colors of the notch's meeting bar and cards. The fills are the
/// approved mock's (`--urg`, `--red`, the card `#151517`); a red meeting
/// flashes between the red fill and the same fill made 1.45 times brighter
/// (the mock's `filter: brightness(1.45)`).
///
/// Every text color has a contrast of at least `minimumTextContrast` with
/// every fill its state shows (both flash steps for red). On red the text is
/// dark: white text has only 4.2:1 on the red fill and 2.8:1 on its bright
/// step, while black has 4.8:1 and 7.6:1. So on red every text, the
/// calendar text included, is nearly black (a calendar color reaches 4.5:1
/// on red only when it is almost black); the calendar's hue stays in the
/// 3-point line, which keeps the calendar's own color in every state, and in
/// the calendar name, which on amber and red is drawn in its own color inside
/// a near-black label (`CalendarNameLabel`).
public enum MeetingPalette {
    public static let amber = HexColor(red: 0xe6, green: 0xb7, blue: 0x2e)
    public static let red = HexColor(red: 0xd2, green: 0x4b, blue: 0x3b)
    public static let card = HexColor(red: 0x15, green: 0x15, blue: 0x17)
    public static let bar = HexColor(red: 0, green: 0, blue: 0)
    /// Main text on amber, on red and on the dark calm backgrounds.
    public static let onAmber = HexColor(red: 0x1a, green: 0x14, blue: 0x00)
    public static let onRed = HexColor(red: 0x0d, green: 0x02, blue: 0x00)
    public static let onDark = HexColor(red: 0xee, green: 0xee, blue: 0xee)
    /// Secondary text (the people line) before the contrast rule.
    public static let peopleOnDark = HexColor(red: 0x8c, green: 0x8c, blue: 0x8c)
    public static let peopleOnAmber = HexColor(red: 0x3a, green: 0x2f, blue: 0x00)
    public static let peopleOnRed = HexColor(red: 0x3d, green: 0x0e, blue: 0x08)
    /// The flash step: each part multiplied by this factor.
    public static let flashBrightness = 1.45
    /// The minimum contrast of every meeting text with its backgrounds (WCAG
    /// 2 level AA for normal-size text; the notch text is 10 to 12.5 points).
    public static let minimumTextContrast = 4.5

    public static func background(_ urgency: MeetingUrgency, on surface: MeetingSurface) -> HexColor {
        switch urgency {
        case .calm: return surface == .bar ? bar : card
        case .soon: return amber
        case .now: return red
        }
    }

    /// The bright flash step of `fill`.
    public static func flashed(_ fill: HexColor) -> HexColor {
        func part(_ v: UInt8) -> Double { min(1, Double(v) / 255 * flashBrightness) }
        return HexColor(unitRed: part(fill.red), green: part(fill.green), blue: part(fill.blue))
    }

    /// Every fill the state shows: red has both flash steps.
    public static func backgrounds(_ urgency: MeetingUrgency, on surface: MeetingSurface) -> [HexColor] {
        let base = background(urgency, on: surface)
        return urgency == .now ? [base, flashed(base)] : [base]
    }

    public static func ink(_ urgency: MeetingUrgency) -> HexColor {
        switch urgency {
        case .calm: return onDark
        case .soon: return onAmber
        case .now: return onRed
        }
    }

    private static func people(_ urgency: MeetingUrgency) -> HexColor {
        switch urgency {
        case .calm: return peopleOnDark
        case .soon: return peopleOnAmber
        case .now: return peopleOnRed
        }
    }

    /// The text colors for a meeting of `calendar` color. The time color
    /// and the people color are moved toward the state's main text color
    /// only as far as needed to reach `minimumTextContrast` on every fill
    /// of the state, so the calendar's hue stays where the contrast allows.
    public static func text(calendar: HexColor, urgency: MeetingUrgency, on surface: MeetingSurface) -> MeetingTextColors {
        let fills = backgrounds(urgency, on: surface)
        let ink = ink(urgency)
        let readableCalendar = calendar.readable(on: fills, toward: ink, minimum: minimumTextContrast)
        let labelled = CalendarNameLabel.shown(urgency)
        return MeetingTextColors(
            title: ink.readable(on: fills, toward: ink == onDark ? HexColor(red: 255, green: 255, blue: 255) : bar,
                                minimum: minimumTextContrast),
            calendar: readableCalendar,
            calendarName: labelled ? CalendarNameLabel.textColor(calendar: calendar) : readableCalendar,
            calendarNameLabel: labelled ? CalendarNameLabel.fill : nil,
            people: people(urgency).readable(on: fills, toward: ink, minimum: minimumTextContrast))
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
    /// The end of the occurrence: an acknowledgement is kept until then.
    public var end: Date

    public init(id: String, title: String, calendarName: String, color: HexColor, span: String, countdown: String,
                people: String?, urgency: MeetingUrgency, end: Date = .distantFuture) {
        self.id = id
        self.title = title
        self.calendarName = calendarName
        self.color = color
        self.span = span
        self.countdown = countdown
        self.people = people
        self.urgency = urgency
        self.end = end
    }

    /// "10:00 – 10:30 · in 12m".
    public var timeLine: String { "\(span) · \(countdown)" }

    /// A red card flashes (5 minutes or less before the start, or live)
    /// until it is acknowledged (`MeetingAcknowledgements`).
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
                    urgency: rules.urgency(start: e.start, end: e.end, now: now), end: e.end)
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

    /// For a meeting: the calendar name and the rest of the right side (the
    /// countdown). The bar draws `right` whole when it fits, else
    /// `rightRest` alone; no text is cut with "…" (`TileTextFit`).
    public var rightName: String?
    public var rightRest: String?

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
        var s = NotchBarState(kind: .meeting, left: m.title, right: "\(m.calendarName) · \(m.countdown)",
                              urgency: m.urgency, calendarColor: m.color, meetingId: m.id)
        s.rightName = m.calendarName
        s.rightRest = m.countdown
        return s
    }

    /// Recording time as "00:12" (minutes and seconds), "1:02:03" from one
    /// hour.
    public static func elapsed(since: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(since)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// The bar flashes while its meeting is red and not acknowledged.
    public func flashes(_ acknowledged: MeetingAcknowledgements) -> Bool {
        guard kind == .meeting, urgency == .now, let id = meetingId else { return false }
        return !acknowledged.contains(id)
    }
}

// MARK: Acknowledgements and the flash

/// When the 2-per-second flash timer runs: only while a flash is on the
/// screen. The bar is always on the screen; the cards only while the panel
/// is open on the meetings page, and only the first `NotchMeetings.maxCards`
/// are drawn.
public enum NotchFlash {
    public static func needsTimer(bar: NotchBarState, cards: [NotchMeetingCard], acknowledged: MeetingAcknowledgements,
                                  expanded: Bool, meetingsPageShown: Bool) -> Bool {
        if bar.flashes(acknowledged) { return true }
        guard expanded && meetingsPageShown else { return false }
        return cards.prefix(NotchMeetings.maxCards).contains { acknowledged.flashes($0) }
    }
}
