import AppKit
import Combine
import EventKit
import FreeDeskCore

/// The one reader of the macOS calendars (EventKit) in FreeDesk. The
/// calendar widget on every Dock and the notch's meetings page read events
/// through it, so all apply the same rules (`MeetingFilter`, `JoinLinks`,
/// `Invitees`) and share one query.
///
/// - Use: the app delegate sets `setInUse` from the configuration
///   (`usesCalendar`). FreeDesk asks for Calendars access only while a
///   feature that uses it is on.
/// - Access: read from macOS (`EKEventStore.authorizationStatus`) at every
///   minute boundary, when FreeDesk becomes active and when a panel opens,
///   so a grant in System Settings after a denial, or a revocation, shows
///   within a minute without a relaunch. A change of access clears every
///   stored event.
/// - Events: one shared window (`CalendarQueryPlan.baseWindow`, whole days
///   around today) is read on a background queue, mapped there, and stored
///   in `CalendarEventCache`. It is read again when the store changes
///   (changes within 0.5 s are combined), at each minute boundary, and when
///   the day changes. Readers take slices of it on the main thread; the panel
///   asks for other weeks and months, which are read the same way.
/// - `FREEDESK_MOCK=1`: synthetic events (`CalendarMockData`), no EventKit.
///
/// The public methods run on the main thread.
final class CalendarService {
    static let shared = CalendarService()

    enum Access: Equatable {
        /// No feature that reads the calendar is turned on.
        case notUsed
        /// Waiting for the answer to the macOS prompt.
        case asking
        case granted
        /// Denied, restricted, or write-only access.
        case denied
    }

    /// Publishes after new events, new colors, a change of access, and at
    /// every minute boundary while the calendar is in use (countdowns and
    /// urgency depend on the time).
    let changes = PassthroughSubject<Void, Never>()

    private let store = EKEventStore()
    /// Background queue for EventKit reads and the mapping of events.
    private let queue = DispatchQueue(label: "dev.freedesk.calendar", qos: .userInitiated)

    private(set) var inUse = false
    private var authorization = EKEventStore.authorizationStatus(for: .event)
    private var requesting = false
    private var observers: [NSObjectProtocol] = []
    private var tick: Timer?
    private var storeChangeWork: DispatchWorkItem?

    private var cache = CalendarEventCache()
    /// The shared window of the day the cache was filled for.
    private var baseRange: DayRange?
    /// Ranges being read now.
    private var pending: Set<DayRange> = []
    /// Increased whenever stored events become invalid; a read that started
    /// before is dropped.
    private var generation = 0
    /// Calendar titles and own colors, read with the shared window.
    private var metadata = Metadata()
    /// The next timed meeting of a shown calendar after the shared window,
    /// read only when the window has none (a long break). Read through
    /// `nextMeeting(now:)`.
    private var meetingAfterWindow: CalendarEvent?

    /// The next timed meeting of a shown calendar that has not ended at
    /// `now`, from the whole shared window (beyond the tile's 14-day slice),
    /// else the one read after it (`CalendarVisibility.nextMeeting`).
    func nextMeeting(now: Date) -> CalendarEvent? {
        if let mock {
            return CalendarVisibility.nextMeeting(windowEvents: mock.events, afterWindow: nil, hidden: hidden, now: now)
        }
        guard access == .granted, let base = baseRange, base.end > now else { return nil }
        let window = cache.events(from: now, to: base.end) ?? []
        return CalendarVisibility.nextMeeting(windowEvents: window, afterWindow: meetingAfterWindow, hidden: hidden, now: now)
    }

    private struct Metadata {
        var ownColors: [String: HexColor] = [:]
        var titles: Set<String> = []
    }

    /// Colors from `widgets.calendar.colorsFile`.
    private(set) var colors = CalendarColors()
    private var colorsPath: String?
    private var colorsWatcher: FileWatcher?

    /// Per-calendar names and colors from `widgets.calendar.calendars`.
    var overrides: [CalendarOverride] = [] {
        didSet { if overrides != oldValue { changes.send() } }
    }

