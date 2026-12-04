import AppKit
import Combine
import FreeDeskCore

/// One meeting.
struct Meeting {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let sender: String
}

/// A meeting rendered as a card in the expanded panel.
struct MeetingCard {
    let id: String
    let title: String
    let time: String        // "10:00 – 10:30 · in 14m"
    let sender: String
    let urgency: Urgency
}

/// What the collapsed band shows.
struct BandState {
    let left: String
    let right: String
    let urgency: Urgency
}

/// The notch's meetings: the next meetings and the collapsed band, read
/// through `CalendarService` (the reader the calendar widget uses too). The
/// color thresholds and the countdown text come from `MeetingUrgencyRules`
/// in FreeDeskCore.
final class MeetingSource {
    private let service = CalendarService.shared
    private var subscription: AnyCancellable?

    var rules = MeetingUrgencyRules()

    private lazy var hm: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()

    func requestAccess(_ done: @escaping (Bool) -> Void) {
        service.requestAccess(done)
    }

    /// `block` runs on the main thread after every change the service
    /// publishes (events, colors, access, the 15-second tick).
    func observeChanges(_ block: @escaping () -> Void) {
        subscription = service.changes.sink { block() }
    }

    /// The next `limit` meetings: upcoming or currently running, within 18h,
    /// skipping all-day events.
    func nextMeetings(limit: Int = 3, now: Date = Date()) -> [Meeting] {
        guard let end = Calendar.current.date(byAdding: .hour, value: 18, to: now) else { return [] }
        return service.events(from: now.addingTimeInterval(-3600), to: end)
            .filter { !$0.isAllDay && $0.end > now }
            .sorted(by: CalendarSelection.order)
            .prefix(limit)
            .map { Meeting(id: $0.id, title: $0.displayTitle, start: $0.start, end: $0.end, sender: $0.organizerName ?? "") }
    }

    func nextMeeting(now: Date = Date()) -> Meeting? {
        nextMeetings(limit: 1, now: now).first
    }

    func urgency(for m: Meeting, now: Date = Date()) -> Urgency {
        rules.urgency(start: m.start, end: m.end, now: now)
    }

    /// Cards for the expanded meeting page.
    func meetingCards(now: Date = Date()) -> [MeetingCard] {
        nextMeetings(now: now).map { m in
            MeetingCard(id: m.id,
                        title: m.title,
                        time: "\(hm.string(from: m.start)) – \(hm.string(from: m.end)) · \(countdown(m, now: now))",
                        sender: m.sender,
                        urgency: urgency(for: m, now: now))
        }
    }

    /// What the collapsed band shows (the single next meeting).
    func snapshot(now: Date = Date()) -> BandState {
        guard let m = nextMeeting(now: now) else {
            return BandState(left: "No meetings", right: "", urgency: .calm)
        }
        return BandState(left: shortTitle(m.title), right: countdown(m, now: now), urgency: urgency(for: m, now: now))
    }

    private func countdown(_ m: Meeting, now: Date) -> String {
        rules.countdown(start: m.start, end: m.end, now: now)
    }

    private func shortTitle(_ s: String, max: Int = 16) -> String {
        s.count <= max ? s : String(s.prefix(max - 1)) + "…"
    }
}
