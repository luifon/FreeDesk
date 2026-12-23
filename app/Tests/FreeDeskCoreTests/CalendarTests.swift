import Foundation
import Testing
@testable import FreeDeskCore

// Synthetic data only: invented titles, example.com addresses.

private let zone = TimeZone(identifier: "America/Sao_Paulo")!
private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = zone
    return c
}()
private let days = CalendarDays(calendar: cal)

/// A local time on a day in December 2026 (Friday 4 December is "today").
private func at(_ day: Int, _ h: Int, _ m: Int = 0, month: Int = 12) -> Date {
    cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: m))!
}

private func ev(_ id: String, _ start: Date, minutes: Int, cal c: String = "Work", allDay: Bool = false,
                title: String? = nil) -> CalendarEvent {
    CalendarEvent(id: id, title: title ?? id, start: start, end: start.addingTimeInterval(Double(minutes) * 60),
                  isAllDay: allDay, calendar: c)
}

@Suite struct JoinLinkTests {
    @Test func knownServicesJoin() {
        for s in ["https://meet.google.com/abc-defg-hij", "https://example.zoom.us/j/123456",
                  "https://teams.microsoft.com/l/meetup-join/19%3a", "https://example.webex.com/meet/someone",
                  "https://whereby.com/room", "https://meet.jit.si/SomeRoom", "https://app.slack.com/huddle/T1/C1"] {
            #expect(JoinLinks.joins(URL(string: s)!), "\(s)")
        }
    }

    @Test func helpAndDialInPagesDoNotJoin() {
        for s in ["https://meet.google.com/", "https://meet.google.com/tel/abc", "https://zoom.us/support",
                  "https://teams.microsoft.com/download", "https://example.com/j/123", "ftp://meet.google.com/abc",
                  "https://app.slack.com/client/T1"] {
            #expect(!JoinLinks.joins(URL(string: s)!), "\(s)")
        }
    }

    @Test func redirectsAreUnwrapped() {
        let google = URL(string: "https://www.google.com/url?q=https://meet.google.com/abc-defg-hij&sa=D")!
        #expect(JoinLinks.unwrapped(google).absoluteString == "https://meet.google.com/abc-defg-hij")
        let outlook = URL(string: "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.zoom.us%2Fj%2F42&data=x")!
        #expect(JoinLinks.unwrapped(outlook).absoluteString == "https://example.zoom.us/j/42")
    }

    @Test func eventURLComesFirstThenLocationThenNotes() {
        let found = JoinLinks.find(eventURL: URL(string: "https://example.com/agenda"),
                                   texts: ["Room 4, https://meet.google.com/aaa-bbbb-ccc",
                                           "Notes: https://example.zoom.us/j/1"])
        #expect(found?.absoluteString == "https://meet.google.com/aaa-bbbb-ccc")
        let escaped = JoinLinks.find(eventURL: nil, texts: [nil, "Join https://example.zoom.us/j/9?pwd=a&amp;b=c"])
        #expect(escaped?.absoluteString == "https://example.zoom.us/j/9?pwd=a&b=c")
        #expect(JoinLinks.find(eventURL: nil, texts: ["no address here"]) == nil)
    }
}

@Suite struct InviteeTests {
    private func p(_ name: String?, _ mail: String?, me: Bool = false, kind: ParticipantRecord.Kind = .person,
                   reply: InvitationReply? = nil) -> ParticipantRecord {
        ParticipantRecord(name: name, url: mail.map { URL(string: "mailto:\($0)")! }, isCurrentUser: me, kind: kind, reply: reply)
    }

    @Test func organizerFirstThenAttendeesByAddress() {
        let list = Invitees.list(organizer: p("Olivia Organizer", "olivia@example.com"),
                                 attendees: [p("Zed", "zed@example.com", reply: .accepted),
                                             p(nil, "amy@example.com", reply: .pending),
                                             p("Olivia Organizer", "olivia@example.com")],
                                 calendarTitle: "Work")
        #expect(list.map(\.displayName) == ["Olivia Organizer", "amy@example.com", "Zed"])
        #expect(list[1].reply == .pending)
        #expect(list[1].name == nil)
    }

    @Test func operatorRoomsResourcesAndOwnCalendarAreLeftOut() {
        let list = Invitees.list(organizer: nil,
                                 attendees: [p("Me", "me@example.com", me: true),
                                             p("Room 4", "room4@example.com", kind: .room),
                                             p("Projector", "projector@example.com", kind: .resource),
                                             p(nil, "team@example.com"),
                                             p("Bea", "bea@example.com")],
                                 calendarTitle: "team@example.com")
        #expect(list.map(\.displayName) == ["Bea"])
    }

    @Test func nameEqualToAddressIsDropped() {
        let list = Invitees.list(organizer: nil, attendees: [p("bea@example.com", "BEA@example.com")], calendarTitle: "Work")
        #expect(list.first?.name == nil)
        #expect(list.first?.email == "BEA@example.com")
    }

