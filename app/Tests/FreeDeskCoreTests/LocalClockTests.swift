import Combine
import XCTest
@testable import FreeDeskCore

/// W12 review finding 1: one clock for the panel and Settings, read again
/// after a time zone change and after wake. Finding 2: the panel layout of
/// a long city list.
@MainActor
final class LocalClockTests: XCTestCase {
    private let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
    private let newYork = TimeZone(identifier: "America/New_York")!

    private func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    /// Waits until `clock` publishes a new reading after `action`.
    private func nextReading(of clock: LocalClock, after action: () -> Void) async -> LocalClock.Reading? {
        let published = expectation(description: "reading published")
        var value: LocalClock.Reading?
        let sub = clock.$reading.dropFirst().sink { value = $0; published.fulfill() }
        action()
        await fulfillment(of: [published], timeout: 2)
        sub.cancel()
        return value
    }

    func testTimeZoneChangeNotificationReadsTheZoneAgain() async {
        let center = NotificationCenter()
        let name = Notification.Name("test.timeZoneChanged")
        var zone = saoPaulo
        let now = utc("2026-01-15T15:00:00Z")
        let clock = LocalClock(now: { now }, zone: { zone }, triggers: [.init(center, name)], usesTimer: false)
        XCTAssertEqual(clock.reading.zone, saoPaulo)

        let r = await nextReading(of: clock) {
            zone = newYork
            center.post(name: name, object: nil)
        }
        XCTAssertEqual(r?.zone, newYork)

        // The review's case: the Mac moves from Sao Paulo to New York in US
        // standard time. Settings and the panel both compute from this
        // reading, so both show the new offsets.
        let ny = CityClock(city: "New York", short: "NY", timeZone: "America/New_York")
        let ca = CityClock(city: "California", short: "CA", timeZone: "America/Los_Angeles")
        let d = ClocksDisplay.make([ny, ca], local: clock.reading.zone, now: clock.reading.now)
        XCTAssertEqual(d.rows.map(\.detail), ["your time", "same time", "\u{2212}3 h"])
        XCTAssertEqual(d.rows[0].title, "Here (New York)")
    }

    func testWakeNotificationReadsTheTimeAgain() async {
        let center = NotificationCenter()
        let wake = Notification.Name("test.didWake")
        var now = utc("2026-03-08T06:00:00Z")
        let clock = LocalClock(now: { now }, zone: { self.saoPaulo }, triggers: [.init(center, wake)], usesTimer: false)

        // The Mac slept across the US change; on wake New York is 1 hour
        // behind Sao Paulo, not 2.
        let ny = TimeZone(identifier: "America/New_York")!
        XCTAssertEqual(CityClocks.offset(ny, from: clock.reading.zone, at: clock.reading.now), -2 * 3600)
        let r = await nextReading(of: clock) {
            now = utc("2026-03-08T09:00:00Z")
            center.post(name: wake, object: nil)
        }
        XCTAssertEqual(r?.now, utc("2026-03-08T09:00:00Z"))
        XCTAssertEqual(CityClocks.offset(ny, from: clock.reading.zone, at: clock.reading.now), -1 * 3600)
    }

    func testRefreshInTheSameMinuteAndZoneDoesNotPublish() {
        var now = utc("2026-01-15T15:00:05Z")
        let clock = LocalClock(now: { now }, zone: { self.saoPaulo }, usesTimer: false)
        var count = 0
        let sub = clock.$reading.dropFirst().sink { _ in count += 1 }
        now = utc("2026-01-15T15:00:40Z")
        clock.refresh()
        XCTAssertEqual(count, 0)
        now = utc("2026-01-15T15:01:00Z")
        clock.refresh()
        XCTAssertEqual(count, 1)
        sub.cancel()
    }

    // MARK: Panel layout

    private let metrics = ClocksPanelLayout.Metrics(titleHeight: 15, detailLineHeight: 15, timeHeight: 20,
                                                    rowPad: 6, noteGap: 8, noteHeight: 13)

    func testLayoutRowPositions() {
        let l = ClocksPanelLayout.make(detailLines: [1, 2, 1], metrics: metrics)
        XCTAssertEqual(l.rows.map(\.height), [42, 57, 42])
        XCTAssertEqual(l.rows.map(\.y), [0, 42, 99])
        XCTAssertEqual(l.noteY, 149)
        XCTAssertEqual(l.contentHeight, 162)
        XCTAssertFalse(l.scrolls(visibleHeight: 240 - 50))
    }

    func testNinetyCitiesScrollOnEveryDisplay() {
        // The review's case: 90 cities and the local row are taller than
        // the 982-point built-in display and the 1080-point displays.
        let l = ClocksPanelLayout.make(detailLines: Array(repeating: 1, count: 91), metrics: metrics)
        XCTAssertEqual(l.contentHeight, 91 * 42 + 8 + 13)
        XCTAssertTrue(l.scrolls(visibleHeight: 982))
        XCTAssertTrue(l.scrolls(visibleHeight: 1080))
        // The last city can be reached: it is inside the scrolled content.
        let last = l.rows[90]
        XCTAssertLessThanOrEqual(last.y + last.height, l.contentHeight)
    }

    func testRowsInABand() {
        let l = ClocksPanelLayout.make(detailLines: Array(repeating: 1, count: 10), metrics: metrics)
        XCTAssertEqual(l.rows(from: 0, to: 42), 0..<1)
        XCTAssertEqual(l.rows(from: 41, to: 85), 0..<3)
        XCTAssertEqual(l.rows(from: 400, to: 500), 9..<10)
        XCTAssertEqual(l.rows(from: 500, to: 600), 10..<10)
    }
}
