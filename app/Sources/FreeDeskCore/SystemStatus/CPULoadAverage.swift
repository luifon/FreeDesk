import Foundation

/// The cumulative CPU tick counters of the whole machine (all cores), as
/// `host_statistics(HOST_CPU_LOAD_INFO)` returns them. Each counter only
/// grows and wraps at `UInt32.max`.
public struct CPUTicks: Equatable, Sendable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// CPU use averaged over a time window (60 seconds for the system status
/// widget), from tick samples taken every few seconds.
///
/// The average over the window is the busy ticks divided by all ticks
/// between the oldest sample in the window and the newest sample. This is
/// the exact average of the window, not an average of short-interval
/// percentages, so a missed or late sample does not change the result.
///
/// Times are monotonic seconds (`ProcessInfo.systemUptime`), so a change of
/// the wall clock does not change the window.
public struct CPULoadAverage: Sendable {
    /// The length of the average, in seconds.
    public let window: TimeInterval
    /// A sample this much older than the window is still used as the start
    /// of the window; it covers timer jitter (a 5-second timer that fires a
    /// few milliseconds late).
    public let tolerance: TimeInterval

    private var samples: [(time: TimeInterval, ticks: CPUTicks)] = []

    public init(window: TimeInterval = 60, tolerance: TimeInterval = 2.5) {
        self.window = window
        self.tolerance = tolerance
    }

    /// Adds a sample taken at `time` (monotonic seconds). A time that is not
    /// after the previous sample starts a new series (the counters cannot be
    /// compared then).
    public mutating func add(_ ticks: CPUTicks, at time: TimeInterval) {
        if let last = samples.last, time <= last.time {
            samples.removeAll()
        }
        samples.append((time, ticks))
        // Keep the samples not older than `window` plus `tolerance`; the
        // oldest one kept is the start of the window.
        let start = time - window - tolerance
        if let firstInside = samples.firstIndex(where: { $0.time >= start }), firstInside > 0 {
            samples.removeFirst(firstInside)
        }
    }

    /// CPU use in percent (0–100) over the window, or `nil` until there are
    /// two samples or when no tick passed between them.
    public var percent: Double? {
        guard let first = samples.first, let last = samples.last, samples.count >= 2 else { return nil }
        let busy = Double(last.ticks.user &- first.ticks.user)
            + Double(last.ticks.system &- first.ticks.system)
            + Double(last.ticks.nice &- first.ticks.nice)
        let idle = Double(last.ticks.idle &- first.ticks.idle)
        let total = busy + idle
        guard total > 0 else { return nil }
        return min(100, max(0, busy / total * 100))
    }

    /// The seconds the current average covers. Shorter than `window` during
    /// the first minute after the start.
    public var coveredSeconds: TimeInterval {
        guard let first = samples.first, let last = samples.last else { return 0 }
        return last.time - first.time
    }

    /// True when the average covers the whole window.
    public var isComplete: Bool { coveredSeconds >= window - tolerance }
}