    @Test func ownReplyOnlyOnOthersEvents() {
        let me = p("Me", "me@example.com", me: true, reply: .pending)
        #expect(Invitees.ownReply(organizer: p("O", "o@example.com"), attendees: [me]) == .pending)
        #expect(Invitees.ownReply(organizer: p("Me", "me@example.com", me: true), attendees: [me]) == nil)
        #expect(Invitees.ownReply(organizer: nil, attendees: []) == nil)
    }

    @Test func declinedCanceledAndBirthdaysAreNotMeetings() {
        #expect(MeetingFilter.keeps(isCanceled: false, isBirthdayCalendar: false, currentUserDeclined: false))
        #expect(!MeetingFilter.keeps(isCanceled: true, isBirthdayCalendar: false, currentUserDeclined: false))
        #expect(!MeetingFilter.keeps(isCanceled: false, isBirthdayCalendar: true, currentUserDeclined: false))
        #expect(!MeetingFilter.keeps(isCanceled: false, isBirthdayCalendar: false, currentUserDeclined: true))
    }

    @Test func declineIsReadFromTheOwnAttendeeEntryEvenAsOrganizer() {
        let me = p("Me", "me@example.com", me: true, reply: .declined)
        // As organizer the operator has no "own reply" to show, but a
        // declined own attendee entry still removes the event (Home's rule).
        #expect(Invitees.ownReply(organizer: p("Me", "me@example.com", me: true), attendees: [me]) == nil)
        #expect(MeetingFilter.currentUserDeclined([p("A", "a@example.com"), me]))
        #expect(!MeetingFilter.currentUserDeclined([p("A", "a@example.com", reply: .declined)]))
    }
}

@Suite struct CalendarColorsTests {
    @Test func readsColorsInFileOrder() {
        let text = ##"{ "Work": "#4d9fff", "Home": "73e9ac", "Short": "#fa0", "Bad": "blue", "Num": 3 }"##
        let (colors, problems) = CalendarColors.parse(Data(text.utf8))
        #expect(colors.entries.map(\.title) == ["Work", "Home", "Short"])
        #expect(colors.color(for: "Short")?.hex == "#ffaa00")
        #expect(colors.color(for: "Home") == HexColor(red: 0x73, green: 0xe9, blue: 0xac))
        #expect(problems.count == 2)
        // Messages name entries by position, never by the title (titles can
        // be account addresses and the messages go to the log).
        #expect(problems.allSatisfy { !$0.contains("Bad") && !$0.contains("Num") })
        #expect(problems.first?.hasPrefix("entry 4:") == true)
    }

    @Test func rejectsWrongFiles() {
        #expect(CalendarColors.parse(Data("[1,2]".utf8)).colors.entries.isEmpty)
        #expect(CalendarColors.parse(Data("{".utf8)).problems.count == 1)
        let big = Data(repeating: 0x20, count: CalendarColors.maxFileBytes + 1)
        #expect(CalendarColors.parse(big).problems.first?.contains("larger") == true)
    }

    @Test func appearanceOrderOfColorAndName() {
        let (file, _) = CalendarColors.parse(Data(##"{ "work@example.com": "#111111", "home@example.com": "#333333" }"##.utf8))
        let a = CalendarAppearance(file: file,
                                   overrides: [CalendarOverride(title: "work@example.com", name: "Work", color: "#222222"),
                                               CalendarOverride(title: "home@example.com", name: "Home")],
                                   own: ["Alpha": HexColor(hex: "#abcdef")!])
        #expect(a.color("work@example.com").hex == "#222222")     // the configuration wins
        #expect(a.color("home@example.com").hex == "#333333")     // then the colors file
        #expect(a.color("Alpha").hex == "#abcdef")                // then the calendar's own color
        #expect(a.color("Other") == .fallback)
        #expect(a.name("work@example.com") == "Work")
        #expect(a.name("Alpha") == "Alpha")
    }

    @Test func legendGroupsCalendarsWithTheSameName() {
        let (file, _) = CalendarColors.parse(Data(##"{ "work@example.com": "#111111", "gone@example.com": "#999999" }"##.utf8))
        let a = CalendarAppearance(file: file,
                                   overrides: [CalendarOverride(title: "Holidays A", name: "Holidays", color: "#6c6a63"),
                                               CalendarOverride(title: "Holidays B", name: "Holidays")],
                                   own: [:])
        let legend = a.legend(present: ["side", "Holidays B", "work@example.com", "Holidays A", "Beta"])
        #expect(legend.map(\.name) == ["Holidays", "work@example.com", "Beta", "side"])
        #expect(legend[0].titles == ["Holidays A", "Holidays B"])
        #expect(legend[0].color.hex == "#6c6a63")
        var hidden: Set<String> = ["Holidays A"]
        #expect(!legend[0].isHidden(hidden))
        hidden = legend[0].toggled(hidden)
        #expect(hidden == ["Holidays A", "Holidays B"] && legend[0].isHidden(hidden))
        #expect(legend[0].toggled(hidden).isEmpty)
    }
}

@Suite struct CalendarConfigTests {
    @Test func calendarsKeyReadsWritesAndValidates() throws {
        let text = try exampleText()
        var (value, _) = try JSONParser.parse(text)
        var cal = JSONObject()
        cal["calendars"] = .object(JSONObject([
            ("team@example.com", .object(JSONObject([("name", .string("Team")), ("color", .string("#f4be52"))]))),
            ("Holidays", .object(JSONObject([("color", .string("#6c6a63"))]))),
        ]))
        value["widgets"]?["calendar"] = .object(cal)
        let c = try #require(load(JSONPrinter.print(value)).document)
        #expect(c.widgets.calendar.calendars == [CalendarOverride(title: "team@example.com", name: "Team", color: "#f4be52"),
                                                 CalendarOverride(title: "Holidays", color: "#6c6a63")])
        let again = try #require(load(c.fileText()).document)
        #expect(again == c)
    }

    @Test func hiddenReadsWritesAndRoundTrips() throws {
        var (value, _) = try JSONParser.parse(try exampleText())
        value["widgets"]?["calendar"] = .object(JSONObject([("calendars", .object(JSONObject([
            ("Side project", .object(JSONObject([("hidden", .bool(true))]))),
            ("team@example.com", .object(JSONObject([("name", .string("Team")), ("hidden", .bool(true))]))),
            ("Work", .object(JSONObject([("color", .string("#78aaff")), ("hidden", .bool(false))]))),
        ])))]))
        let result = load(JSONPrinter.print(value))
        let c = try #require(result.document, "issues: \(result.issues)")
        #expect(result.issues.isEmpty)
        #expect(c.widgets.calendar.calendars == [
            CalendarOverride(title: "Side project", hidden: true),
            CalendarOverride(title: "team@example.com", name: "Team", hidden: true),
            CalendarOverride(title: "Work", color: "#78aaff"),
        ])
        #expect(c.widgets.calendar.hiddenTitles == ["Side project", "team@example.com"])
        let text = c.fileText()
        #expect(text.contains("\"hidden\": true"))
        #expect(!text.contains("\"hidden\": false"))   // the default is not written
        let again = try #require(load(text).document)
        #expect(again == c)
    }