    /// The titles of the hidden calendars (`widgets.calendar.calendars.<title>
    /// .hidden`), also with mock data. Every reader below leaves their events
    /// out (`CalendarVisibility`); this is the one place they are filtered.
    /// The stored events are kept and filtered again at once (nothing is
    /// cleared, so nothing blinks); the shared window is read again in the
    /// background only to search for the next meeting after it among the
    /// shown calendars.
    var hidden: Set<String> = [] {
        didSet {
            guard hidden != oldValue else { return }
            changes.send()
            if mock == nil, access == .granted { refreshBase() }
        }
    }

    /// Applies `widgets.calendar` from the configuration. The app delegate
    /// calls it for every configuration, whether or not a workspace shows the
    /// calendar tile, so the notch uses the same names, colors and hidden
    /// calendars as the tile. With synthetic data (`mock`) only the hidden
    /// calendars apply; names and colors come from `CalendarMockData`.
    func configure(_ settings: CalendarSettings, mock: Bool) {
        hidden = settings.hiddenTitles
        guard !mock else { return }
        setColorsFile(settings.colorsFile)
        overrides = settings.calendars
    }

    /// Synthetic data (`FREEDESK_MOCK=1`).
    private(set) var mock: CalendarMockData?

    var rules = MeetingUrgencyRules()
    /// The machine's calendar and time zone, following changes to them.
    var days: CalendarDays { CalendarDays(calendar: .autoupdatingCurrent) }
    private var plan: CalendarQueryPlan { CalendarQueryPlan(days: days) }

    private init() {}

    // MARK: Use and access

    /// The state the tile, the panel and the notch show.
    var access: Access {
        if mock != nil { return .granted }
        guard inUse else { return .notUsed }
        switch authorization {
        case .fullAccess: return .granted
        case .notDetermined: return .asking
        default: return requesting ? .asking : .denied
        }
    }

    /// Turns calendar reading on or off. Turning it on asks for access when
    /// macOS has not been asked yet; turning it off stops the tick and the
    /// observers and drops every stored event.
    func setInUse(_ on: Bool) {
        guard mock == nil, on != inUse else { if on { recheckAccess() }; return }
        inUse = on
        if on {
            startObserving()
            startTick()
            recheckAccess()
            if authorization == .notDetermined { requestAccess() }
            refreshBase()
        } else {
            stopTick()
            stopObserving()
            invalidate()
        }
        changes.send()
    }

    /// Reads the access state from macOS again. A change clears the stored
    /// events and, with access, starts a new read.
    func recheckAccess() {
        guard mock == nil, inUse else { return }
        let now = EKEventStore.authorizationStatus(for: .event)
        guard now != authorization else { return }
        freedeskLog("calendar: access changed to \(Self.name(now))")
        authorization = now
        invalidate()
        if now == .fullAccess { refreshBase() }
        changes.send()
    }

