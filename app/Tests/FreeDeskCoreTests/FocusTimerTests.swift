import XCTest
@testable import FreeDeskCore

/// W4 focus timer: the 25 / 5 / 15 cycle with a long break after every 4th
/// focus, Start / Pause / Reset / Skip break, the count per day, phase ends
/// while FreeDesk was not running, and `focus.json`.
final class FocusTimerTests: XCTestCase {
    private let cycle = FocusCycle(settings: FocusSettings())
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()

    private func at(_ s: String) -> Date {
        ISO8601DateFormatter().date(from: s)!
    }

    /// Runs the current phase to its end and returns the state after it.
    private func finish(_ s: FocusTimerState, from now: Date) -> (FocusTimerState, FocusPhaseEnd?, Date) {
        let started = FocusTimer.start(s, now: now)
        let end = started.endsAt!
        let (r, e) = FocusTimer.update(started, now: end, cycle: cycle, calendar: calendar)
        return (r, e, end)
    }

    // MARK: Cycle

    func testCycleLengthsFromSettings() {
        XCTAssertEqual(cycle.focus, 25 * 60)
        XCTAssertEqual(cycle.short, 5 * 60)
        XCTAssertEqual(cycle.long, 15 * 60)
        XCTAssertEqual(cycle.longEvery, 4)
        let test = FocusCycle(settings: FocusSettings(focus: 1, short: 1, long: 2, longEvery: 2), secondsPerMinute: 3)
        XCTAssertEqual(test.focus, 3)
        XCTAssertEqual(test.long, 6)
    }

    func testInitialStateIsAStoppedFocusPhase() {
        let s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        XCTAssertEqual(s.phase, .focus)
        XCTAssertFalse(s.isRunning)
        XCTAssertEqual(s.remaining(at: Date()), 25 * 60)
        XCTAssertEqual(s.done, 0)
    }

    func testFullCycleHasALongBreakAfterEveryFourthFocus() {
        var now = at("2026-12-04T12:00:00Z")   // 09:00 in Sao Paulo
        var s = FocusTimer.initial(cycle: cycle, day: FocusTimer.dayKey(now, calendar: calendar))
        var phases: [FocusPhase] = []
        for _ in 0..<10 {
            let (next, end, endedAt) = finish(s, from: now)
            XCTAssertNotNil(end)
            XCTAssertEqual(end?.ended, s.phase)
            XCTAssertEqual(end?.next, next.phase)
            phases.append(next.phase)
            s = next
            now = endedAt
        }
        XCTAssertEqual(phases, [.short, .focus, .short, .focus, .short, .focus, .long, .focus, .short, .focus])
        XCTAssertEqual(s.done, 5)
    }

    func testNextPhaseWaitsForStart() {
        let now = at("2026-12-04T12:00:00Z")
        let s = FocusTimer.initial(cycle: cycle, day: FocusTimer.dayKey(now, calendar: calendar))
        let (next, end, endedAt) = finish(s, from: now)
        XCTAssertEqual(end?.ended, .focus)
        XCTAssertEqual(next.phase, .short)
        XCTAssertFalse(next.isRunning)
        XCTAssertEqual(next.left, 5 * 60)
        // Much later the break still has its full length.
        let later = FocusTimer.update(next, now: endedAt.addingTimeInterval(3600), cycle: cycle, calendar: calendar)
        XCTAssertNil(later.end)
        XCTAssertEqual(later.state.remaining(at: endedAt.addingTimeInterval(3600)), 5 * 60)
    }

    func testNoEndBeforeTheEndTime() {
        let now = at("2026-12-04T12:00:00Z")
        let s = FocusTimer.start(FocusTimer.initial(cycle: cycle, day: "2026-12-04"), now: now)
        let r = FocusTimer.update(s, now: now.addingTimeInterval(25 * 60 - 0.5), cycle: cycle, calendar: calendar)
        XCTAssertNil(r.end)
        XCTAssertTrue(r.state.isRunning)
        XCTAssertEqual(r.state.remaining(at: now.addingTimeInterval(25 * 60 - 0.5)), 0.5)
    }

