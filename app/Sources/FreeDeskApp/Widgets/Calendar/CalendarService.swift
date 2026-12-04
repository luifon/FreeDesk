import AppKit
import Combine
import EventKit
import FreeDeskCore

/// The one reader of the macOS calendars (EventKit) in FreeDesk. The
/// calendar widget and the notch's meetings page read events through it, so
/// both apply the same rules (`MeetingFilter`, `JoinLinks`, `Invitees`).
///
/// FreeDesk asks for Calendars access only while a feature that uses it is
/// turned on (`usesCalendar` in the configuration); the app delegate sets
/// `inUse`. With `FREEDESK_MOCK=1` the service gives synthetic events
/// (`CalendarMockData`) and never touches EventKit.
///
/// Main thread only.
final class CalendarService {
    static let shared = CalendarService()

    enum Access: Equatable {
        /// No feature that reads the calendar is turned on.
        case notUsed
        /// The request is out (the macOS prompt can be on screen).
        case asking
        case granted
        case denied
    }

    private(set) var access: Access = .notUsed
    /// Publishes after new events, new colors, a change of access, and every
    /// 15 seconds while the calendar is in use (countdowns and urgency
    /// depend on the time).
    let changes = PassthroughSubject<Void, Never>()

    private let store = EKEventStore()
    private var storeObserver: NSObjectProtocol?
    private var tick: Timer?
    private var accessCallbacks: [(Bool) -> Void] = []
    private var cache: [ClosedRange<Date>: [CalendarEvent]] = [:]

    /// Colors from `widgets.calendar.colorsFile`.
    private(set) var colors = CalendarColors()
    private var colorsPath: String?
    private var colorsWatcher: FileWatcher?

    /// Synthetic data (`FREEDESK_MOCK=1`).
    private(set) var mock: CalendarMockData?

    var rules = MeetingUrgencyRules()
    /// The machine's calendar and time zone, following changes to them.
    var days: CalendarDays { CalendarDays(calendar: .autoupdatingCurrent) }

    private init() {}

    // MARK: Use and access

    /// Turns calendar reading on or off. The first time it turns on, FreeDesk
    /// asks for Calendars access.
    func setInUse(_ inUse: Bool) {
        if mock != nil { return }
        if !inUse {
            stopTick()
            if access != .denied { access = .notUsed }
            changes.send()
            return
        }
        switch access {
        case .granted: startTick()
        case .asking, .denied: break
        case .notUsed: requestAccess { _ in }
        }
    }

