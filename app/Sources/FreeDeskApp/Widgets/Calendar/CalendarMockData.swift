import Foundation
import FreeDeskCore

/// Synthetic calendar data for `FREEDESK_MOCK=1`, placed around the real
/// time so the tile and the panel show each urgency state.
///
/// `FREEDESK_MOCK_CALENDAR` sets the time of the next meeting:
/// - `12m` (default): it starts in 12 minutes (amber);
/// - `3m`: in 3 minutes (red, flashing);
/// - `live`: it started 5 minutes ago (red, flashing, "live");
/// - `later`: in 2 hours (calm);
/// - `steps`: `later` first; each SIGUSR1 moves to the next state
///   (`Scenario.steps`, `CalendarService.useMockFromEnvironment`).
///
/// `FREEDESK_MOCK_LONG_TEXT=1` adds a meeting at the same time as the next
/// one, with a long title in a calendar with a long name.
///
/// SYNTHETIC ONLY. This repo is public: invented titles, people and
/// example.com addresses.
struct CalendarMockData {
    let events: [CalendarEvent]
    let colors: CalendarColors
    /// The calendars' own colors (used for calendars the colors file does
    /// not name).
    let ownColors: [String: HexColor]
    /// Synthetic `widgets.calendar.calendars` entries: two holiday calendars
    /// shown under one name.
    let overrides: [CalendarOverride]

    enum Scenario: String {
        case twelveMinutes = "12m", threeMinutes = "3m", live, later

        /// The order of `FREEDESK_MOCK_CALENDAR=steps`: calm, amber, red, live.
        static let steps: [Scenario] = [.later, .twelveMinutes, .threeMinutes, .live]

        var nextStartOffset: TimeInterval {
            switch self {
            case .twelveMinutes: return 12 * 60
            case .threeMinutes: return 3 * 60
            case .live: return -5 * 60
            case .later: return 2 * 3600
            }
        }
    }

    /// The calendar of the `FREEDESK_MOCK_LONG_TEXT` meeting.
    static let longCalendar = "Product and research calendar"

