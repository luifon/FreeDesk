import Foundation

/// The answer a person gave to a meeting invitation. FreeDesk only shows it;
/// it never sends an answer (answering was removed from the design on
/// 2026-12-03, because EventKit cannot change a whole series on Google
/// calendars that macOS reads through CalDAV).
public enum InvitationReply: String, Equatable, Sendable {
    case pending, accepted, declined, tentative

    /// The text the panel shows for the reply.
    public var label: String {
        switch self {
        case .pending: return "not answered"
        case .accepted: return "accepted"
        case .declined: return "declined"
        case .tentative: return "maybe"
        }
    }
}

/// A person invited to a meeting (the organizer or an attendee).
public struct CalendarPerson: Equatable, Sendable {
    public var name: String?
    public var email: String?
    public var reply: InvitationReply?

    public init(name: String? = nil, email: String? = nil, reply: InvitationReply? = nil) {
        self.name = name
        self.email = email
        self.reply = reply
    }

    /// The name, else the address.
    public var displayName: String { name ?? email ?? "" }
}

/// One occurrence of a calendar event, as the calendar widget and the notch
/// show it. A meeting that is in several calendars gives one value per
/// calendar: every copy is shown.
public struct CalendarEvent: Equatable, Sendable, Identifiable {
    /// Unique per occurrence and per calendar copy.
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// The title of the calendar the event is in.
    public var calendar: String
    public var location: String?
    /// The address that joins the call (`JoinLinks`).
    public var joinLink: URL?
    /// The organizer first, then the invited people (`Invitees`).
    public var attendees: [CalendarPerson]
    /// The operator's own answer; `nil` when he was not invited by someone
    /// else.
    public var ownReply: InvitationReply?
    /// The organizer's name as the calendar gives it (also when the operator
    /// organized the meeting); the notch's meeting cards show it.
    public var organizerName: String?

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool = false, calendar: String,
                location: String? = nil, joinLink: URL? = nil, attendees: [CalendarPerson] = [],
                ownReply: InvitationReply? = nil, organizerName: String? = nil) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendar = calendar
        self.location = location
        self.joinLink = joinLink
        self.attendees = attendees
        self.ownReply = ownReply
        self.organizerName = organizerName
    }

    /// The title without spaces at the ends; "Untitled" when it is empty.
    public var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Untitled" : t
    }

    /// True when the event takes part of the day that starts at `dayStart`
    /// and ends at `dayEnd`.
    public func overlaps(dayStart: Date, dayEnd: Date) -> Bool {
        start < dayEnd && end > dayStart
    }
}
