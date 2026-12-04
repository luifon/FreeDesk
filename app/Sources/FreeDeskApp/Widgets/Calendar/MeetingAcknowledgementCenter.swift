import Combine
import Foundation
import FreeDeskCore

/// The one acknowledgement state of the app (`MeetingAcknowledgements`):
/// the notch, every Dock calendar tile and the calendar panel read it and
/// write it here, so an acknowledgement on one surface stops the flash on
/// all of them. It is saved to `meeting-acknowledgements.json` after each
/// change and read at start, so it survives a restart; ended occurrences are
/// dropped at every calendar update. Mock mode uses its own file.
@MainActor
final class MeetingAcknowledgementCenter {
    static let shared = MeetingAcknowledgementCenter()

    /// Publishes after every change of `state`.
    let changed = PassthroughSubject<Void, Never>()
    private(set) var state: MeetingAcknowledgements
    private let store: MeetingAcknowledgementStore
    private var subscription: AnyCancellable?

    private init() {
        let paths = FreeDeskPaths.standard
        let url = ProcessInfo.processInfo.environment["FREEDESK_MOCK"] == "1"
            ? paths.supportDirectory.appendingPathComponent("meeting-acknowledgements.mock.json")
            : paths.meetingAcknowledgements
        store = MeetingAcknowledgementStore(url: url)
        state = store.load(now: Date())
        subscription = CalendarService.shared.changes.sink { [weak self] in
            MainActor.assumeIsolated { self?.prune() }
        }
    }

    /// A click on a notch card.
    func acknowledge(_ card: NotchMeetingCard) {
        var s = state
        if s.acknowledge(card) { update(s) }
    }

    /// A click on a row or block of the calendar panel.
    func acknowledge(_ event: CalendarEvent) {
        let service = CalendarService.shared
        var s = state
        if s.acknowledge(event, now: service.now(), rules: service.rules) { update(s) }
    }

    /// A click on a flashing Dock calendar tile: every flashing meeting.
    func acknowledgeFlashing(_ events: [CalendarEvent]) {
        let service = CalendarService.shared
        var s = state
        if s.acknowledgeFlashing(events, now: service.now(), rules: service.rules) { update(s) }
    }

    private func prune() {
        var s = state
        s.prune(now: CalendarService.shared.now())
        if s != state { update(s) }
    }

    private func update(_ s: MeetingAcknowledgements) {
        state = s
        do {
            try store.save(s)
        } catch {
            freedeskLog("meetings: cannot save the acknowledgements: \(error.localizedDescription)")
        }
        changed.send()
    }
}