    func testLongEveryOneMakesEveryBreakLong() {
        let one = FocusCycle(settings: FocusSettings(longEvery: 1))
        let s = FocusTimer.initial(cycle: one, day: "2026-12-04")
        XCTAssertEqual(FocusTimer.next(s, counted: true, cycle: one).phase, .long)
    }

    // MARK: Start, pause, reset, skip

    func testPauseKeepsTheRemainingTimeAndStartContinuesIt() {
        let t0 = at("2026-12-04T12:00:00Z")
        let running = FocusTimer.start(FocusTimer.initial(cycle: cycle, day: "2026-12-04"), now: t0)
        XCTAssertEqual(running.endsAt, t0.addingTimeInterval(1500))
        let paused = FocusTimer.pause(running, now: t0.addingTimeInterval(600))
        XCTAssertFalse(paused.isRunning)
        XCTAssertEqual(paused.left, 900)
        XCTAssertFalse(paused.isUntouched)
        // Paused time does not count.
        let resumed = FocusTimer.start(paused, now: t0.addingTimeInterval(4000))
        XCTAssertEqual(resumed.endsAt, t0.addingTimeInterval(4900))
        // Start while running and pause while stopped change nothing.
        XCTAssertEqual(FocusTimer.start(resumed, now: t0.addingTimeInterval(4100)), resumed)
        XCTAssertEqual(FocusTimer.pause(paused, now: t0.addingTimeInterval(4100)), paused)
    }

    func testResetStopsTheCurrentPhaseAtFullLength() {
        let t0 = at("2026-12-04T12:00:00Z")
        var s = FocusTimer.next(FocusTimer.initial(cycle: cycle, day: "2026-12-04"), counted: true, cycle: cycle)
        s = FocusTimer.start(s, now: t0)
        let r = FocusTimer.reset(s, cycle: cycle)
        XCTAssertEqual(r.phase, .short)
        XCTAssertFalse(r.isRunning)
        XCTAssertEqual(r.left, 300)
        XCTAssertEqual(r.done, 1)
    }

    func testSkipBreakGoesToFocusWithoutCounting() {
        let s = FocusTimer.next(FocusTimer.initial(cycle: cycle, day: "2026-12-04"), counted: true, cycle: cycle)
        XCTAssertEqual(s.phase, .short)
        let r = FocusTimer.skipBreak(FocusTimer.start(s, now: at("2026-12-04T12:00:00Z")), cycle: cycle)
        XCTAssertEqual(r.phase, .focus)
        XCTAssertFalse(r.isRunning)
        XCTAssertEqual(r.left, 1500)
        XCTAssertEqual(r.done, 1)
        // No change during a focus phase.
        XCTAssertEqual(FocusTimer.skipBreak(r, cycle: cycle), r)
    }

    // MARK: Controls after the end time

    func testPauseOrResetAtOrAfterTheEndTimeKeepsTheFinishedSession() {
        let t0 = at("2026-12-04T12:00:00Z")
        let running = FocusTimer.start(FocusTimer.initial(cycle: cycle, day: "2026-12-04"), now: t0)
        let end = running.endsAt!
        for control in [FocusControl.pause, .reset, .skipBreak, .start] {
            for late in [0.0, 0.4, 30] {
                let r = FocusTimer.apply(control, to: running, now: end.addingTimeInterval(late), cycle: cycle, calendar: calendar)
                XCTAssertEqual(r.end?.ended, .focus, "\(control) +\(late)s")
                XCTAssertEqual(r.state.done, 1, "\(control) +\(late)s")
                XCTAssertEqual(r.state.phase, .short, "\(control) +\(late)s")
                XCTAssertFalse(r.state.isRunning, "\(control) +\(late)s: the break waits for Start")
                XCTAssertEqual(r.state.left, 300)
            }
        }
    }

    func testLatePauseJustAfterMidnightCountsOnTheDayOfTheEnd() {
        // The 4th focus ends 23:59 local; Pause arrives at 00:00:05.
        var s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        s.done = 3
        s = FocusTimer.start(s, now: at("2026-12-05T02:34:00Z"))
        XCTAssertEqual(s.endsAt, at("2026-12-05T02:59:00Z"))
        let r = FocusTimer.apply(.pause, to: s, now: at("2026-12-05T03:00:05Z"), cycle: cycle, calendar: calendar)
        XCTAssertEqual(r.end?.doneThatDay, 4)
        XCTAssertEqual(r.state.phase, .long)
        XCTAssertEqual(r.state.done, 0)
        XCTAssertEqual(r.state.day, "2026-12-05")
    }