    static func make(now: Date, scenario: Scenario, days: CalendarDays,
                     longText: Bool = ProcessInfo.processInfo.environment["FREEDESK_MOCK_LONG_TEXT"] == "1")
        -> CalendarMockData {
        let colorsText = ##"{ "Work": "#78aaff", "team@example.com": "#f4be52", "Personal": "#73e9ac" }"##
        let colors = CalendarColors.parse(Data(colorsText.utf8)).colors
        // The mock calendars (`ownColors` keys are the calendars macOS
        // reports); the long-named one only with `FREEDESK_MOCK_LONG_TEXT`.
        var own: [String: HexColor] = ["Work": HexColor(hex: "#1badf8")!, "team@example.com": HexColor(hex: "#ff9500")!,
                                       "Personal": HexColor(hex: "#34c759")!, "Holidays": HexColor(hex: "#cc73e1")!,
                                       "Side project": HexColor(hex: "#ff6b8b")!, "Holidays B": HexColor(hex: "#cc73e1")!]
        if longText { own[longCalendar] = HexColor(hex: "#ff7417")! }
        let overrides = [CalendarOverride(title: "team@example.com", name: "Team"),
                         CalendarOverride(title: "Holidays", color: "#6c6a63"),
                         CalendarOverride(title: "Holidays B", name: "Holidays")]

        let today = days.startOfDay(now)
        var events: [CalendarEvent] = []
        var n = 0
        func person(_ name: String, _ user: String, _ reply: InvitationReply?) -> CalendarPerson {
            CalendarPerson(name: name, email: "\(user)@example.com", reply: reply)
        }
        let team = [person("Ana Example", "ana", .accepted), person("Ben Sample", "ben", .tentative),
                    person("Chloe Test", "chloe", .pending), person("Dev Placeholder", "dev", .accepted)]
        func add(_ day: Int, _ h: Int, _ m: Int, _ minutes: Int, _ title: String, _ cal: String,
                 link: String? = nil, people: [CalendarPerson] = [], reply: InvitationReply? = nil,
                 location: String? = nil) {
            let start = days.addDays(today, day).addingTimeInterval(Double(h * 3600 + m * 60))
            add(start, minutes, title, cal, link: link, people: people, reply: reply, location: location)
        }
        func add(_ start: Date, _ minutes: Int, _ title: String, _ cal: String, link: String? = nil,
                 people: [CalendarPerson] = [], reply: InvitationReply? = nil, location: String? = nil) {
            n += 1
            events.append(CalendarEvent(id: "mock-\(n)", title: title, start: start,
                                        end: start.addingTimeInterval(Double(minutes) * 60), calendar: cal,
                                        location: location, joinLink: link.flatMap(URL.init(string:)),
                                        attendees: people, ownReply: reply, organizerName: people.first?.name))
        }
        func allDay(_ day: Int, _ title: String, _ cal: String) {
            n += 1
            let s = days.addDays(today, day)
            events.append(CalendarEvent(id: "mock-\(n)", title: title, start: s, end: days.addDays(s, 1),
                                        isAllDay: true, calendar: cal))
        }

        // Today: a past meeting, the next meeting at the scenario's time, a
        // copy of one meeting in two calendars, overlapping meetings.
        let next = now.addingTimeInterval(scenario.nextStartOffset)
        let minute = Double(Int(next.timeIntervalSince1970) / 60 * 60)
        let nextStart = Date(timeIntervalSince1970: minute)
        add(nextStart.addingTimeInterval(-3 * 3600), 30, "Morning planning", "Work",
            link: "https://meet.google.com/abc-defg-hij", people: team)
        add(nextStart, 30, "Design review", "Work", link: "https://meet.google.com/xyz-abcd-efg",
            people: team, location: "Room 4")
        add(nextStart.addingTimeInterval(90 * 60), 60, "Roadmap sync", "team@example.com",
            link: "https://example.zoom.us/j/123456789", people: Array(team.prefix(3)), reply: .pending)
        add(nextStart.addingTimeInterval(90 * 60), 60, "Roadmap sync", "Work",
            link: "https://example.zoom.us/j/123456789", people: Array(team.prefix(3)))
        add(nextStart.addingTimeInterval(120 * 60), 30, "1:1 with Ana", "Work", people: [team[0]])
        add(nextStart.addingTimeInterval(4 * 3600), 15, "Dentist call", "Personal")
        allDay(0, "Office closed afternoon", "Holidays")
        // `FREEDESK_MOCK_LONG_TEXT=1`: a second meeting at the next start,
        // with a long title in a calendar with a long name, to check the
        // text fit (no text cut with "…").
        if longText {
            add(nextStart, 30, "Quarterly planning review with the product design and research teams",
                Self.longCalendar, people: team)
        }

        // The rest of the week and the next weeks.
        add(-3, 10, 0, 60, "Sprint retro", "team@example.com", link: "https://example.zoom.us/j/555", people: team)
        add(-2, 14, 0, 30, "Interview loop", "Work", people: Array(team.suffix(2)))
        add(-1, 9, 30, 45, "Architecture talk", "Work", link: "https://meet.google.com/aaa-bbbb-ccc", people: team)
        add(-1, 18, 0, 90, "Climbing gym", "Personal")
        add(1, 11, 0, 60, "Customer demo", "Work", link: "https://teams.microsoft.com/l/meetup-join/19%3aexample",
            people: team, reply: .pending)
        add(1, 15, 30, 30, "Hiring sync", "team@example.com", people: Array(team.prefix(2)))
        add(2, 9, 0, 120, "Workshop", "Side project", location: "Library")
        add(3, 13, 0, 60, "Lunch with Ben", "Personal")
        add(5, 10, 0, 30, "Weekly planning", "Work", link: "https://meet.google.com/abc-defg-hij", people: team)
        add(6, 16, 0, 60, "Book club", "Personal", location: "Cafe")
        add(8, 10, 0, 30, "Quarterly review", "team@example.com", link: "https://example.zoom.us/j/777", people: team)
        add(12, 9, 0, 60, "Offsite prep", "Work", people: team)
        allDay(9, "Public holiday", "Holidays")
        allDay(9, "Public holiday", "Holidays B")
        add(-9, 10, 0, 60, "Board update", "Work", people: team)
        add(15, 14, 0, 45, "Release planning", "Work", people: team)

        return CalendarMockData(events: events, colors: colors, ownColors: own, overrides: overrides)
    }
}
