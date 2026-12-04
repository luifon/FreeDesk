import Foundation

/// The sampling intervals of the system status widget.
public enum CPUSampling {
    /// The length of the CPU average, in seconds.
    public static let window: TimeInterval = 60
    /// Seconds between CPU and memory reads.
    public static let interval: TimeInterval = 5
    /// Seconds between storage reads.
    public static let storageInterval: TimeInterval = 60
}

/// The three values of the system status widget.
public enum SystemStatusValue: String, CaseIterable, Sendable {
    case cpu, memory, storage
}

/// The reading the system status widget shows, built from the results of
/// the system queries. The app's sampler only runs the queries and passes
/// each result here; every rule about failures, recovery and pauses lives in
/// this type so it can be tested.
///
/// - A failed query makes its value unknown at once (shown as a gray dash);
///   an old value is never shown as current. The next successful query shows
///   the value again.
/// - A memory pressure event takes the current level from the sysctl
///   snapshot read when the event arrives. Only when the snapshot fails is
///   the event's flag used; dispatch can combine several pending flags in
///   one event, so the flags alone can name a level that has already ended.
/// - `pause()` clears the reading and the CPU samples, so a resumed sampler
///   neither shows values from before the pause nor averages across it.
public struct SystemStatusState: Sendable {
    public private(set) var reading = SystemStatusReading()
    /// The values whose last query failed.
    public private(set) var unreadable: Set<SystemStatusValue> = []
    private var cpu = CPULoadAverage(window: CPUSampling.window)

    public init() {}

    /// The result of one CPU query at `time` (monotonic seconds); `nil` when
    /// the query failed. Returns true when the reading changed.
    @discardableResult
    public mutating func cpuSample(_ ticks: CPUTicks?, at time: TimeInterval) -> Bool {
        let before = (reading, unreadable)
        if let ticks {
            cpu.add(ticks, at: time)
            unreadable.remove(.cpu)
            reading.cpuPercent = cpu.percent
            reading.cpuSeconds = cpu.coveredSeconds
        } else {
            // The counters cannot be compared across a failed query with
            // certainty about the time between them; start a new series.
            cpu.reset()
            unreadable.insert(.cpu)
            reading.cpuPercent = nil
            reading.cpuSeconds = 0
        }
        return before != (reading, unreadable)
    }

    /// The result of reading `kern.memorystatus_vm_pressure_level`; `nil`
    /// when the read failed or returned an unknown value.
    @discardableResult
    public mutating func memorySnapshot(_ level: MemoryPressure?) -> Bool {
        let before = (reading, unreadable)
        reading.memory = level
        if level == nil { unreadable.insert(.memory) } else { unreadable.remove(.memory) }
        return before != (reading, unreadable)
    }

    /// A memory pressure event with the dispatch source's `flags`, and the
    /// sysctl snapshot read when it arrived (`nil` when that read failed).
    @discardableResult
    public mutating func memoryEvent(flags: Int, snapshot: MemoryPressure?) -> Bool {
        if let snapshot { return memorySnapshot(snapshot) }
        guard let fromFlags = MemoryPressure(flags: flags) else { return memorySnapshot(nil) }
        let before = (reading, unreadable)
        reading.memory = fromFlags
        unreadable.remove(.memory)
        return before != (reading, unreadable)
    }

    /// The result of one storage query; `nil` when it failed.
    @discardableResult
    public mutating func storage(_ freeBytes: Int64?) -> Bool {
        let before = (reading, unreadable)
        reading.storageFreeBytes = freeBytes
        if freeBytes == nil { unreadable.insert(.storage) } else { unreadable.remove(.storage) }
        return before != (reading, unreadable)
    }

    /// Sampling stops (no Dock shows the widget). Everything is cleared.
    public mutating func pause() {
        cpu.reset()
        reading = SystemStatusReading()
        unreadable = []
    }
}