    func testControlsBeforeTheEndTimeApply() {
        let t0 = at("2026-12-04T12:00:00Z")
        let running = FocusTimer.start(FocusTimer.initial(cycle: cycle, day: "2026-12-04"), now: t0)
        let just = running.endsAt!.addingTimeInterval(-0.5)
        let paused = FocusTimer.apply(.pause, to: running, now: just, cycle: cycle, calendar: calendar)
        XCTAssertNil(paused.end)
        XCTAssertEqual(paused.state.left, 0.5)
        XCTAssertEqual(paused.state.phase, .focus)
        let reset = FocusTimer.apply(.reset, to: running, now: just, cycle: cycle, calendar: calendar)
        XCTAssertNil(reset.end)
        XCTAssertEqual(reset.state.left, 1500)
        let started = FocusTimer.apply(.start, to: paused.state, now: t0.addingTimeInterval(5000), cycle: cycle, calendar: calendar)
        XCTAssertEqual(started.state.endsAt, t0.addingTimeInterval(5000.5))
    }

    // MARK: Count per day

    func testCountStartsAgainOnANewDay() {
        var s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        s.done = 3
        // 2026-12-05 00:00:30 in Sao Paulo.
        let r = FocusTimer.update(s, now: at("2026-12-05T03:00:30Z"), cycle: cycle, calendar: calendar)
        XCTAssertEqual(r.state.done, 0)
        XCTAssertEqual(r.state.day, "2026-12-05")
        XCTAssertNil(r.end)
    }

    func testDayKeyUsesTheLocalDay() {
        // 01:30 UTC is still 4 Dec in Sao Paulo (22:30).
        XCTAssertEqual(FocusTimer.dayKey(at("2026-12-05T01:30:00Z"), calendar: calendar), "2026-12-04")
        XCTAssertEqual(FocusTimer.dayKey(at("2026-12-05T03:00:00Z"), calendar: calendar), "2026-12-05")
    }

    func testFocusEndingBeforeMidnightCountsForThatDayEvenWhenSeenAfterIt() {
        // Started 23:50, ended 00:15 the next day in Sao Paulo: it counts for
        // the day it ended on.
        var s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        s.done = 2
        s = FocusTimer.start(s, now: at("2026-12-05T02:50:00Z"))
        let r = FocusTimer.update(s, now: at("2026-12-05T03:20:00Z"), cycle: cycle, calendar: calendar)
        XCTAssertEqual(r.end?.doneThatDay, 1)
        XCTAssertEqual(r.state.done, 1)
        XCTAssertEqual(r.state.day, "2026-12-05")
    }

    func testFocusEndedYesterdayWhileNotRunningDoesNotCountToday() {
        // Ended 4 Dec 23:00 local; FreeDesk starts again 5 Dec 08:00.
        var s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        s.done = 3
        s.endsAt = at("2026-12-05T02:00:00Z")
        let r = FocusTimer.update(s, now: at("2026-12-05T11:00:00Z"), cycle: cycle, calendar: calendar)
        XCTAssertEqual(r.end?.ended, .focus)
        XCTAssertEqual(r.end?.doneThatDay, 4)
        // It was the 4th of 4 Dec, so a long break follows, waiting for Start.
        XCTAssertEqual(r.state.phase, .long)
        XCTAssertFalse(r.state.isRunning)
        XCTAssertEqual(r.state.done, 0)
        XCTAssertEqual(r.state.day, "2026-12-05")
    }

    // MARK: Configuration changes

    func testUntouchedPhaseTakesANewLength() {
        let s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        let longer = FocusCycle(settings: FocusSettings(focus: 50))
        let r = FocusTimer.update(s, now: at("2026-12-04T12:00:00Z"), cycle: longer, calendar: calendar)
        XCTAssertEqual(r.state.left, 3000)
        XCTAssertEqual(r.state.length, 3000)
    }

