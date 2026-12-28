import Foundation


public enum AIUsageReading: Equatable, Sendable {
    public enum Warning: Equatable, Sendable { case normal, low, critical }

    case unavailable
    // An elapsed reset invalidates the previous percentage, but its time
    // and the age of the last reading still explain the stale state.
    case stale(lastRemaining: Double?, age: TimeInterval, resetsAt: Date?)
    case available(remaining: Double, resetsAt: Date?)

    public var warning: Warning? {
        guard case .available(let remaining, _) = self else { return nil }
        if remaining <= 10 { return .critical }
        if remaining <= 30 { return .low }
        return .normal
    }

    /// Round up so a percentage above a warning threshold reads above it.
    /// Reserve 100% for a completely unused window.
    public var percentText: String? {
        let remaining: Double?
        switch self {
        case .unavailable: remaining = nil
        case .stale(let lastRemaining, _, _): remaining = lastRemaining
        case .available(let value, _): remaining = value
        }
        guard let remaining else { return nil }
        let percent = remaining == 100 ? 100 : min(99, Int(ceil(remaining)))
        return "\(percent)%"
    }
}

/// A redacted sample from one provider. Window duration selects the gauge
/// independently of the order in which the producer received the windows.
public struct AIUsageSnapshot: Decodable, Sendable {
    public static let weeklyMinutes = 7 * 24 * 60
    public static let maxAge: TimeInterval = 30 * 60

    private struct Window: Decodable, Sendable {
        let durationMinutes: Int
        let usedPercent: Double
        let resetsAt: TimeInterval?
    }

    private let version: Int
    private let observedAt: TimeInterval
    private let windows: [Window]

    public init(observedAt: TimeInterval, usedPercent: Double, resetsAt: TimeInterval?, durationMinutes: Int = weeklyMinutes) {
        version = 1
        self.observedAt = observedAt
        windows = [Window(durationMinutes: durationMinutes, usedPercent: usedPercent, resetsAt: resetsAt)]
    }

    func hasWindow(minutes: Int) -> Bool {
        windows.contains { $0.durationMinutes == minutes && (0...100).contains($0.usedPercent) }
    }

    public func reading(at now: Date, durationMinutes: Int = Self.weeklyMinutes) -> AIUsageReading {
        guard version == 1, observedAt.isFinite, observedAt > 0,
              let window = windows.first(where: { $0.durationMinutes == durationMinutes }),
              window.usedPercent.isFinite, (0...100).contains(window.usedPercent) else { return .unavailable }
        let age = now.timeIntervalSince1970 - observedAt
        guard age >= -60 else { return .unavailable }
        let reset = window.resetsAt.flatMap { epoch in
            epoch.isFinite && epoch > 0 ? Date(timeIntervalSince1970: epoch) : nil
        }
        let remaining = 100 - window.usedPercent
        if let reset, reset <= now {
            return .stale(lastRemaining: nil, age: max(0, age), resetsAt: reset)
        }
        if age >= Self.maxAge {
            return .stale(lastRemaining: remaining, age: age, resetsAt: reset)
        }
        return .available(remaining: remaining, resetsAt: reset)
    }
}