    @Test func hiddenOfTheWrongTypeIsAProblemWithItsLine() throws {
        let found = try issues { v in
            v["widgets"]?["calendar"] = .object(JSONObject([("calendars", .object(JSONObject([
                ("Side project", .object(JSONObject([("hidden", .string("yes"))]))),
            ])))]))
        }
        let issue = try #require(found.first { $0.path == JSONPath("widgets.calendar.calendars").appending("Side project").appending("hidden") })
        #expect(issue.message.contains("true or false"))
        #expect(issue.line != nil)
        // `"hidden": false` alone changes nothing: the entry is reported.
        let empty = try issues { v in
            v["widgets"]?["calendar"] = .object(JSONObject([("calendars", .object(JSONObject([
                ("Side project", .object(JSONObject([("hidden", .bool(false))]))),
            ])))]))
        }
        #expect(empty.map(\.message).contains("set \"name\", \"color\" or \"hidden\": true"))
    }

    @Test func badCalendarSettingsAreReported() throws {
        let found = try issues { v in
            v["widgets"]?["calendar"] = .object(JSONObject([("calendars", .object(JSONObject([
                ("a@example.com", .object(JSONObject([("name", .string(String(repeating: "x", count: 21)))]))),
                ("b@example.com", .object(JSONObject([("color", .string("blue"))]))),
                ("c@example.com", .object(JSONObject())),
                ("d@example.com", .object(JSONObject([("nmae", .string("D"))]))),
            ])))]))
        }
        let text = found.map(\.description).joined(separator: "\n")
        #expect(text.contains("longer than 20"))
        #expect(text.contains("is not a color"))
        #expect(text.contains("set \"name\", \"color\" or \"hidden\": true"))
        // A misspelled key is kept as a warning, not a problem.
        #expect(!text.contains("nmae"))
        var value = FreeDeskConfig.defaults.json()
        value["widgets"]?["calendar"] = .object(JSONObject([("calendars", .object(JSONObject([
            ("d@example.com", .object(JSONObject([("color", .string("#4d9fff")), ("nmae", .string("D"))]))),
        ])))]))
        let fileText = JSONPrinter.print(value)
        let c = try #require(load(fileText).document)
        let warning = DocumentLoader.warnings(c, text: fileText).map(\.description).joined()
        #expect(warning.contains("did you mean \"name\""))
    }
}

@Suite struct CalendarNavigationTests {
    @Test func weekStartsMondayAndMonthGridHas42Days() {
        #expect(days.monday(at(4, 10)) == at(30, 0, month: 11))     // Fri 4 Dec → Mon 30 Nov
        #expect(days.monday(at(6, 23)) == at(30, 0, month: 11))     // Sunday stays in the same week
        #expect(days.monday(at(7, 0)) == at(7, 0))
        let grid = days.monthGrid(of: at(4, 10))
        #expect(grid.count == 42)
        #expect(grid.first == at(30, 0, month: 11))
        #expect(cal.component(.weekday, from: grid.last!) == 1)      // a Sunday
    }

