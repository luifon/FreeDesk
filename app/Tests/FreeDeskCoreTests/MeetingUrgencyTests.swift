import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Meeting urgency")
struct MeetingUrgencyTests {
    let rules = MeetingUrgencyRules()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var end: Date { start.addingTimeInterval(30 * 60) }

    /// The time `seconds` before the meeting start.
    func before(_ seconds: Double) -> Date { start.addingTimeInterval(-seconds) }

    @Test("Defaults are the agreed thresholds: 15 and 5 minutes")
    func defaults() {
        #expect(rules.soonMinutes == 15)
        #expect(rules.nowMinutes == 5)
    }

    /// (seconds before the start, expected urgency)
    static let transitionCases: [(Double, MeetingUrgency)] = [
        (16 * 60, .calm),
        (15 * 60 + 1, .calm),
        (15 * 60, .soon),            // exactly 15 minutes: amber
        (10 * 60, .soon),
        (5 * 60 + 1, .soon),
        (5 * 60, .now),              // exactly 5 minutes: red
        (60, .now),
        (0, .now),                   // the start itself: live
    ]

    @Test("Transitions at the thresholds", arguments: transitionCases)
    func transitions(secondsBefore: Double, expected: MeetingUrgency) {
        #expect(rules.urgency(start: start, end: end, now: before(secondsBefore)) == expected)
    }

    @Test("Live until the end")
    func live() {
        #expect(rules.urgency(start: start, end: end, now: start.addingTimeInterval(29 * 60)) == .now)
    }

    @Test("Custom thresholds")
    func custom() {
        let r = MeetingUrgencyRules(soonMinutes: 30, nowMinutes: 10)
        #expect(r.urgency(start: start, end: end, now: before(20 * 60)) == .soon)
        #expect(r.urgency(start: start, end: end, now: before(10 * 60)) == .now)
        #expect(r.urgency(start: start, end: end, now: before(31 * 60)) == .calm)
    }

    /// (seconds before the start, expected text)
    static let countdownCases: [(Double, String)] = [
        (14 * 60 + 59, "in 14m"),
        (59, "in 0m"),
        (60 * 60, "in 1h"),
        (125 * 60, "in 2h5m"),
        (631 * 60, "in 10h31m"),
    ]

    @Test("Countdown text", arguments: countdownCases)
    func countdown(secondsBefore: Double, expected: String) {
        #expect(rules.countdown(start: start, end: end, now: before(secondsBefore)) == expected)
    }

    @Test("Countdown while live and after the end")
    func countdownLiveAndPast() {
        #expect(rules.countdown(start: start, end: end, now: start) == "live")
        #expect(rules.countdown(start: start, end: end, now: end) == "now")
    }
}
