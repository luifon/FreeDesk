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

/// CPU use averaged over the last `window` seconds (60 for the system status
/// widget), from tick samples taken every few seconds.
///
/// The average is the busy ticks divided by all ticks from the start of the
/// window to the newest sample. The start of the window rarely falls on a
/// sample, so the counters at that time are estimated: the samples before
/// and after the start are kept, and the ticks of the interval between them
/// are divided in proportion to the time on each side of the start (the load
/// is taken as even inside that one interval). A late or missed sample
/// therefore changes only how exact that estimate is; the average still
/// covers exactly the window and is weighted by real elapsed time.
///
/// Until a sample at or before the start of the window exists (the first
/// minute, or after `reset`), the average covers the time since the first
/// sample, and `coveredSeconds` says how long that is.
///
/// Times are monotonic seconds (`ProcessInfo.systemUptime`), so a change of
/// the wall clock does not change the window.
public struct CPULoadAverage: Sendable {
    /// The length of the average, in seconds.
    public let window: TimeInterval

    private struct Sample: Sendable {
        var time: TimeInterval
        var ticks: CPUTicks
    }
    private var samples: [Sample] = []

    public init(window: TimeInterval = 60) {
        self.window = window
    }

    /// Removes every sample (after a pause in sampling, so the gap does not
    /// count as one long interval).
    public mutating func reset() {
        samples.removeAll()
    }

    /// Adds a sample taken at `time` (monotonic seconds). A time that is not
    /// after the previous sample starts a new series (the counters cannot be
    /// compared then).
    public mutating func add(_ ticks: CPUTicks, at time: TimeInterval) {
        if let last = samples.last, time <= last.time {
            samples.removeAll()
        }
        samples.append(Sample(time: time, ticks: ticks))
        // Keep the newest sample at or before the start of the window and
        // everything after it: drop the first sample while the second one is
        // also at or before the start.
        let start = time - window
        while samples.count >= 2, samples[1].time <= start {
            samples.removeFirst()
        }
    }

    /// The busy and total ticks of the window (or of the time since the first
    /// sample while the window is not full); `nil` with fewer than two
    /// samples.
    private var ticksInWindow: (busy: Double, total: Double)? {
        guard samples.count >= 2, let last = samples.last else { return nil }
        let start = last.time - window
        let a = samples[0], b = samples[1]
        // The share of the first interval (a → b) that lies inside the
        // window. 1 when the first sample is inside the window.
        let inside: Double = a.time >= start ? 1 : (b.time - start) / (b.time - a.time)

        func parts(_ from: CPUTicks, _ to: CPUTicks) -> (busy: Double, idle: Double) {
            (Double(to.user &- from.user) + Double(to.system &- from.system) + Double(to.nice &- from.nice),
             Double(to.idle &- from.idle))
        }
        let first = parts(a.ticks, b.ticks)
        let rest = parts(b.ticks, last.ticks)
        let busy = first.busy * inside + rest.busy
        let idle = first.idle * inside + rest.idle
        return (busy, busy + idle)
    }

    /// CPU use in percent (0–100, not rounded) over the window, or `nil`
    /// until there are two samples or when no tick passed between them.
    public var percent: Double? {
        guard let t = ticksInWindow, t.total > 0 else { return nil }
        return min(100, max(0, t.busy / t.total * 100))
    }

    /// The seconds the current average covers: `window` once a sample at or
    /// before the start of the window exists, less before.
    public var coveredSeconds: TimeInterval {
        guard let first = samples.first, let last = samples.last else { return 0 }
        return min(window, last.time - first.time)
    }

    /// True when the average covers the whole window.
    public var isComplete: Bool {
        guard let first = samples.first, let last = samples.last, samples.count >= 2 else { return false }
        return first.time <= last.time - window
    }
}