    @Test func titles() {
        var n = CalendarNavigation(now: at(4, 10), days: days)
        #expect(n.title(days: days) == "30 Nov – 6 Dec 2026")
        n.setMode(.day)
        #expect(n.title(days: days) == "Friday 4 December")
        n.setMode(.month)
        #expect(n.title(days: days) == "December 2026")
    }

    @Test func stepsKeepThePickedDayInView() {
        let now = at(4, 10)
        var n = CalendarNavigation(now: now, days: days)
        n.step(1, now: now, days: days)
        #expect(n.picked == at(11, 0))
        #expect(n.columns(days: days).first == at(7, 0))
        n.setMode(.day)
        #expect(n.anchor == at(11, 0))
        n.step(-1, now: now, days: days)
        #expect(n.anchor == at(10, 0) && n.picked == at(10, 0))
        n.setMode(.month)
        n.step(1, now: now, days: days)
        #expect(n.anchor == cal.date(from: DateComponents(year: 2027, month: 1, day: 1))!)
        #expect(cal.component(.day, from: n.picked) == 1)
        n.step(-1, now: now, days: days)
        #expect(n.picked == at(4, 0))                                // the month of today picks today
        n.step(-1, now: now, days: days)
        n.goToday(now: now, days: days)
        #expect(n.anchor == at(4, 0) && n.picked == at(4, 0))
    }

    @Test func pickInDayViewMovesTheView() {
        var n = CalendarNavigation(now: at(4, 10), days: days, mode: .day)
        n.pick(at(8, 15), days: days)
        #expect(n.anchor == at(8, 0) && n.picked == at(8, 0))
        n.setMode(.week)
        n.pick(at(9, 15), days: days)
        #expect(n.anchor == at(8, 0) && n.picked == at(9, 0))
    }

    @Test func monthRangeCoversTheGrid() {
        var n = CalendarNavigation(now: at(4, 10), days: days)
        n.setMode(.month)
        let r = n.range(days: days)
        #expect(r.start == at(30, 0, month: 11))
        #expect(r.end.timeIntervalSince(r.start) == 42 * 86400)
    }
}

@Suite struct CalendarLayoutTests {
    @Test func overlappingEventsShareTheWidth() {
        let a = ev("a", at(4, 9), minutes: 60)
        let b = ev("b", at(4, 9, 30), minutes: 60)
        let c = ev("c", at(4, 10), minutes: 30)          // a has ended: c takes column 0
        let d = ev("d", at(4, 12), minutes: 30)          // a new group
        let placed = TimeGridLayout.columns([d, c, b, a])
        let byId = Dictionary(uniqueKeysWithValues: placed.map { ($0.event.id, ($0.column, $0.columns)) })
        #expect(byId["a"]! == (0, 2))
        #expect(byId["b"]! == (1, 2))
        #expect(byId["c"]! == (0, 2))
        #expect(byId["d"]! == (0, 1))
    }

    @Test func duplicateCopiesAreAllPlaced() {
        let one = ev("x@Work", at(4, 14), minutes: 30, cal: "Work", title: "Sync")
        let two = ev("x@Home", at(4, 14), minutes: 30, cal: "Home", title: "Sync")
        let blocks = TimeGridLayout.blocks(day: at(4, 0), events: [one, two], days: days)
        #expect(blocks.count == 2)
        #expect(Set(blocks.map(\.column)) == [0, 1])
        #expect(blocks.map(\.event.calendar) == ["Home", "Work"])
    }

    @Test func blockGeometryUses34PointHours() {
        let long = ev("l", at(4, 9), minutes: 90)
        let short = ev("s", at(4, 13), minutes: 45)
        let tiny = ev("t", at(4, 15), minutes: 10)
        let blocks = TimeGridLayout.blocks(day: at(4, 0), events: [long, short, tiny], days: days)
        #expect(blocks[0].top == 9 * 34)
        #expect(blocks[0].height == 1.5 * 34 - 2)
        #expect(!blocks[0].isShort)
        #expect(blocks[1].isShort)
        #expect(blocks[2].height == TimeGridLayout.minimumBlockHeight)
    }

    @Test func eventsAcrossMidnightAreCutPerDay() {
        let night = ev("n", at(4, 23), minutes: 120)
        let first = TimeGridLayout.blocks(day: at(4, 0), events: [night], days: days)
        let second = TimeGridLayout.blocks(day: at(5, 0), events: [night], days: days)
        #expect(first[0].top == 23 * 34 && first[0].height == 34 - 2)
        #expect(second[0].top == 0 && second[0].height == 34 - 2)
    }

    @Test func allDayEventsAreNotBlocksAndListFirst() {
        let allDay = ev("h", at(4, 0), minutes: 24 * 60, allDay: true)
        let timed = ev("t", at(4, 8), minutes: 30)
        #expect(TimeGridLayout.blocks(day: at(4, 0), events: [allDay, timed], days: days).map(\.event.id) == ["t"])
        let sel = CalendarSelection(events: [timed, allDay])
        #expect(sel.list(at(4, 0), days: days).map(\.id) == ["t", "h"])     // timed first, as the mock
    }