    func testStartedPhaseKeepsItsLength() {
        let t0 = at("2026-12-04T12:00:00Z")
        let longer = FocusCycle(settings: FocusSettings(focus: 50))
        let running = FocusTimer.start(FocusTimer.initial(cycle: cycle, day: "2026-12-04"), now: t0)
        XCTAssertEqual(FocusTimer.update(running, now: t0, cycle: longer, calendar: calendar).state, running)
        let paused = FocusTimer.pause(running, now: t0.addingTimeInterval(60))
        XCTAssertEqual(FocusTimer.update(paused, now: t0.addingTimeInterval(60), cycle: longer, calendar: calendar).state.left, 1440)
    }

    // MARK: Next update

    func testNextUpdateIsTheNextWholeSecondWhileRunning() {
        let t0 = at("2026-12-04T12:00:00Z")
        let running = FocusTimer.start(FocusTimer.initial(cycle: cycle, day: "2026-12-04"), now: t0)
        let now = t0.addingTimeInterval(10.25)   // 1489.75 s left, shown 24:50
        let next = FocusTimer.nextUpdate(running, now: now, calendar: calendar)
        XCTAssertEqual(next.timeIntervalSince(now), 0.75, accuracy: 0.0001)
        XCTAssertEqual(FocusTimer.nextUpdate(running, now: t0, calendar: calendar).timeIntervalSince(t0), 1, accuracy: 0.0001)
    }

    func testNextUpdateIsMidnightWhileStopped() {
        let s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        let next = FocusTimer.nextUpdate(s, now: at("2026-12-04T22:00:00Z"), calendar: calendar)
        XCTAssertEqual(next, at("2026-12-05T03:00:00Z"))
    }

    // MARK: Texts

    func testClockText() {
        XCTAssertEqual(FocusText.clock(1500), "25:00")
        XCTAssertEqual(FocusText.clock(299.2), "05:00")
        XCTAssertEqual(FocusText.clock(298.9), "04:59")
        XCTAssertEqual(FocusText.clock(0), "00:00")
        XCTAssertEqual(FocusText.clock(-3), "00:00")
        XCTAssertEqual(FocusText.clock(120 * 60), "120:00")
        // Out-of-range values do not stop the program.
        XCTAssertEqual(FocusText.clock(1e20), "240:00")
        XCTAssertEqual(FocusText.clock(.infinity), "00:00")
        XCTAssertEqual(FocusText.clock(.nan), "00:00")
    }

    func testCycleText() {
        XCTAssertEqual(FocusText.cycle(cycle), "25 / 5 / 15 min · long break after every 4th")
        let test = FocusCycle(settings: FocusSettings(longEvery: 2), secondsPerMinute: 2)
        XCTAssertEqual(FocusText.cycle(test), "25 / 5 / 15 min · long break after every 2nd (test: 1 min = 2 s)")
        XCTAssertEqual(FocusText.ordinal(1), "1st")
        XCTAssertEqual(FocusText.ordinal(3), "3rd")
        XCTAssertEqual(FocusText.ordinal(11), "11th")
        XCTAssertEqual(FocusText.ordinal(12), "12th")
    }

    func testNotificationTexts() {
        let endedAt = at("2026-12-04T17:25:00Z")   // 14:25 in Sao Paulo
        let focusEnd = FocusPhaseEnd(ended: .focus, endedAt: endedAt, next: .short, nextLength: 300, doneThatDay: 3)
        let n = FocusText.notification(focusEnd, now: endedAt.addingTimeInterval(1), calendar: calendar)
        XCTAssertEqual(n.title, "Focus session finished")
        XCTAssertEqual(n.body, "Next: Break, 05:00. It starts when you press Start. 3 done today.")

        let late = FocusText.notification(focusEnd, now: endedAt.addingTimeInterval(3600), calendar: calendar)
        XCTAssertEqual(late.title, "Focus session finished at 14:25")

        let nextDay = FocusText.notification(focusEnd, now: at("2026-12-05T11:00:00Z"), calendar: calendar)
        XCTAssertEqual(nextDay.body, "Next: Break, 05:00. It starts when you press Start.")

        let breakEnd = FocusPhaseEnd(ended: .long, endedAt: endedAt, next: .focus, nextLength: 1500, doneThatDay: 4)
        let b = FocusText.notification(breakEnd, now: endedAt, calendar: calendar)
        XCTAssertEqual(b.title, "Long break finished")
        XCTAssertEqual(b.body, "Next: Focus, 25:00. It starts when you press Start.")
    }

