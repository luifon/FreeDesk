import Foundation
import Testing
@testable import FreeDeskCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func event(_ id: String, startsIn minutes: Double, length: Double = 30) -> CalendarEvent {
    let s = t0.addingTimeInterval(minutes * 60)
    return CalendarEvent(id: id, title: "Example meeting", start: s, end: s.addingTimeInterval(length * 60), calendar: "Work")
}

@Suite("Meeting acknowledgements shared by every surface")
struct MeetingAcknowledgementTests {
    @Test("A red event can be acknowledged; amber and calm record nothing")
    func onlyRed() {
        var ack = MeetingAcknowledgements()
        let amber = ack.acknowledge(event("a", startsIn: 12), now: t0)
        let calm = ack.acknowledge(event("c", startsIn: 60), now: t0)
        let red = ack.acknowledge(event("r", startsIn: 3), now: t0)
        #expect(!amber && !calm && red)
        #expect(ack.contains("r") && !ack.contains("a"))
    }

    @Test("A card acknowledgement stops the event flash too (one key: the occurrence id)")
    func cardAndEventShareKey() {
        var ack = MeetingAcknowledgements()
        let e = event("m", startsIn: 3)
        let card = NotchMeetingCard(id: "m", title: "Example meeting", calendarName: "Work", color: .fallback,
                                    span: "", countdown: "in 3m", people: nil, urgency: .now, end: e.end)
        #expect(ack.flashes(e, now: t0))
        ack.acknowledge(card)
        #expect(!ack.flashes(e, now: t0))
        #expect(!ack.flashes(card))
    }

    @Test("The tile click acknowledges every flashing event and stops the tile flash")
    func tileClick() {
        let events = [event("live", startsIn: -5), event("soon", startsIn: 4), event("amber", startsIn: 12)]
        var ack = MeetingAcknowledgements()
        #expect(ack.anyFlashes(events, now: t0))
        let first = ack.acknowledgeFlashing(events, now: t0)
        #expect(first)
        #expect(!ack.anyFlashes(events, now: t0))
        #expect(ack.contains("live") && ack.contains("soon") && !ack.contains("amber"))
        // The amber meeting starts flashing when it reaches 5 minutes.
        #expect(ack.anyFlashes(events, now: t0.addingTimeInterval(7 * 60)))
        // A click when nothing flashes records nothing.
        let second = ack.acknowledgeFlashing(events, now: t0)
        #expect(!second)
    }

    @Test("Red stays the state: an acknowledged live event is still red")
    func redStays() {
        var ack = MeetingAcknowledgements()
        let e = event("live", startsIn: -5)
        ack.acknowledge(e, now: t0)
        #expect(EventTimeState.of(e, now: t0) == .now)
        #expect(!ack.flashes(e, now: t0))
    }

    @Test("Kept until the occurrence ends")
    func untilEnd() {
        var ack = MeetingAcknowledgements()
        let e = event("m", startsIn: 3, length: 30)
        ack.acknowledge(e, now: t0)
        ack.prune(now: t0.addingTimeInterval(20 * 60))
        #expect(ack.contains("m"))
        ack.prune(now: e.end)
        #expect(!ack.contains("m"))
    }

    @Test("Store: written and read back across a restart; ended entries left out")
    func storeRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ack-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MeetingAcknowledgementStore(url: dir.appendingPathComponent(MeetingAcknowledgementStore.fileName))
        #expect(store.load(now: t0).entries.isEmpty)
        var ack = MeetingAcknowledgements()
        ack.acknowledge(event("m", startsIn: 3, length: 30), now: t0)
        ack.acknowledge(event("short", startsIn: -9, length: 10), now: t0)
        try store.save(ack)
        let back = store.load(now: t0)
        #expect(back.contains("m") && back.contains("short"))
        #expect(abs(back.entries["m"]!.timeIntervalSince(t0.addingTimeInterval(33 * 60))) < 1)
        let later = store.load(now: t0.addingTimeInterval(2 * 60))   // "short" ended
        #expect(later.contains("m") && !later.contains("short"))
    }

    @Test("Store: invalid JSON, another format and bad dates give no entries")
    func storeBadFiles() {
        #expect(MeetingAcknowledgementStore.decode(Data("not json".utf8), now: t0).entries.isEmpty)
        let other = #"{ "format": "freedesk.meeting-acknowledgements/2", "acknowledged": [{ "id": "m", "end": "2030-01-01T00:00:00Z" }] }"#
        #expect(MeetingAcknowledgementStore.decode(Data(other.utf8), now: t0).entries.isEmpty)
        let bad = #"{ "format": "freedesk.meeting-acknowledgements/1", "acknowledged": [{ "id": "m", "end": "tomorrow" }, { "id": "", "end": "2030-01-01T00:00:00Z" }, { "id": "ok", "end": "2030-01-01T00:00:00Z" }] }"#
        #expect(MeetingAcknowledgementStore.decode(Data(bad.utf8), now: t0).entries.keys.sorted() == ["ok"])
    }
}
