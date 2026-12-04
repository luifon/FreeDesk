import XCTest
@testable import FreeDeskCore

/// W12 city clocks: offsets, day difference and daylight saving changes.
/// Dates are 2026: the US changes on Sun 8 Mar and Sun 1 Nov, the EU on
/// Sun 29 Mar and Sun 25 Oct, Sao Paulo has no daylight saving time.
final class CityClocksTests: XCTestCase {
    private let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
    private let newYork = TimeZone(identifier: "America/New_York")!
    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    private let berlin = TimeZone(identifier: "Europe/Berlin")!

    private let ny = CityClock(city: "New York", short: "NY", timeZone: "America/New_York")
    private let ca = CityClock(city: "California", short: "CA", timeZone: "America/Los_Angeles")

    private func utc(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: s)!
    }

    // MARK: Offsets

    func testOffsetsInWinterAndSummer() {
        let winter = utc("2026-01-15T15:00:00Z")
        XCTAssertEqual(CityClocks.offset(newYork, from: saoPaulo, at: winter), -2 * 3600)
        XCTAssertEqual(CityClocks.offset(losAngeles, from: saoPaulo, at: winter), -5 * 3600)
        let summer = utc("2026-07-15T15:00:00Z")
        XCTAssertEqual(CityClocks.offset(newYork, from: saoPaulo, at: summer), -1 * 3600)
        XCTAssertEqual(CityClocks.offset(losAngeles, from: saoPaulo, at: summer), -4 * 3600)
    }

    func testOffsetChangesAtTheUSTransitionInstant() {
        // New York moves to EDT at 2026-03-08 07:00 UTC (02:00 EST).
        XCTAssertEqual(CityClocks.offset(newYork, from: saoPaulo, at: utc("2026-03-08T06:59:59Z")), -2 * 3600)
        XCTAssertEqual(CityClocks.offset(newYork, from: saoPaulo, at: utc("2026-03-08T07:00:00Z")), -1 * 3600)
        XCTAssertEqual(CityClocks.timeText(utc("2026-03-08T06:59:00Z"), in: newYork), "01:59")
        XCTAssertEqual(CityClocks.timeText(utc("2026-03-08T07:00:00Z"), in: newYork), "03:00")
    }

    func testOffsetWhenBothZonesHaveDaylightSavingOnDifferentDates() {
        // Between the US change (8 Mar) and the EU change (29 Mar) New York
        // is 5 hours behind Berlin; before and after, 6 hours.
        XCTAssertEqual(CityClocks.offset(newYork, from: berlin, at: utc("2026-03-01T12:00:00Z")), -6 * 3600)
        XCTAssertEqual(CityClocks.offset(newYork, from: berlin, at: utc("2026-03-15T12:00:00Z")), -5 * 3600)
        XCTAssertEqual(CityClocks.offset(newYork, from: berlin, at: utc("2026-04-05T12:00:00Z")), -6 * 3600)
        // Autumn: the EU changes on 25 Oct, the US on 1 Nov.
        XCTAssertEqual(CityClocks.offset(newYork, from: berlin, at: utc("2026-10-28T12:00:00Z")), -5 * 3600)
    }

    func testDaylightSavingFlag() {
        XCTAssertFalse(CityClocks.reading(ny, local: saoPaulo, now: utc("2026-01-15T15:00:00Z")).isDaylightSaving)
        XCTAssertTrue(CityClocks.reading(ny, local: saoPaulo, now: utc("2026-07-15T15:00:00Z")).isDaylightSaving)
    }

    // MARK: Next offset change

    func testNextOffsetChangeIsTheCitysTransition() {
        let change = CityClocks.nextOffsetChange(newYork, from: saoPaulo, after: utc("2026-10-25T12:00:00Z"))
        XCTAssertEqual(change, OffsetChange(date: utc("2026-11-01T06:00:00Z"), offsetSeconds: -2 * 3600))
        let spring = CityClocks.nextOffsetChange(losAngeles, from: saoPaulo, after: utc("2026-02-01T00:00:00Z"))
        XCTAssertEqual(spring, OffsetChange(date: utc("2026-03-08T10:00:00Z"), offsetSeconds: -4 * 3600))
    }

    func testNextOffsetChangeIsTheLocalTransitionWhenItComesFirst() {
        XCTAssertEqual(CityClocks.nextOffsetChange(newYork, from: berlin, after: utc("2026-03-01T00:00:00Z")),
                       OffsetChange(date: utc("2026-03-08T07:00:00Z"), offsetSeconds: -5 * 3600))
        XCTAssertEqual(CityClocks.nextOffsetChange(newYork, from: berlin, after: utc("2026-03-10T00:00:00Z")),
                       OffsetChange(date: utc("2026-03-29T01:00:00Z"), offsetSeconds: -6 * 3600))
        XCTAssertEqual(CityClocks.nextOffsetChange(newYork, from: berlin, after: utc("2026-10-01T00:00:00Z")),
                       OffsetChange(date: utc("2026-10-25T01:00:00Z"), offsetSeconds: -5 * 3600))
    }

    func testNoOffsetChangeForZonesWithTheSameRulesOrNoDaylightSaving() {
        let london = TimeZone(identifier: "Europe/London")!
        let lisbon = TimeZone(identifier: "Europe/Lisbon")!
        XCTAssertNil(CityClocks.nextOffsetChange(london, from: lisbon, after: utc("2026-01-01T00:00:00Z")))
        XCTAssertNil(CityClocks.nextOffsetChange(newYork, from: newYork, after: utc("2026-01-01T00:00:00Z")))
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertNil(CityClocks.nextOffsetChange(tokyo, from: saoPaulo, after: utc("2026-01-01T00:00:00Z")))
    }

    // MARK: Day difference

    func testDayDifference() {
        // 00:30 in Sao Paulo is 19:30 of the day before in Los Angeles.
        let late = utc("2026-01-15T03:30:00Z")
        XCTAssertEqual(CityClocks.dayDifference(losAngeles, from: saoPaulo, at: late), -1)
        XCTAssertEqual(CityClocks.dayDifference(newYork, from: saoPaulo, at: utc("2026-01-15T15:00:00Z")), 0)
        // 09:00 in Sao Paulo is 01:00 of the next day in Auckland (NZDT).
        let auckland = TimeZone(identifier: "Pacific/Auckland")!
        XCTAssertEqual(CityClocks.dayDifference(auckland, from: saoPaulo, at: utc("2026-01-15T12:00:00Z")), 1)
        XCTAssertEqual(CityClocks.offset(auckland, from: saoPaulo, at: utc("2026-01-15T12:00:00Z")), 16 * 3600)
    }

    func testDayDifferenceOfTwoAcrossTheDateLine() {
        let kiritimati = TimeZone(identifier: "Pacific/Kiritimati")!   // UTC+14
        let pagoPago = TimeZone(identifier: "Pacific/Pago_Pago")!      // UTC-11
        XCTAssertEqual(CityClocks.dayDifference(kiritimati, from: pagoPago, at: utc("2026-01-15T10:30:00Z")), 2)
        XCTAssertEqual(CityClocks.dayDifference(kiritimati, from: pagoPago, at: utc("2026-01-15T11:00:00Z")), 1)
        XCTAssertEqual(CityClocks.dayText(2), "+2 days")
        XCTAssertEqual(CityClocks.dayText(-1), "yesterday")
        XCTAssertEqual(CityClocks.dayText(1), "tomorrow")
        XCTAssertNil(CityClocks.dayText(0))
    }

    // MARK: Text

    func testOffsetText() {
        XCTAssertEqual(CityClocks.offsetText(0), "same time")
        XCTAssertEqual(CityClocks.offsetText(3600), "+1 h")
        XCTAssertEqual(CityClocks.offsetText(-4 * 3600), "\u{2212}4 h")
        let kolkata = TimeZone(identifier: "Asia/Kolkata")!
        let kathmandu = TimeZone(identifier: "Asia/Kathmandu")!
        let stJohns = TimeZone(identifier: "America/St_Johns")!
        let jan = utc("2026-01-15T15:00:00Z")
        XCTAssertEqual(CityClocks.offsetText(CityClocks.offset(kolkata, from: saoPaulo, at: jan)), "+8 h 30 min")
        XCTAssertEqual(CityClocks.offsetText(CityClocks.offset(kathmandu, from: saoPaulo, at: jan)), "+8 h 45 min")
        XCTAssertEqual(CityClocks.offsetText(CityClocks.offset(stJohns, from: saoPaulo, at: jan)), "\u{2212}30 min")
    }

    func testTileLabel() {
        XCTAssertEqual(CityClocks.tileLabel(CityClock(city: "New York", short: "ny", timeZone: "")), "NY")
        XCTAssertEqual(CityClocks.tileLabel(CityClock(city: "California", short: " ", timeZone: "")), "CAL")
    }

    func testPlaceNameAndNextMinute() {
        XCTAssertEqual(CityClocks.placeName("America/Sao_Paulo"), "Sao Paulo")
        XCTAssertEqual(CityClocks.placeName("America/Argentina/Buenos_Aires"), "Buenos Aires")
        XCTAssertEqual(CityClocks.placeName("UTC"), "UTC")
        XCTAssertEqual(CityClocks.nextMinute(after: utc("2026-01-15T15:00:59Z")), utc("2026-01-15T15:01:00Z"))
        XCTAssertEqual(CityClocks.nextMinute(after: utc("2026-01-15T15:01:00Z")), utc("2026-01-15T15:02:00Z"))
    }

    // MARK: Display

    func testDisplayAWeekBeforeTheUSChange() {
        let d = ClocksDisplay.make([ny, ca], local: saoPaulo, now: utc("2026-10-25T12:00:00Z"))
        XCTAssertEqual(d.tile, [.init(label: "NY", time: "08:00"), .init(label: "CA", time: "05:00")])
        XCTAssertEqual(d.rows.map(\.title), ["Here (Sao Paulo)", "New York", "California"])
        XCTAssertEqual(d.rows.map(\.time), ["09:00", "08:00", "05:00"])
        XCTAssertEqual(d.rows[0].detail, "your time")
        XCTAssertTrue(d.rows[0].isLocal)
        XCTAssertEqual(d.rows[1].detail, "\u{2212}1 h · \u{2212}2 h from Sun 1 Nov 03:00 UTC\u{2212}3")
        XCTAssertEqual(d.rows[2].detail, "\u{2212}4 h · \u{2212}5 h from Sun 1 Nov 06:00 UTC\u{2212}3")
        XCTAssertEqual(d.toolTip, "New York 08:00, \(d.rows[1].detail)\nCalifornia 05:00, \(d.rows[2].detail)")
    }

    func testDisplayHidesAChangeMoreThanTwoWeeksAway() {
        let d = ClocksDisplay.make([ny], local: saoPaulo, now: utc("2026-10-01T12:00:00Z"))
        XCTAssertEqual(d.rows[1].detail, "\u{2212}1 h")
    }

    func testDisplayShowsTheDayDifference() {
        let d = ClocksDisplay.make([ny, ca], local: saoPaulo, now: utc("2026-01-15T03:30:00Z"))
        XCTAssertEqual(d.rows.map(\.time), ["00:30", "22:30", "19:30"])
        XCTAssertEqual(d.rows[1].detail, "\u{2212}2 h · yesterday")
        XCTAssertEqual(d.rows[2].detail, "\u{2212}5 h · yesterday")
    }

    func testDisplayShowsEveryCityButOnlyTwoOnTheTile() {
        let tokyo = CityClock(city: "Tokyo", short: "", timeZone: "Asia/Tokyo")
        let d = ClocksDisplay.make([ny, ca, tokyo], local: saoPaulo, now: utc("2026-01-15T15:00:00Z"))
        XCTAssertEqual(d.tile.map(\.label), ["NY", "CA"])
        XCTAssertEqual(d.rows.count, 4)
        XCTAssertEqual(d.rows[3].title, "Tokyo")
        XCTAssertEqual(d.rows[3].detail, "+12 h · tomorrow")
    }

    func testDisplayWithAnUnknownZoneAndWithNoCities() {
        let bad = CityClock(city: "Nowhere", short: "NO", timeZone: "Mars/Olympus")
        let d = ClocksDisplay.make([bad], local: saoPaulo, now: utc("2026-01-15T15:00:00Z"))
        XCTAssertEqual(d.tile, [.init(label: "NO", time: "--:--")])
        XCTAssertTrue(d.rows[1].isInvalid)
        XCTAssertEqual(d.rows[1].detail, "unknown time zone \"Mars/Olympus\"")

        let empty = ClocksDisplay.make([], local: saoPaulo, now: utc("2026-01-15T15:00:00Z"))
        XCTAssertTrue(empty.tile.isEmpty)
        XCTAssertEqual(empty.rows.count, 1)
        XCTAssertEqual(empty.toolTip, "No cities. Add them in Settings › Widgets.")
    }

    // MARK: Southern hemisphere (review finding 4)
    // New Zealand 2026: NZDT (UTC+13) ends Sun 5 Apr 03:00 local
    // (2026-04-04 14:00 UTC), clocks go back to 02:00 NZST (UTC+12); NZST
    // ends Sun 27 Sep 02:00 local (2026-09-26 14:00 UTC). Lord Howe moves
    // by 30 minutes: UTC+11 to UTC+10:30 on 2026-04-04 15:00 UTC.

    private let auckland = TimeZone(identifier: "Pacific/Auckland")!

    func testAucklandFallBackChangesTheOffsetAndKeepsTheNextDay() {
        XCTAssertEqual(CityClocks.offset(auckland, from: saoPaulo, at: utc("2026-04-04T13:59:59Z")), 16 * 3600)
        XCTAssertEqual(CityClocks.offset(auckland, from: saoPaulo, at: utc("2026-04-04T14:00:00Z")), 15 * 3600)
        XCTAssertEqual(CityClocks.timeText(utc("2026-04-04T13:59:00Z"), in: auckland), "02:59")
        XCTAssertEqual(CityClocks.timeText(utc("2026-04-04T14:00:00Z"), in: auckland), "02:00")
        XCTAssertEqual(CityClocks.dayDifference(auckland, from: saoPaulo, at: utc("2026-04-04T14:00:00Z")), 1)
        XCTAssertEqual(CityClocks.nextOffsetChange(auckland, from: saoPaulo, after: utc("2026-03-20T00:00:00Z")),
                       OffsetChange(date: utc("2026-04-04T14:00:00Z"), offsetSeconds: 15 * 3600))
    }

    func testAucklandDayRelationAtTheSameUTCTimeBeforeAndAfterTheFallBack() {
        // 11:30 UTC: before the change Auckland is at 00:30 of the next
        // day; after it, at 23:30 of the same day as Sao Paulo.
        let before = utc("2026-04-03T11:30:00Z")
        XCTAssertEqual(CityClocks.timeText(before, in: auckland), "00:30")
        XCTAssertEqual(CityClocks.dayDifference(auckland, from: saoPaulo, at: before), 1)
        let after = utc("2026-04-05T11:30:00Z")
        XCTAssertEqual(CityClocks.timeText(after, in: auckland), "23:30")
        XCTAssertEqual(CityClocks.dayDifference(auckland, from: saoPaulo, at: after), 0)
    }

    func testAucklandSpringForward() {
        XCTAssertEqual(CityClocks.offset(auckland, from: saoPaulo, at: utc("2026-09-26T13:59:59Z")), 15 * 3600)
        XCTAssertEqual(CityClocks.offset(auckland, from: saoPaulo, at: utc("2026-09-26T14:00:00Z")), 16 * 3600)
        XCTAssertEqual(CityClocks.timeText(utc("2026-09-26T14:00:00Z"), in: auckland), "03:00")
        XCTAssertEqual(CityClocks.nextOffsetChange(auckland, from: saoPaulo, after: utc("2026-09-01T00:00:00Z")),
                       OffsetChange(date: utc("2026-09-26T14:00:00Z"), offsetSeconds: 16 * 3600))
        // Seen from Auckland, the sign is the other way round.
        XCTAssertEqual(CityClocks.offset(saoPaulo, from: auckland, at: utc("2026-09-26T14:00:00Z")), -16 * 3600)
        XCTAssertEqual(CityClocks.dayDifference(saoPaulo, from: auckland, at: utc("2026-04-03T11:30:00Z")), -1)
    }

    func testLordHoweHalfHourFallBack() {
        let lordHowe = TimeZone(identifier: "Australia/Lord_Howe")!
        XCTAssertEqual(CityClocks.offset(lordHowe, from: saoPaulo, at: utc("2026-04-04T14:59:59Z")), 14 * 3600)
        XCTAssertEqual(CityClocks.offset(lordHowe, from: saoPaulo, at: utc("2026-04-04T15:00:00Z")), 13 * 3600 + 1800)
        XCTAssertEqual(CityClocks.offsetText(13 * 3600 + 1800), "+13 h 30 min")
        XCTAssertEqual(CityClocks.dayDifference(lordHowe, from: saoPaulo, at: utc("2026-04-04T15:00:00Z")), 1)
    }

    // MARK: Unambiguous change notice (review finding 3)

    func testChangeNoticeDuringALocalFallBackNamesTheNewUTCOffset() {
        // The Mac is in Auckland at 02:30 NZDT, half an hour before the
        // clocks go back to 02:00. "02:00" alone would read as half an hour
        // ago; the UTC offset names the second 02:00.
        let tokyo = CityClock(city: "Tokyo", short: "TYO", timeZone: "Asia/Tokyo")
        let d = ClocksDisplay.make([tokyo], local: auckland, now: utc("2026-04-04T13:30:00Z"))
        XCTAssertEqual(d.rows[0].title, "Here (Auckland)")
        XCTAssertEqual(d.rows[0].time, "02:30")
        XCTAssertEqual(d.rows[1].time, "22:30")
        XCTAssertEqual(d.rows[1].detail, "\u{2212}4 h · yesterday · \u{2212}3 h from Sun 5 Apr 02:00 UTC+12")
    }

    func testUTCOffsetText() {
        XCTAssertEqual(CityClocks.utcOffsetText(0), "UTC")
        XCTAssertEqual(CityClocks.utcOffsetText(-3 * 3600), "UTC\u{2212}3")
        XCTAssertEqual(CityClocks.utcOffsetText(12 * 3600), "UTC+12")
        XCTAssertEqual(CityClocks.utcOffsetText(5 * 3600 + 1800), "UTC+5:30")
        XCTAssertEqual(CityClocks.utcOffsetText(-(3 * 3600 + 1800)), "UTC\u{2212}3:30")
    }
}
