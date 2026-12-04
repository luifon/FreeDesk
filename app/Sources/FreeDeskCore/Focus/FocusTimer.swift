import Foundation

/// The phases of the focus timer (W4). The cycle is the one of the Home
/// focus timer: focus, then a short break, and a long break instead of the
/// short one after every `longEvery`-th focus phase finished on the same day.
public enum FocusPhase: String, Codable, Sendable, CaseIterable {
    case focus
    case short
    case long

    /// The name shown on the tile, in the panel and in the notification.
    public var name: String {
        switch self {
        case .focus: return "Focus"
        case .short: return "Break"
        case .long: return "Long break"
        }
    }

    public var isBreak: Bool { self != .focus }
}

/// The phase lengths in seconds and the long-break rule, made from
/// `widgets.focus` in `config.json`.
public struct FocusCycle: Equatable, Sendable {
    public var focus: TimeInterval
    public var short: TimeInterval
    public var long: TimeInterval
    /// A long break follows every `longEvery`-th focus phase of the day.
    public var longEvery: Int
    /// The configured minutes, for display.
    public var settings: FocusSettings
    /// The length of one configured minute in seconds: 60, or less with the
    /// test setting `FREEDESK_MOCK_FOCUS_MINUTE_SECONDS`.
    public var secondsPerMinute: TimeInterval

    /// The longest phase FreeDesk accepts, in seconds: the configuration
    /// allows at most 240 minutes. Saved values above it are rejected.
    public static let maxLength: TimeInterval = 240 * 60

    public init(settings: FocusSettings, secondsPerMinute: TimeInterval = 60) {
        self.settings = settings
        self.secondsPerMinute = secondsPerMinute
        focus = TimeInterval(max(1, settings.focus)) * secondsPerMinute
        short = TimeInterval(max(1, settings.short)) * secondsPerMinute
        long = TimeInterval(max(1, settings.long)) * secondsPerMinute
        longEvery = max(1, settings.longEvery)
    }

    public func length(_ phase: FocusPhase) -> TimeInterval {
        switch phase {
        case .focus: return focus
        case .short: return short
        case .long: return long
        }
    }
}

/// The saved state of the focus timer (`focus.json`). The timer runs when
/// `endsAt` is set; it is stopped (not started yet, paused, or waiting for
/// Start after a phase ended) when `endsAt` is nil, and `left` holds the
/// remaining time. Because the state holds the end time and not a counter, a
/// running phase continues while FreeDesk is not running.
public struct FocusTimerState: Equatable, Sendable {
    public var phase: FocusPhase
    /// The moment the running phase ends; nil while stopped.
    public var endsAt: Date?
    /// The remaining time while stopped, in seconds.
    public var left: TimeInterval
    /// The full length of the current phase when it was set up. A stopped
    /// phase with `left == length` has not been started; it takes a new
    /// configured length at once.
    public var length: TimeInterval
    /// Focus phases finished on `day`.
    public var done: Int
    /// The local calendar day of `done`, `yyyy-MM-dd`.
    public var day: String

    public init(phase: FocusPhase, endsAt: Date?, left: TimeInterval, length: TimeInterval, done: Int, day: String) {
        self.phase = phase
        self.endsAt = endsAt
        self.left = left
        self.length = length
        self.done = done
        self.day = day
    }

    public var isRunning: Bool { endsAt != nil }

    /// The phase is stopped and has not been started.
    public var isUntouched: Bool { endsAt == nil && left == length }

    /// The remaining time at `now`, never below zero.
    public func remaining(at now: Date) -> TimeInterval {
        guard let endsAt else { return max(0, left) }
        return max(0, endsAt.timeIntervalSince(now))
    }
}

/// A phase that reached its end. FreeDesk shows a notification and plays a
/// sound for it.
public struct FocusPhaseEnd: Equatable, Sendable {
    public var ended: FocusPhase
    public var endedAt: Date
    public var next: FocusPhase
    public var nextLength: TimeInterval
    /// Focus phases finished on the day of `endedAt`, this one included.
    public var doneThatDay: Int
}