    @Test func hiddenCalendarsLeaveTheViews() {
        let sel = CalendarSelection(events: [ev("a", at(4, 9), minutes: 30, cal: "Work"),
                                             ev("b", at(4, 10), minutes: 30, cal: "Home")], hidden: ["Home"])
        #expect(sel.on(at(4, 0), days: days).map(\.id) == ["a"])
        let cells = MonthCell.grid(month: at(4, 0), selection: sel, now: at(4, 10), days: days)
        let today = cells.first { $0.isToday }!
        #expect(today.calendars == ["Work"] && today.count == 1)
    }

    @Test func monthCellsHaveOneDotPerCalendarAndACount() {
        let sel = CalendarSelection(events: [ev("a", at(8, 9), minutes: 30, cal: "Work"),
                                             ev("b", at(8, 10), minutes: 30, cal: "Home"),
                                             ev("c", at(8, 11), minutes: 30, cal: "Work")])
        let cells = MonthCell.grid(month: at(4, 0), selection: sel, now: at(4, 10), days: days)
        let cell = cells.first { days.isSameDay($0.day, at(8, 0)) }!
        #expect(cell.calendars == ["Work", "Home"])
        #expect(cell.count == 3)
        #expect(cell.inMonth)
        #expect(!cells[0].inMonth)                                   // 30 November
        let grouped = MonthCell.grid(month: at(4, 0), selection: sel, now: at(4, 10), days: days, group: { _ in "All" })
        let one = grouped.first { days.isSameDay($0.day, at(8, 0)) }!
        #expect(one.calendars == ["Work"] && one.count == 3)
    }

    @Test func nowLineAndScroll() {
        #expect(TimeGridLayout.nowOffset(now: at(4, 10, 30), days: days) == 10.5 * 34)
        #expect(TimeGridLayout.initialScroll(now: at(4, 10, 30), days: days) == 9 * 34)
        #expect(TimeGridLayout.initialScroll(now: at(4, 0, 30), days: days) == 0)
    }
}

@Suite struct CalendarTimingTests {
    @Test func states() {
        let e = ev("m", at(4, 10), minutes: 30)
        #expect(EventTimeState.of(e, now: at(4, 9, 44)) == .later)
        #expect(EventTimeState.of(e, now: at(4, 9, 45)) == .soon)        // 15 minutes: amber
        #expect(EventTimeState.of(e, now: at(4, 9, 48)) == .soon)        // 12 minutes
        #expect(EventTimeState.of(e, now: at(4, 9, 55)) == .now)         // 5 minutes: red
        #expect(EventTimeState.of(e, now: at(4, 9, 57)) == .now)         // 3 minutes
        #expect(EventTimeState.of(e, now: at(4, 10, 5)) == .now)         // live
        #expect(EventTimeState.of(e, now: at(4, 10, 30)) == .past)
        let allDay = ev("h", at(4, 0), minutes: 1440, allDay: true)
        #expect(EventTimeState.of(allDay, now: at(4, 10)) == .later)
    }

    @Test func tileShowsTheNextTimedMeeting() {
        let events = [ev("h", at(4, 0), minutes: 1440, allDay: true),
                      ev("done", at(4, 8), minutes: 30),
                      ev("next", at(4, 10), minutes: 30, cal: "Work", title: "  Planning  "),
                      ev("later", at(4, 15), minutes: 30)]
        let t = CalendarTileModel.make(events: events, now: at(4, 9, 48), days: days)
        #expect(t.event?.id == "next")
        #expect(t.label == "Work · 10:00 · in 12m")
        #expect(t.timing == "10:00 · in 12m")
        let named = CalendarTileModel.make(events: events, now: at(4, 9, 48), days: days, name: { $0 == "Work" ? "W" : $0 })
        #expect(named.label == "W · 10:00 · in 12m")
        #expect(t.title == "Planning")
        #expect(t.urgency == .soon)
        let live = CalendarTileModel.make(events: events, now: at(4, 10, 5), days: days)
        #expect(live.label.hasSuffix("live") && live.urgency == .now)
        let none = CalendarTileModel.make(events: events, now: at(4, 16), days: days)
        #expect(none.event == nil && none.title == CalendarTileModel.emptyTitle && none.label == "Calendar")
    }

    @Test func countdownNeverSaysLiveBeforeTheStart() {
        let e = ev("m", at(5, 11, 5), minutes: 30)
        let justBefore = at(5, 11, 5).addingTimeInterval(-20)
        #expect(CalendarTileModel.when(e, now: justBefore, days: days) == "in 1m")
        #expect(CalendarTileModel.when(e, now: at(5, 11, 4).addingTimeInterval(1), days: days) == "in 1m")
        #expect(CalendarTileModel.when(e, now: at(5, 11, 5), days: days) == "live")
        #expect(CalendarTileModel.when(e, now: at(5, 9, 0).addingTimeInterval(30), days: days) == "in 2h05m")
        // A week or more away: the date.
        let far = ev("f", at(14, 9), minutes: 30)
        #expect(CalendarTileModel.when(far, now: at(4, 10), days: days) == "14 Dec")
    }