    // MARK: focus.json

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FocusTimerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testStoreRoundTripKeepsARunningTimer() throws {
        let store = FocusStore(url: try temporaryFolder().appendingPathComponent(FocusStore.fileName))
        XCTAssertEqual(store.load(), .missing)
        var s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        s.done = 2
        s = FocusTimer.start(s, now: Date(timeIntervalSince1970: 1_796_000_000.375))
        try store.save(s)
        XCTAssertEqual(store.load(), .loaded(s))
        let paused = FocusTimer.pause(s, now: Date(timeIntervalSince1970: 1_796_000_100.5))
        try store.save(paused)
        XCTAssertEqual(store.load(), .loaded(paused))
    }

    func testStoreAcceptsTheLongestPhaseAndARunningEndWithinIt() throws {
        let store = FocusStore(url: try temporaryFolder().appendingPathComponent(FocusStore.fileName))
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let longest = FocusTimerState(phase: .long, endsAt: now.addingTimeInterval(FocusCycle.maxLength), left: FocusCycle.maxLength,
                                      length: FocusCycle.maxLength, done: 1, day: "2026-12-04")
        try store.save(longest)
        XCTAssertEqual(store.load(now: now), .loaded(longest))
    }

    func testStoreWritesEveryField() throws {
        let s = FocusTimer.initial(cycle: cycle, day: "2026-12-04")
        let text = String(decoding: try FocusStore.encode(s), as: UTF8.self)
        XCTAssertTrue(text.contains("\"endsAt\" : null"), text)
        XCTAssertTrue(text.contains("\"format\" : \"freedesk.focus\\/1\""), text)
    }

    func testUnreadableFileIsKeptAside() throws {
        let folder = try temporaryFolder()
        let store = FocusStore(url: folder.appendingPathComponent(FocusStore.fileName))
        for bad in ["{not json", #"{"format":"freedesk.focus/2","phase":"focus","endsAt":null,"left":1,"length":1,"done":0,"day":"2026-12-04"}"#,
                    #"{"format":"freedesk.focus/1","phase":"nap","endsAt":null,"left":1,"length":1,"done":0,"day":"2026-12-04"}"#,
                    #"{"format":"freedesk.focus/1","phase":"focus","endsAt":null,"left":5,"length":1,"done":0,"day":"2026-12-04"}"#,
                    #"{"format":"freedesk.focus/1","phase":"focus","endsAt":"yesterday","left":1,"length":1,"done":0,"day":"2026-12-04"}"#,
                    // A stopped phase with durations far above 240 minutes.
                    #"{"format":"freedesk.focus/1","phase":"focus","endsAt":null,"left":1e20,"length":1e21,"done":0,"day":"2026-12-04"}"#,
                    #"{"format":"freedesk.focus/1","phase":"focus","endsAt":null,"left":100,"length":14401,"done":0,"day":"2026-12-04"}"#,
                    #"{"format":"freedesk.focus/1","phase":"focus","endsAt":null,"left":-1,"length":100,"done":0,"day":"2026-12-04"}"#,
                    // A running phase that ends in the year 3000.
                    #"{"format":"freedesk.focus/1","phase":"focus","endsAt":"3000-01-01T00:00:00.000Z","left":1500,"length":1500,"done":0,"day":"2026-12-04"}"#] {
            try Data(bad.utf8).write(to: store.url)
            guard case .unreadable(_, let kept) = store.load() else { return XCTFail("accepted: \(bad)") }
            XCTAssertEqual(kept, folder.appendingPathComponent("focus.json.unreadable"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
            XCTAssertEqual(try String(contentsOf: kept!, encoding: .utf8), bad)
        }
    }
}