    private func requestAccess() {
        guard !requesting else { return }
        requesting = true
        changes.send()
        store.requestFullAccessToEvents { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error { freedeskLog("calendar: access request failed: \(error.localizedDescription)") }
                self.requesting = false
                // The answer applies only while a feature still uses the
                // calendar; recheckAccess reads the result from macOS.
                if self.inUse { self.recheckAccess() } else { self.authorization = EKEventStore.authorizationStatus(for: .event) }
                self.changes.send()
            }
        }
    }

    private static func name(_ s: EKAuthorizationStatus) -> String {
        switch s {
        case .fullAccess: return "full access"
        case .notDetermined: return "not asked"
        case .writeOnly: return "write only"
        case .denied: return "denied"
        case .restricted: return "restricted"
        @unknown default: return "unknown"
        }
    }

    private func startObserving() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.storeChanged()
        })
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.recheckAccess()
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.minuteTick()
        })
    }

    private func stopObserving() {
        for o in observers {
            NotificationCenter.default.removeObserver(o)
            NSWorkspace.shared.notificationCenter.removeObserver(o)
        }
        observers.removeAll()
    }

    /// Store changes often come in bursts (a sync of several calendars):
    /// one read 0.5 s after the last of them.
    private func storeChanged() {
        storeChangeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.invalidate()
            self.refreshBase()
        }
        storeChangeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    /// A timer at each minute boundary (the countdowns change then).
    private func startTick() {
        guard tick == nil else { return }
        let next = (Date().timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60
        let t = Timer(fire: Date(timeIntervalSinceReferenceDate: next + 0.05), interval: 60, repeats: true) { [weak self] _ in
            self?.minuteTick()
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    private func stopTick() {
        tick?.invalidate()
        tick = nil
    }

    private func minuteTick() {
        recheckAccess()
        refreshBase()
        changes.send()
    }

    /// Drops every stored event and the metadata.
    private func invalidate() {
        generation += 1
        cache.removeAll()
        pending.removeAll()
        baseRange = nil
        metadata = Metadata()
        meetingAfterWindow = nil
    }

    /// Switches to synthetic data for `FREEDESK_MOCK=1`, once: the notch and
    /// the calendar widget share it. `FREEDESK_MOCK_CALENDAR` sets the time
    /// of the next meeting (`CalendarMockData.Scenario`).
    ///
    /// `FREEDESK_MOCK_CALENDAR=steps` (for a recorded demo) starts with the
    /// next meeting in 2 hours; each SIGUSR1 (`pkill -USR1 -x FreeDesk`)
    /// moves it to the next of `CalendarMockData.Scenario.steps` (12
    /// minutes: amber; 3 minutes: red with the notch flash; started), and
    /// after the last one back to the first.
    func useMockFromEnvironment() {
        guard mock == nil else { return }
        let raw = ProcessInfo.processInfo.environment["FREEDESK_MOCK_CALENDAR"] ?? ""
        if raw == "steps" {
            useMock(CalendarMockData.make(now: now(), scenario: CalendarMockData.Scenario.steps[0], days: days))
            startStepSignal()
            return
        }
        let scenario = CalendarMockData.Scenario(rawValue: raw) ?? .twelveMinutes
        useMock(CalendarMockData.make(now: now(), scenario: scenario, days: days))
    }

    private var stepIndex = 0
    private var stepSignal: DispatchSourceSignal?

    private func startStepSignal() {
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            self?.nextStep()
        }
        source.resume()
        stepSignal = source
    }

    private func nextStep() {
        let steps = CalendarMockData.Scenario.steps
        stepIndex = (stepIndex + 1) % steps.count
        freedeskLog("calendar: mock step \(steps[stepIndex].rawValue)")
        useMock(CalendarMockData.make(now: now(), scenario: steps[stepIndex], days: days))
    }

    /// Switches to synthetic data for `FREEDESK_MOCK=1`.
    func useMock(_ data: CalendarMockData) {
        mock = data
        colors = data.colors
        inUse = true
        startTick()
        changes.send()
    }

    // MARK: Time

    /// The current time. In mock mode the synthetic events are placed
    /// relative to the real clock, so this is the real time too.
    func now() -> Date { Date() }

    // MARK: Events

    /// Meetings that take part of `start..<end`, every copy of a meeting in
    /// several calendars included. Answers from the stored events; a range
    /// not read yet gives an empty list now and a `changes` signal when its
    /// events arrive.
    /// Events of hidden calendars are left out.
    func events(from start: Date, to end: Date) -> [CalendarEvent] {
        if let mock {
            return CalendarVisibility.visible(mock.events.filter { $0.start < end && $0.end > start }, hidden: hidden)
        }
        guard access == .granted, start < end else { return [] }
        let base = plan.baseWindow(now: now())
        if base != baseRange { refreshBase() }
        if let hit = cache.events(from: start, to: end) { return CalendarVisibility.visible(hit, hidden: hidden) }
        if !base.contains(start, end) { read(plan.aligned(start, end), isBase: false) }
        return []
    }

    /// Reads the shared window for today (again).
    private func refreshBase() {
        guard mock == nil, access == .granted else { return }
        let base = plan.baseWindow(now: now())
        if let old = baseRange, old != base { cache.drop(old) }
        baseRange = base
        read(base, isBase: true)
    }

    /// Reads `range` on the background queue and stores the result.
    private func read(_ range: DayRange, isBase: Bool) {
        guard !pending.contains(range) else { return }
        pending.insert(range)
        let gen = generation
        let store = store
        let after = range.end
        let hidden = hidden
        queue.async { [weak self] in
            let predicate = store.predicateForEvents(withStart: range.start, end: range.end, calendars: nil)
            let events = store.events(matching: predicate).compactMap(Self.meeting)
            var meta: Metadata?
            var later: CalendarEvent?
            if isBase {
                meta = Self.readMetadata(store)
                // The next meeting of a shown calendar after the window, when
                // the window has none (a hidden meeting does not count).
                if CalendarVisibility.needsSearchAfterWindow(events, hidden: hidden, now: Date()) {
                    later = Self.firstMeeting(store, after: after, hidden: hidden)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending.remove(range)
                guard gen == self.generation else { return }
                self.cache.store(events, for: range, keep: self.baseRange)
                if let meta { self.metadata = meta }
                if isBase { self.meetingAfterWindow = later }
                self.changes.send()
                // The hidden calendars changed while this read ran: search
                // after the window again with the new list.
                if isBase && hidden != self.hidden { self.refreshBase() }
            }
        }
    }

    /// The first timed meeting within a year after `start`, read in 60-day
    /// steps (background queue).
    private static func firstMeeting(_ store: EKEventStore, after start: Date, hidden: Set<String>) -> CalendarEvent? {
        var s = start
        for _ in 0..<6 {
            let e = s.addingTimeInterval(60 * 86400)
            let all = store.events(matching: store.predicateForEvents(withStart: s, end: e, calendars: nil)).compactMap(meeting)
            let found = CalendarVisibility.visible(all, hidden: hidden).filter { !$0.isAllDay && $0.start >= start }
                .sorted(by: CalendarSelection.order)
            if let first = found.first { return first }
            s = e
        }
        return nil
    }

    private static func readMetadata(_ store: EKEventStore) -> Metadata {
        var m = Metadata()
        for c in store.calendars(for: .event) where c.type != .birthday {
            m.titles.insert(c.title)
            if m.ownColors[c.title] == nil, let rgb = rgb(c.cgColor) { m.ownColors[c.title] = rgb }
        }
        return m
    }

    /// The color of each event calendar as the Calendar app shows it.
    func ownColors() -> [String: HexColor] {
        if let mock { return mock.ownColors }
        return access == .granted ? metadata.ownColors : [:]
    }

    /// Names and colors of the calendars: configuration, colors file,
    /// calendar's own color.
    func appearance() -> CalendarAppearance {
        CalendarAppearance(file: colors, overrides: mock?.overrides ?? overrides, own: ownColors())
    }

    /// The titles of the event calendars (birthday calendars left out). The
    /// legend lists the calendars named in the configuration or the colors
    /// file that are found here, even in a week without their events.
    /// Hidden calendars are left out.
    func knownCalendarTitles() -> Set<String> {
        allCalendarTitles().subtracting(hidden)
    }

    /// Every event calendar title macOS reports (the mock calendars with
    /// mock data), the hidden ones included: the list in Settings › Widgets
    /// › Calendar, where hidden calendars are shown again.
    func allCalendarTitles() -> Set<String> {
        if let mock { return Set(mock.ownColors.keys) }
        return access == .granted ? metadata.titles : []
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
        // The messages name entries by position only (no calendar titles).
        let (parsed, problems) = CalendarColors.parse(data)
        for p in problems.prefix(5) { freedeskLog("calendar: colors file: \(p)") }
        if parsed != colors {
            colors = parsed
            changes.send()
        }
    }

    // MARK: EventKit mapping (background queue)

    private static func meeting(_ e: EKEvent) -> CalendarEvent? {
        guard let start = e.startDate, let end = e.endDate, let calendar = e.calendar else { return nil }
        let organizer = e.organizer.map(record)
        let attendees = (e.attendees ?? []).map(record)
        guard MeetingFilter.keeps(isCanceled: e.status == .canceled, isBirthdayCalendar: calendar.type == .birthday,
                                  currentUserDeclined: MeetingFilter.currentUserDeclined(attendees)) else { return nil }
        // calendarItemIdentifier differs per calendar copy; the start
        // separates the occurrences of a repeating event.
        let id = "\(e.calendarItemIdentifier)|\(calendar.calendarIdentifier)|\(Int(start.timeIntervalSince1970))"
        return CalendarEvent(
            id: id, title: e.title ?? "", start: start, end: end, isAllDay: e.isAllDay, calendar: calendar.title,
            location: e.location.flatMap { $0.isEmpty ? nil : $0 },
            joinLink: JoinLinks.find(eventURL: e.url, texts: [e.location, e.notes]),
            attendees: Invitees.list(organizer: organizer, attendees: attendees, calendarTitle: calendar.title),
            ownReply: Invitees.ownReply(organizer: organizer, attendees: attendees), organizerName: e.organizer?.name)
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