    @Test func tileFindsAMeetingBeyondTheWindow() {
        let later = ev("later", cal.date(from: DateComponents(year: 2027, month: 1, day: 12, hour: 9))!, minutes: 30)
        let t = CalendarTileModel.make(events: [later], now: at(20, 10), days: days)
        #expect(t.event?.id == "later" && t.timing == "09:00 · 12 Jan")
    }

    @Test func countdownText() {
        let e = ev("m", at(5, 11, 5), minutes: 30)
        #expect(CalendarTileModel.when(e, now: at(5, 11, 2), days: days) == "in 3m")
        #expect(CalendarTileModel.when(e, now: at(5, 9, 0), days: days) == "in 2h05m")
        #expect(CalendarTileModel.when(e, now: at(4, 10, 0), days: days) == "Sat")
        #expect(CalendarTileModel.when(e, now: at(5, 11, 5), days: days) == "live")
    }

    @Test func texts() {
        let e = ev("m", at(4, 9, 30), minutes: 30)
        #expect(CalendarText.span(e, cal) == "09:30 - 10:00")
        #expect(CalendarText.detailWhen(e, cal) == "Fri 4 Dec · 09:30 – 10:00")
        #expect(CalendarText.listTitle(at(4, 0), cal) == "Friday 4 Dec")
    }
}

@Suite struct CalendarWallClockTests {
    private let ny: CalendarDays = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return CalendarDays(calendar: c)
    }()

    private func nyDate(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        ny.calendar.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))!
    }

    @Test func springForwardKeepsMeetingsOnTheirHourRow() {
        // 8 March 2026: 02:00 becomes 03:00 in New York.
        let day = nyDate(3, 8, 0)
        let e = ev("m", nyDate(3, 8, 9), minutes: 60)
        let b = TimeGridLayout.blocks(day: day, events: [e], days: ny)[0]
        #expect(b.top == 9 * 34)
        #expect(b.height == 34 - 2)
        #expect(TimeGridLayout.nowOffset(now: nyDate(3, 8, 10, 30), days: ny) == 10.5 * 34)
    }

    @Test func fallBackKeepsTheLastHourInsideTheGrid() {
        // 1 November 2026: 02:00 becomes 01:00 again; the day has 25 hours.
        let day = nyDate(11, 1, 0)
        let e = ev("late", nyDate(11, 1, 23), minutes: 60)
        let b = TimeGridLayout.blocks(day: day, events: [e], days: ny)[0]
        #expect(b.top == 23 * 34)
        #expect(b.top + b.height <= 24 * 34)
        #expect(ny.wallHours(nyDate(11, 2, 0), dayStart: day) == 24)
    }
}

@Suite struct CalendarQueryTests {
    @Test func oneSharedWindowPerDayCoversEveryReader() {
        let plan = CalendarQueryPlan(days: days)
        let morning = plan.baseWindow(now: at(4, 0, 5)), evening = plan.baseWindow(now: at(4, 23, 55))
        #expect(morning == evening)                                       // every tick of a day reuses it
        // It changes only with the day's window: the next day of the same
        // month grid keeps it, a day in the next month moves it.
        #expect(plan.baseWindow(now: at(5, 0, 5)) == morning)
        #expect(plan.baseWindow(now: cal.date(from: DateComponents(year: 2027, month: 1, day: 20, hour: 9))!) != morning)
        let now = at(4, 23, 55)
        #expect(morning.contains(now.addingTimeInterval(-3600), now.addingTimeInterval(18 * 3600)))    // notch
        #expect(morning.contains(now.addingTimeInterval(-86400), now.addingTimeInterval(14 * 86400)))  // tile
        var n = CalendarNavigation(now: now, days: days)
        let week = n.range(days: days)
        #expect(morning.contains(week.start, week.end))                   // the panel's first view
        n.setMode(.month)
        let month = n.range(days: days)
        #expect(morning.contains(month.start, month.end))
    }

    @Test func cacheAnswersSlicesAndKeepsTheSharedWindow() {
        let plan = CalendarQueryPlan(days: days)
        let base = plan.baseWindow(now: at(4, 10))
        var cache = CalendarEventCache()
        #expect(cache.events(from: at(4, 9), to: at(4, 12)) == nil)
        cache.store([ev("a", at(4, 9), minutes: 30), ev("b", at(6, 9), minutes: 30)], for: base, keep: base)
        #expect(cache.events(from: at(4, 0), to: at(5, 0))?.map(\.id) == ["a"])
        for i in 1...(CalendarEventCache.maxExtraRanges + 2) {
            let r = plan.aligned(at(1, 0, month: 12).addingTimeInterval(Double(i) * 100 * 86400), at(1, 0, month: 12).addingTimeInterval(Double(i) * 100 * 86400 + 3600))
            cache.store([], for: r, keep: base)
        }
        #expect(cache.entries[base] != nil)                               // never dropped
        #expect(cache.entries.count == CalendarEventCache.maxExtraRanges + 1)
        cache.removeAll()
        #expect(cache.events(from: at(4, 0), to: at(5, 0)) == nil)
    }