/// A button or quick action of the focus timer.
public enum FocusControl: Sendable {
    case start
    case pause
    case reset
    case skipBreak
}

/// The rules of the focus timer. Every function is pure: it takes a state
/// and returns the new state. `FocusWidget` keeps the state, saves it after
/// each change, and calls `update` every second while the timer runs.
public enum FocusTimer {
    /// The local calendar day of `date` as `yyyy-MM-dd`.
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// A focus phase of full length, stopped, with no sessions finished.
    public static func initial(cycle: FocusCycle, day: String) -> FocusTimerState {
        FocusTimerState(phase: .focus, endsAt: nil, left: cycle.focus, length: cycle.focus, done: 0, day: day)
    }

    /// Start: the phase runs from the remaining time. No change when it runs.
    public static func start(_ s: FocusTimerState, now: Date) -> FocusTimerState {
        guard !s.isRunning else { return s }
        var r = s
        r.endsAt = now.addingTimeInterval(s.left)
        return r
    }

    /// Pause: the phase stops and keeps its remaining time. No change when
    /// it is stopped.
    public static func pause(_ s: FocusTimerState, now: Date) -> FocusTimerState {
        guard s.isRunning else { return s }
        var r = s
        r.left = s.remaining(at: now)
        r.endsAt = nil
        return r
    }

    /// Reset: the current phase stops at its full configured length.
    public static func reset(_ s: FocusTimerState, cycle: FocusCycle) -> FocusTimerState {
        var r = s
        r.endsAt = nil
        r.length = cycle.length(s.phase)
        r.left = r.length
        return r
    }

    /// Skip break: a break is left without waiting for its end; the focus
    /// phase that follows waits for Start. No change during a focus phase.
    public static func skipBreak(_ s: FocusTimerState, cycle: FocusCycle) -> FocusTimerState {
        guard s.phase.isBreak else { return s }
        return next(s, counted: false, cycle: cycle)
    }

    /// The phase after the current one, stopped at its full length. A focus
    /// phase that is `counted` (it reached its end) adds one to `done`, and
    /// the break after it is long when `done` is a multiple of `longEvery`.
    /// After any break comes a focus phase.
    public static func next(_ s: FocusTimerState, counted: Bool, cycle: FocusCycle) -> FocusTimerState {
        var r = s
        r.endsAt = nil
        if s.phase.isBreak {
            r.phase = .focus
        } else {
            if counted { r.done += 1 }
            r.phase = counted && r.done % cycle.longEvery == 0 ? .long : .short
        }
        r.length = cycle.length(r.phase)
        r.left = r.length
        return r
    }

    /// A control pressed at `now`. The state is first brought to `now`
    /// (`update`). When that ends the running phase, the control is not
    /// applied: it was aimed at a phase that has already ended, and the
    /// end is returned so that it is reported and counted. Without this, a
    /// Pause or Reset pressed after the end time, before the timer event
    /// ran, would stop the phase at 00:00 and lose the finished session.
    public static func apply(_ control: FocusControl, to s: FocusTimerState, now: Date, cycle: FocusCycle,
                             calendar: Calendar = .current) -> (state: FocusTimerState, end: FocusPhaseEnd?) {
        let (current, end) = update(s, now: now, cycle: cycle, calendar: calendar)
        if end != nil { return (current, end) }
        switch control {
        case .start: return (start(current, now: now), nil)
        case .pause: return (pause(current, now: now), nil)
        case .reset: return (reset(current, cycle: cycle), nil)
        case .skipBreak: return (skipBreak(current, cycle: cycle), nil)
        }
    }

