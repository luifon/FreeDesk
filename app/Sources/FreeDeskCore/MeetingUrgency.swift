import Foundation

/// How close a meeting is. It sets the color of the notch bar and of the
/// meeting cards: calm = blue (far), soon = amber, now = red.
public enum MeetingUrgency: Sendable, Equatable {
    /// More than `soonMinutes` before the start.
    case calm
    /// `soonMinutes` or less before the start, and more than `nowMinutes`.
    case soon
    /// `nowMinutes` or less before the start, or the meeting is live.
    case now
}

/// The thresholds the operator agreed on for meetings: amber at 15 minutes
/// or less, red at 5 minutes or less and while the meeting is live.
public struct MeetingUrgencyRules: Sendable, Equatable {
    public var soonMinutes: Double
    public var nowMinutes: Double

    public init(soonMinutes: Double = 15, nowMinutes: Double = 5) {
        self.soonMinutes = soonMinutes
        self.nowMinutes = nowMinutes
    }

    /// The urgency of a meeting from `start` to `end` at the time `now`.
    /// A threshold is inclusive: exactly 15 minutes before the start is
    /// `.soon`, exactly 5 minutes before is `.now`. A start in the past also
    /// gives `.now`; the meeting list drops meetings that have ended.
    public func urgency(start: Date, end: Date, now: Date) -> MeetingUrgency {
        if now >= start && now < end { return .now }   // live
        let minutes = start.timeIntervalSince(now) / 60
        if minutes <= nowMinutes { return .now }
        if minutes <= soonMinutes { return .soon }
        return .calm
    }

    /// The countdown text in the notch bar and on the cards: "live" while the
    /// meeting runs, "now" when the start has passed, otherwise "in 14m",
    /// "in 2h" or "in 2h5m". Minutes are rounded down.
    public func countdown(start: Date, end: Date, now: Date) -> String {
        if now >= start && now < end { return "live" }
        let seconds = Int(start.timeIntervalSince(now))
        if seconds <= 0 { return "now" }
        let minutes = seconds / 60
        if minutes < 60 { return "in \(minutes)m" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "in \(hours)h" : "in \(hours)h\(rest)m"
    }
}