    @Test func alignedRangesAreWholeDays() {
        let plan = CalendarQueryPlan(days: days)
        let r = plan.aligned(at(4, 10), at(6, 1))
        #expect(r.start == at(4, 0) && r.end == at(7, 0))
        let exact = plan.aligned(at(4, 0), at(5, 0))
        #expect(exact.start == at(4, 0) && exact.end == at(5, 0))
    }

    @Test func legendWrapsSoEveryToggleStaysReachable() {
        // A long title first: the later entries move to the next lines
        // instead of disappearing.
        let lines = FlowLayout.lines(widths: [900, 60, 60, 60, 500], available: 600, gap: 8)
        #expect(lines == [[0], [1, 2, 3], [4]])
        #expect(lines.flatMap { $0 } == [0, 1, 2, 3, 4])
        #expect(FlowLayout.lines(widths: [], available: 600, gap: 8).isEmpty)
    }
}

@Suite("Hidden calendars")
struct HiddenCalendarTests {
    @Test("The filter removes the events of hidden calendars and keeps the others")
    func filter() {
        let events = [ev("w", at(4, 10), minutes: 30, cal: "Work"), ev("s", at(4, 11), minutes: 30, cal: "Side project"),
                      ev("h", at(4, 0), minutes: 1440, cal: "Holidays", allDay: true)]
        #expect(CalendarVisibility.visible(events, hidden: []) == events)
        #expect(CalendarVisibility.visible(events, hidden: ["Side project", "Holidays"]).map(\.id) == ["w"])
    }

    @Test("A hidden meeting is never the next meeting and never sets the urgency")
    func nextMeetingAndUrgency() {
        let now = at(4, 9, 50)
        // Side project starts in 3 minutes (red); Work in 2 hours (calm).
        let events = [ev("s", at(4, 9, 53), minutes: 30, cal: "Side project"), ev("w", at(4, 11, 50), minutes: 30, cal: "Work")]
        let all = CalendarTileModel.make(events: events, now: now, days: days)
        #expect(all.event?.id == "s" && all.urgency == .now)
        let shown = CalendarVisibility.visible(events, hidden: ["Side project"])
        let tile = CalendarTileModel.make(events: shown, now: now, days: days)
        #expect(tile.event?.id == "w")
        #expect(tile.urgency == nil)
        let cards = NotchMeetings.cards(events: shown, now: now, days: days, appearance: CalendarAppearance())
        #expect(cards.map(\.id) == ["w"])
        #expect(cards.allSatisfy { $0.urgency == .calm })
        #expect(!MeetingAcknowledgements().anyFlashes(shown, now: now))
    }

    @Test("Show off writes hidden: true; Show on removes it, and the entry when nothing else is left")
    func settingsWriteAndRemove() {
        var s = CalendarSettings(calendars: [CalendarOverride(title: "team@example.com", name: "Team")])
        s.setHidden("Side project", true)
        s.setHidden("team@example.com", true)
        #expect(s.calendars == [CalendarOverride(title: "team@example.com", name: "Team", hidden: true),
                                CalendarOverride(title: "Side project", hidden: true)])
        #expect(s.isHidden("Side project") && s.isHidden("team@example.com") && !s.isHidden("Work"))
        s.setHidden("Side project", false)
        s.setHidden("team@example.com", false)
        #expect(s.calendars == [CalendarOverride(title: "team@example.com", name: "Team")])
        #expect(s.hiddenTitles.isEmpty)
        // Hiding twice keeps one entry.
        s.setHidden("Side project", true)
        s.setHidden("Side project", true)
        #expect(s.calendars.filter { $0.title == "Side project" }.count == 1)
    }

    @Test("The Settings list has every reported calendar and every hidden one, hidden rows marked")
    func settingsRows() {
        var s = CalendarSettings(calendars: [CalendarOverride(title: "team@example.com", name: "Team")])
        s.setHidden("Side project", true)
        s.setHidden("Old calendar", true)
        let rows = s.visibilityRows(reported: ["Work", "team@example.com", "Side project"])
        #expect(rows.map(\.title) == ["Old calendar", "Side project", "team@example.com", "Work"])
        #expect(rows.map(\.hidden) == [true, true, false, false])
        #expect(rows.map(\.reported) == [false, true, true, true])
        #expect(rows[2].name == "Team" && rows[3].name == nil)
    }
}

@Suite("Hidden calendars: Settings save and reload")
struct HiddenCalendarRoundTripTests {
    /// The example config with `calendars` as `widgets.calendar.calendars`.
    private func config(_ calendars: [(String, JSONValue)]) throws -> FreeDeskConfig {
        var (value, _) = try JSONParser.parse(try exampleText())
        value["widgets"]?["calendar"] = .object(JSONObject([("calendars", .object(JSONObject(calendars)))]))
        let result = load(JSONPrinter.print(value))
        return try #require(result.document, "issues: \(result.issues)")
    }

