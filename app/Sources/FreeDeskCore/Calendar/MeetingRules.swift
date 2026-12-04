import Foundation

/// The rules for the address that joins a call. They are the same rules as
/// the operator's Home calendar reader: an address counts only when it opens
/// the call itself, not a help page or a dial-in page of the same service.
public enum JoinLinks {
    /// True when `url` joins a call on a known video service.
    public static func joins(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        let path = url.path.lowercased()
        func on(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        func starts(_ prefixes: String...) -> Bool { prefixes.contains { path.hasPrefix($0) } }

        if on("meet.google.com") { return path.count > 1 && !starts("/tel") }
        if on("zoom.us") || on("zoomgov.com") || on("zoom.com") { return starts("/j/", "/my/", "/w/", "/s/", "/wc/") }
        if on("teams.microsoft.com") || on("teams.live.com") { return starts("/l/meetup-join", "/meet/") }
        if on("webex.com") { return starts("/meet/", "/join/", "/wbxmjs/") || path.contains("/j.php") }
        if on("app.slack.com") { return starts("/huddle/") && path.count > 1 }
        return (on("whereby.com") || on("meet.jit.si")) && path.count > 1
    }

    /// Mail and calendar services wrap addresses in a redirect (Google's
    /// `/url?q=`, Outlook safe links `?url=`); this returns the target.
    public static func unwrapped(_ url: URL) -> URL {
        let host = url.host?.lowercased() ?? ""
        let key: String?
        if host == "www.google.com" && url.path == "/url" { key = "q" }
        else if host.hasSuffix("safelinks.protection.outlook.com") { key = "url" }
        else { key = nil }
        guard let key,
              let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == key })?.value,
              let inner = URL(string: target) else { return url }
        return inner
    }

    /// The first joining address: the event's own URL first, then the
    /// addresses found in the location and the notes, in that order.
    public static func find(eventURL: URL?, texts: [String?]) -> URL? {
        var found: [URL] = eventURL.map { [$0] } ?? []
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for case let text? in texts {
                // Calendar invitations often carry HTML-escaped ampersands.
                let t = text.replacingOccurrences(of: "&amp;", with: "&")
                for match in detector.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
                    if let url = match.url { found.append(url) }
                }
            }
        }
        return found.lazy.map(unwrapped).first(where: joins)
    }
}

/// What the calendar reader knows about one participant, independent of
/// EventKit (so the rules can be tested).
public struct ParticipantRecord: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case person, room, resource, group, unknown }

    public var name: String?
    /// The participant's address, usually `mailto:…`.
    public var url: URL?
    public var isCurrentUser: Bool
    public var kind: Kind
    public var reply: InvitationReply?

    public init(name: String?, url: URL?, isCurrentUser: Bool = false, kind: Kind = .person,
                reply: InvitationReply? = nil) {
        self.name = name
        self.url = url
        self.isCurrentUser = isCurrentUser
        self.kind = kind
        self.reply = reply
    }

    /// The address without `mailto:`; `nil` for other kinds of address.
    var email: String? {
        guard let url, url.scheme?.lowercased() == "mailto" else { return nil }
        let text = url.absoluteString.dropFirst("mailto:".count)
        let decoded = String(text).removingPercentEncoding ?? String(text)
        return decoded.isEmpty ? nil : decoded
    }
}

/// The rules for the invited people of a meeting, the same as the
/// operator's Home calendar reader.
public enum Invitees {
    /// The organizer first (an organizer is often missing from the attendee
    /// list), then the attendees ordered by address, because EventKit returns
    /// them in a different order on each read. Left out: the operator, rooms
    /// and resources, the calendar's own account (an address equal to the
    /// calendar title) and repeated people.
    public static func list(organizer: ParticipantRecord?, attendees: [ParticipantRecord],
                            calendarTitle: String) -> [CalendarPerson] {
        let own = calendarTitle.lowercased()
        let others = attendees.sorted { ($0.url?.absoluteString ?? "") < ($1.url?.absoluteString ?? "") }
        var seen = Set<String>()
        var people: [CalendarPerson] = []
        for p in (organizer.map { [$0] } ?? []) + others {
            guard !p.isCurrentUser, p.kind != .room, p.kind != .resource else { continue }
            let email = p.email
            var name = p.name?.trimmingCharacters(in: .whitespaces)
            if let n = name, n.isEmpty || n.lowercased() == email?.lowercased() { name = nil }
            guard let key = (email ?? name)?.lowercased(), key != own, seen.insert(key).inserted else { continue }
            people.append(CalendarPerson(name: name, email: email, reply: p.reply))
        }
        return people
    }

    /// The operator's own answer to an event someone else organized; `nil`
    /// when he organized it or was not invited.
    public static func ownReply(organizer: ParticipantRecord?, attendees: [ParticipantRecord]) -> InvitationReply? {
        if organizer?.isCurrentUser == true { return nil }
        return attendees.first(where: \.isCurrentUser)?.reply
    }
}

/// Which events are meetings for FreeDesk. Same rules as the Home calendar
/// reader: canceled events, birthday calendars and invitations the operator
/// declined are left out.
public enum MeetingFilter {
    /// `currentUserDeclined` is the answer of the operator's own attendee
    /// entry, read directly (also when he is the organizer), as the Home
    /// reader does.
    public static func keeps(isCanceled: Bool, isBirthdayCalendar: Bool, currentUserDeclined: Bool) -> Bool {
        !isCanceled && !isBirthdayCalendar && !currentUserDeclined
    }

    /// True when the operator's first own attendee entry declined.
    public static func currentUserDeclined(_ attendees: [ParticipantRecord]) -> Bool {
        attendees.first(where: \.isCurrentUser)?.reply == .declined
    }
}