    /// Asks for full access to events. `done` runs on the main thread with
    /// the result.
    func requestAccess(_ done: @escaping (Bool) -> Void) {
        if mock != nil { done(true); return }
        if access == .granted { done(true); return }
        accessCallbacks.append(done)
        guard access != .asking else { return }
        access = .asking
        changes.send()
        let handler: (Bool, Error?) -> Void = { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error { freedeskLog("calendar: access request failed: \(error.localizedDescription)") }
                self.access = granted ? .granted : .denied
                if granted {
                    self.observeStore()
                    self.startTick()
                } else {
                    freedeskLog("calendar: access denied")
                }
                self.cache.removeAll()
                let callbacks = self.accessCallbacks
                self.accessCallbacks.removeAll()
                callbacks.forEach { $0(granted) }
                self.changes.send()
            }
        }
        store.requestFullAccessToEvents(completion: handler)
    }

    private func observeStore() {
        guard storeObserver == nil else { return }
        storeObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.cache.removeAll()
            self?.changes.send()
        }
    }

    private func startTick() {
        guard tick == nil else { return }
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.changes.send() }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    private func stopTick() {
        tick?.invalidate()
        tick = nil
    }

    /// Switches to synthetic data for `FREEDESK_MOCK=1`.
    func useMock(_ data: CalendarMockData) {
        mock = data
        access = .granted
        colors = data.colors
        startTick()
        changes.send()
    }

    // MARK: Time

    /// The current time. In mock mode the synthetic events are placed
    /// relative to the real clock, so this is the real time too.
    func now() -> Date { Date() }

    // MARK: Events

    /// Meetings that take part of `start..<end`, every copy of a meeting in
    /// several calendars included. Empty without access.
    func events(from start: Date, to end: Date) -> [CalendarEvent] {
        if let mock { return mock.events.filter { $0.start < end && $0.end > start } }
        guard access == .granted, start < end else { return [] }
        let key = start...end
        if let hit = cache[key] { return hit }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate).compactMap(Self.meeting)
        if cache.count > 12 { cache.removeAll() }
        cache[key] = events
        return events
    }

    /// The color of each event calendar as the Calendar app shows it.
    func ownColors() -> [String: HexColor] {
        if let mock { return mock.ownColors }
        guard access == .granted else { return [:] }
        var out: [String: HexColor] = [:]
        for c in store.calendars(for: .event) where out[c.title] == nil {
            if let rgb = Self.rgb(c.cgColor) { out[c.title] = rgb }
        }
        return out
    }

    /// Per-calendar names and colors from `widgets.calendar.calendars`.
    var overrides: [CalendarOverride] = [] {
        didSet { if overrides != oldValue { changes.send() } }
    }

    /// Names and colors of the calendars: configuration, colors file,
    /// calendar's own color.
    func appearance() -> CalendarAppearance {
        CalendarAppearance(file: colors, overrides: mock?.overrides ?? overrides, own: ownColors())
    }

    /// The titles of the event calendars (birthday calendars left out). The
    /// legend lists the calendars named in the configuration or the colors
    /// file that are found here, even in a week without their events.
    func knownCalendarTitles() -> Set<String> {
        if let mock { return Set(mock.ownColors.keys) }
        guard access == .granted else { return [] }
        return Set(store.calendars(for: .event).filter { $0.type != .birthday }.map(\.title))
    }

    // MARK: Colors file

    /// Reads the colors file at `path` (`~` is expanded) and watches it;
    /// `nil` uses the calendars' own colors.
    func setColorsFile(_ path: String?) {
        guard mock == nil, path != colorsPath else { return }
        colorsPath = path
        colorsWatcher?.stop()
        colorsWatcher = nil
        guard let path else {
            colors = CalendarColors()
            changes.send()
            return
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        loadColors(url)
        if FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) {
            let w = FileWatcher(url: url, debounce: 0.2) { [weak self] in
                DispatchQueue.main.async { self?.loadColors(url) }
            }
            w.start()
            colorsWatcher = w
        } else {
            freedeskLog("calendar: the folder of the colors file does not exist; the file is not watched")
        }
    }

    private func loadColors(_ url: URL) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            freedeskLog("calendar: cannot read the colors file: \(error.localizedDescription)")
            colors = CalendarColors()
            changes.send()
            return
        }
        let (parsed, problems) = CalendarColors.parse(data)
        for p in problems.prefix(5) { freedeskLog("calendar: colors file: \(p)") }
        if parsed != colors {
            colors = parsed
            changes.send()
        }
    }

    // MARK: EventKit mapping

    private static func meeting(_ e: EKEvent) -> CalendarEvent? {
        guard let start = e.startDate, let end = e.endDate, let calendar = e.calendar else { return nil }
        let organizer = e.organizer.map(record)
        let attendees = (e.attendees ?? []).map(record)
        let own = Invitees.ownReply(organizer: organizer, attendees: attendees)
        guard MeetingFilter.keeps(isCanceled: e.status == .canceled, isBirthdayCalendar: calendar.type == .birthday,
                                  ownReply: own) else { return nil }
        // calendarItemIdentifier differs per calendar copy; the start
        // separates the occurrences of a repeating event.
        let id = "\(e.calendarItemIdentifier)|\(calendar.calendarIdentifier)|\(Int(start.timeIntervalSince1970))"
        return CalendarEvent(
            id: id, title: e.title ?? "", start: start, end: end, isAllDay: e.isAllDay, calendar: calendar.title,
            location: e.location.flatMap { $0.isEmpty ? nil : $0 },
            joinLink: JoinLinks.find(eventURL: e.url, texts: [e.location, e.notes]),
            attendees: Invitees.list(organizer: organizer, attendees: attendees, calendarTitle: calendar.title),
            ownReply: own, organizerName: e.organizer?.name)
    }

    private static func record(_ p: EKParticipant) -> ParticipantRecord {
        let kind: ParticipantRecord.Kind
        switch p.participantType {
        case .person: kind = .person
        case .room: kind = .room
        case .resource: kind = .resource
        case .group: kind = .group
        default: kind = .unknown
        }
        let reply: InvitationReply?
        switch p.participantStatus {
        case .pending: reply = .pending
        case .accepted: reply = .accepted
        case .declined: reply = .declined
        case .tentative: reply = .tentative
        default: reply = nil
        }
        return ParticipantRecord(name: p.name, url: p.url, isCurrentUser: p.isCurrentUser, kind: kind, reply: reply)
    }

    private static func rgb(_ cg: CGColor?) -> HexColor? {
        guard let cg, let c = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) else { return nil }
        return HexColor(unitRed: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }
}