    /// Brings the state to `now`:
    ///
    /// 1. A running phase whose end time has passed ends: the next phase is
    ///    set up and waits for Start, and the end is returned. A focus phase
    ///    counts on the calendar day of its end time, also when FreeDesk was
    ///    not running at that moment.
    /// 2. On a new calendar day the count starts again at zero.
    /// 3. A stopped phase that has not been started takes the configured
    ///    length (after a change in Settings or of the test setting).
    public static func update(_ s: FocusTimerState, now: Date, cycle: FocusCycle,
                              calendar: Calendar = .current) -> (state: FocusTimerState, end: FocusPhaseEnd?) {
        var r = s
        var end: FocusPhaseEnd?
        if let endsAt = s.endsAt, endsAt <= now {
            let endDay = dayKey(endsAt, calendar: calendar)
            if r.day != endDay {
                r.done = 0
                r.day = endDay
            }
            r = next(r, counted: true, cycle: cycle)
            end = FocusPhaseEnd(ended: s.phase, endedAt: endsAt, next: r.phase, nextLength: r.length, doneThatDay: r.done)
        }
        let today = dayKey(now, calendar: calendar)
        if r.day != today {
            r.done = 0
            r.day = today
        }
        if r.isUntouched && r.length != cycle.length(r.phase) {
            r.length = cycle.length(r.phase)
            r.left = r.length
        }
        return (r, end)
    }

    /// The moment after `now` at which `update` can change the state or the
    /// shown time: the next whole second of the remaining time while the
    /// timer runs, and the next local midnight (the count starts again) in
    /// every state.
    public static func nextUpdate(_ s: FocusTimerState, now: Date, calendar: Calendar = .current) -> Date {
        let midnight = calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0),
                                         matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
        guard let endsAt = s.endsAt else { return midnight }
        let remaining = endsAt.timeIntervalSince(now)
        guard remaining > 0 else { return now }
        // The shown time is the remaining time rounded up to whole seconds;
        // it changes when the remaining time passes a whole number.
        var step = remaining - floor(remaining)
        if step < 0.001 { step = 1 }
        return min(midnight, now.addingTimeInterval(step))
    }
}

/// The texts of the focus timer.
public enum FocusText {
    /// `mm:ss` of a remaining time, rounded up to whole seconds, as in the
    /// approved mock (`25:00`, `04:59`). Phases of 100 minutes or more show
    /// three minute digits. Values above `FocusCycle.maxLength` show as
    /// that length.
    public static func clock(_ seconds: TimeInterval) -> String {
        // Clamped before the conversion to Int, which stops the program for
        // a value out of range (NaN, infinity, 1e20).
        let bounded = seconds.isFinite ? min(max(0, seconds), FocusCycle.maxLength) : 0
        let total = Int(bounded.rounded(.up))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// `1 done today`, `3 done today`.
    public static func doneToday(_ done: Int) -> String { "\(done) done today" }

    /// `25 / 5 / 15 min · long break after every 4th`; with the test
    /// setting the length of one minute is added.
    public static func cycle(_ cycle: FocusCycle) -> String {
        let s = cycle.settings
        var text = "\(s.focus) / \(s.short) / \(s.long) min · long break after every \(ordinal(cycle.longEvery))"
        if cycle.secondsPerMinute != 60 {
            text += " (test: 1 min = \(Int(cycle.secondsPerMinute)) s)"
        }
        return text
    }

    static func ordinal(_ n: Int) -> String {
        let suffix: String
        switch (n % 10, n % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }

    /// The notification for a phase end. When the phase ended more than a
    /// minute before `now` (FreeDesk was not running or the Mac was asleep),
    /// the title gives the end time. The count of the day is left out when
    /// the phase ended on an earlier day.
    public static func notification(_ end: FocusPhaseEnd, now: Date,
                                    calendar: Calendar = .current) -> (title: String, body: String) {
        var title = end.ended == .focus ? "Focus session finished" : "\(end.ended.name) finished"
        if now.timeIntervalSince(end.endedAt) > 60 {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = calendar.timeZone
            f.dateFormat = "HH:mm"
            title += " at \(f.string(from: end.endedAt))"
        }
        var body = "Next: \(end.next.name), \(clock(end.nextLength)). It starts when you press Start."
        if end.ended == .focus && FocusTimer.dayKey(end.endedAt, calendar: calendar) == FocusTimer.dayKey(now, calendar: calendar) {
            body += " \(end.doneThatDay) done today."
        }
        return (title, body)
    }
}