    /// What Settings does: change the draft, check it, write it; then read
    /// the written file again.
    private func saveAndReload(_ c: FreeDeskConfig) throws -> (FreeDeskConfig, String) {
        #expect(ConfigValidator.validate(c).isEmpty, "\(ConfigValidator.validate(c))")
        let text = c.fileText()
        let again = load(text)
        return (try #require(again.document, "issues: \(again.issues)"), text)
    }

    @Test("Hide writes hidden: true and survives a reload")
    func hide() throws {
        var c = try config([("team@example.com", .object(JSONObject([("name", .string("Team"))])))])
        c.setCalendarHidden("Side project", true)
        c.setCalendarHidden("team@example.com", true)
        let (again, _) = try saveAndReload(c)
        #expect(again.widgets.calendar.hiddenTitles == ["Side project", "team@example.com"])
        #expect(again.widgets.calendar.calendars.first { $0.title == "team@example.com" }?.name == "Team")
    }

    @Test("Show removes only hidden; an entry with unknown keys is kept with them")
    func showKeepsUnknownSiblings() throws {
        var c = try config([
            ("Side project", .object(JSONObject([("hidden", .bool(true)), ("sortOrder", .int(3))]))),
            ("Holidays", .object(JSONObject([("hidden", .bool(true))]))),
        ])
        #expect(c.calendarEntryHasUnknownKeys("Side project"))
        c.setCalendarHidden("Side project", false)
        c.setCalendarHidden("Holidays", false)
        let (again, text) = try saveAndReload(c)
        #expect(again.widgets.calendar.hiddenTitles.isEmpty)
        // The entry with an unknown key stays, with the key; the other is removed.
        #expect(again.widgets.calendar.calendars.map(\.title) == ["Side project"])
        #expect(again.calendarEntryHasUnknownKeys("Side project"))
        #expect(text.contains("\"sortOrder\": 3"))
        #expect(!text.contains("\"Holidays\""))
        #expect(!text.contains("\"hidden\""))
    }

    @Test("A title listed twice is reported, and merging it gives a file that reloads")
    func duplicateTitle() throws {
        var c = try config([("Work", .object(JSONObject([("hidden", .bool(true))])))])
        // "Add calendar name or color", then the hidden calendar's title typed.
        c.widgets.calendar.calendars.append(CalendarOverride(title: "Work", name: "Job"))
        let found = ConfigValidator.validate(c)
        #expect(found.contains { $0.path == JSONPath("widgets.calendar.calendars").appending("Work")
            && $0.message.contains("listed more than once") })
        // The title field is committed: the row edits the existing entry.
        c.widgets.calendar.mergeDuplicateTitles()
        #expect(c.widgets.calendar.calendars == [CalendarOverride(title: "Work", name: "Job", hidden: true)])
        let (again, _) = try saveAndReload(c)
        #expect(again.widgets.calendar.calendars == [CalendarOverride(title: "Work", name: "Job", hidden: true)])
    }
}

@Suite("Hidden calendars: next meeting beyond the tile's slice")
struct HiddenCalendarNextMeetingTests {
    @Test("When the only nearer meeting is hidden, a shown meeting 15 days away is the next one")
    func fifteenDaysAway() {
        let now = at(4, 9)
        let hiddenSoon = ev("h", at(4, 10), minutes: 30, cal: "Side project")
        let far = ev("w", days.addDays(at(4, 10), 15), minutes: 30, cal: "Work")
        let window = [hiddenSoon, far]          // the shared window reaches at least 16 days ahead
        // The hidden meeting does not count: a search after the window is not needed (far is in it) ...
        #expect(!CalendarVisibility.needsSearchAfterWindow(window, hidden: ["Side project"], now: now))
        // ... and the next meeting comes from the whole window, not the 14-day slice.
        let next = CalendarVisibility.nextMeeting(windowEvents: window, afterWindow: nil, hidden: ["Side project"], now: now)
        #expect(next?.id == "w")
        let slice = CalendarVisibility.visible(window.filter { $0.start < days.addDays(now, 14) }, hidden: ["Side project"])
        let tile = CalendarTileModel.make(events: slice + [next!], now: now, days: days)
        #expect(tile.event?.id == "w")
    }

    @Test("A window with only hidden meetings needs the search after it, and a hidden result is not used")
    func onlyHiddenInWindow() {
        let now = at(4, 9)
        let window = [ev("h", at(4, 10), minutes: 30, cal: "Side project")]
        #expect(CalendarVisibility.needsSearchAfterWindow(window, hidden: ["Side project"], now: now))
        #expect(!CalendarVisibility.needsSearchAfterWindow(window, hidden: [], now: now))
        let later = ev("w", days.addDays(at(4, 10), 40), minutes: 30, cal: "Work")
        #expect(CalendarVisibility.nextMeeting(windowEvents: window, afterWindow: later, hidden: ["Side project"], now: now)?.id == "w")
        // A meeting found before the calendar was hidden is not used.
        #expect(CalendarVisibility.nextMeeting(windowEvents: window, afterWindow: later, hidden: ["Side project", "Work"],
                                               now: now) == nil)
    }
}
