import Foundation
import Testing
@testable import FreeDeskCore

@Suite("System status")
struct SystemStatusTests {
    let defaults = SystemThresholds()

    // MARK: Levels

    @Test("Default thresholds are the agreed ones: CPU 70/90 %, storage 100/50 GB")
    func defaultThresholds() {
        #expect(defaults.cpu == ThresholdPair(70, 90))
        #expect(defaults.storageFreeGB == ThresholdPair(100, 50))
        #expect(defaults.memory == "macos-pressure")
    }

    /// (percent, expected level) with the default thresholds. The measured
    /// value is compared, so 69.6 % and 89.99 % stay below the thresholds.
    static let cpuCases: [(Double, WidgetLevel)] = [
        (0, .ok), (69, .ok), (69.6, .ok), (69.999, .ok), (70, .warn), (89.6, .warn), (89.999, .warn),
        (90, .bad), (100, .bad),
    ]

    @Test("CPU: amber at 70 % or more, red at 90 % or more, measured value", arguments: cpuCases)
    func cpuLevels(_ c: (Double, WidgetLevel)) {
        #expect(SystemStatusLevels.cpu(percent: c.0, defaults.cpu) == c.1)
    }

    /// (free bytes, expected level) with the default thresholds.
    static let storageCases: [(Int64, WidgetLevel)] = [
        (500_000_000_000, .ok), (100_000_000_000, .ok), (99_999_999_999, .warn), (50_000_000_000, .warn),
        (49_999_999_999, .bad), (0, .bad),
    ]

    @Test("Storage: amber under 100 GB, red under 50 GB (decimal GB)", arguments: storageCases)
    func storageLevels(_ c: (Int64, WidgetLevel)) {
        #expect(SystemStatusLevels.storage(freeBytes: c.0, defaults.storageFreeGB) == c.1)
    }

    @Test("Configured thresholds replace the defaults")
    func customThresholds() {
        let t = SystemThresholds(cpu: .init(50, 60), storageFreeGB: .init(300, 200))
        #expect(SystemStatusLevels.cpu(percent: 49.9, t.cpu) == .ok)
        #expect(SystemStatusLevels.cpu(percent: 55, t.cpu) == .warn)
        #expect(SystemStatusLevels.cpu(percent: 60, t.cpu) == .bad)
        #expect(SystemStatusLevels.storage(freeBytes: 250_000_000_000, t.storageFreeGB) == .warn)
        #expect(SystemStatusLevels.storage(freeBytes: 199_000_000_000, t.storageFreeGB) == .bad)
    }

    @Test("Memory pressure: sysctl and dispatch values map to normal, warning, critical")
    func memoryPressure() {
        #expect(MemoryPressure(rawLevel: 1) == .normal)
        #expect(MemoryPressure(rawLevel: 2) == .warning)
        #expect(MemoryPressure(rawLevel: 4) == .critical)
        #expect(MemoryPressure(rawLevel: 0) == nil)
        #expect(MemoryPressure(rawLevel: 3) == nil)
        #expect(MemoryPressure(flags: 2 | 4) == .critical)
        #expect(MemoryPressure(flags: 1) == .normal)
        #expect(MemoryPressure(flags: 0) == nil)
        #expect(MemoryPressure.normal.level == .ok)
        #expect(MemoryPressure.warning.level == .warn)
        #expect(MemoryPressure.critical.level == .bad)
    }

    @Test("Shown numbers are rounded down, so a number never shows in a lower level's color")
    func shownValuesAgreeWithLevels() {
        func row(_ cpu: Double, _ bytes: Int64) -> [SystemStatusDisplay.Row] {
            SystemStatusDisplay.make(.init(cpuPercent: cpu, cpuSeconds: 60, memory: .normal, storageFreeBytes: bytes), defaults).rows
        }
        let a = row(69.6, 99_900_000_000)
        #expect(a[0].value == "69%" && a[0].level == .ok)
        #expect(a[2].value == "99 GB" && a[2].level == .warn)
        let b = row(89.6, 100_000_000_000)
        #expect(b[0].value == "89%" && b[0].level == .warn)
        #expect(b[2].value == "100 GB" && b[2].level == .ok)
        let c = row(90, 49_999_999_999)
        #expect(c[0].value == "90%" && c[0].level == .bad)
        #expect(c[2].value == "49 GB" && c[2].level == .bad)
        #expect(SystemStatusLevels.shownGB(-5) == 0)
        #expect(SystemStatusLevels.shownPercent(100.4) == 100)
    }

    // MARK: Display

    @Test("Tile cells: CPU percent, MEM, free GB, each with its level")
    func cells() {
        let d = SystemStatusDisplay.make(.init(cpuPercent: 23.2, cpuSeconds: 60, memory: .warning, storageFreeBytes: 41_500_000_000), defaults)
        #expect(d.cells.map(\.value) == ["23%", "MEM", "41G"])
        #expect(d.cells.map(\.level) == [.ok, .warn, .bad])
        #expect(d.rows.map(\.value) == ["23%", "warning", "41 GB"])
        #expect(d.rows[0].detail == nil)
    }

    @Test("Values that could not be read show a dash and no level")
    func unknownValues() {
        let d = SystemStatusDisplay.make(SystemStatusReading(), defaults)
        #expect(d.cells.map(\.value) == ["–", "MEM", "–"])
        #expect(d.cells.map(\.level) == [nil, nil, nil])
        #expect(d.rows[0].detail == "measuring (first value after 5 s)")
        #expect(d.rows[1].detail == nil)
    }

    @Test("Before a full minute of samples the CPU row says how many seconds the average covers")
    func firstMinute() {
        let d = SystemStatusDisplay.make(.init(cpuPercent: 10, cpuSeconds: 25, memory: .normal, storageFreeBytes: 1), defaults)
        #expect(d.rows[0].detail == "average of the last 25 s (sampling started recently)")
        let full = SystemStatusDisplay.make(.init(cpuPercent: 10, cpuSeconds: 60, memory: .normal, storageFreeBytes: 1), defaults)
        #expect(full.rows[0].detail == nil)
        let almost = SystemStatusDisplay.make(.init(cpuPercent: 10, cpuSeconds: 57, memory: .normal, storageFreeBytes: 1), defaults)
        #expect(almost.rows[0].detail != nil)
    }

    @Test("A value whose query failed shows a dash, no color, and says it cannot be read")
    func unreadableRows() {
        let d = SystemStatusDisplay.make(SystemStatusReading(), defaults, unreadable: [.cpu, .memory, .storage])
        #expect(d.rows.map(\.value) == ["–", "–", "–"])
        #expect(d.rows.map(\.level) == [nil, nil, nil])
        #expect(d.rows.map(\.detail) == Array(repeating: SystemStatusDisplay.unreadableDetail, count: 3))
    }

    @Test("The legend names the configured thresholds")
    func legend() {
        let t = SystemThresholds(cpu: .init(60, 80), storageFreeGB: .init(200, 20))
        let d = SystemStatusDisplay.make(SystemStatusReading(), t)
        #expect(d.legend.contains("CPU ≥ 60%"))
        #expect(d.legend.contains("CPU ≥ 80%"))
        #expect(d.legend.contains("storage under 200 GB"))
        #expect(d.legend.contains("storage under 20 GB"))
    }

    @Test("Tile storage text fits 4 characters", arguments: [
        (0, "0G"), (183, "183G"), (999, "999G"), (1000, "1.0T"), (1299, "1.2T"), (9999, "9.9T"), (10_000, "10T"), (123_456, "123T"),
    ])
    func tileGB(_ c: (Int, String)) {
        #expect(SystemStatusDisplay.tileGB(c.0) == c.1)
        #expect(c.1.count <= 4)
    }

    @Test("Mock readings are at the named level under the default thresholds")
    func mockReadings() {
        for level in WidgetLevel.allCases {
            let d = SystemStatusDisplay.make(.mock(level), defaults)
            #expect(d.cells.map(\.level) == [level, level, level])
        }
    }

    // MARK: CPU average

    /// Ticks after `seconds` at `busy` (0...1) use, 100 ticks per second.
    static func ticks(_ base: CPUTicks, seconds: Double, busy: Double) -> CPUTicks {
        let total = seconds * 100
        var t = base
        let busyTicks = UInt32((total * busy).rounded())
        let user = busyTicks * 3 / 4
        t.user = t.user &+ user
        t.system = t.system &+ (busyTicks - user)
        t.idle = t.idle &+ (UInt32(total.rounded()) - busyTicks)
        return t
    }

    @Test("No value until there are two samples")
    func cpuNeedsTwoSamples() {
        var a = CPULoadAverage()
        #expect(a.percent == nil)
        a.add(CPUTicks(user: 0, system: 0, idle: 0, nice: 0), at: 100)
        #expect(a.percent == nil)
        #expect(a.coveredSeconds == 0)
    }

    @Test("The average covers the last 60 seconds: an old busy period leaves it")
    func cpuWindow() {
        var a = CPULoadAverage()
        var t = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        var time: TimeInterval = 1000
        a.add(t, at: time)
        // 60 seconds fully busy, sampled every 5 seconds.
        for _ in 0..<12 { t = Self.ticks(t, seconds: 5, busy: 1); time += 5; a.add(t, at: time) }
        #expect(a.percent.map { abs($0 - 100) < 0.01 } == true)
        #expect(a.isComplete)
        // 30 seconds idle: half of the window is busy.
        for _ in 0..<6 { t = Self.ticks(t, seconds: 5, busy: 0); time += 5; a.add(t, at: time) }
        #expect(a.percent.map { abs($0 - 50) < 0.01 } == true)
        // 30 more idle seconds: the busy period has left the window.
        for _ in 0..<6 { t = Self.ticks(t, seconds: 5, busy: 0); time += 5; a.add(t, at: time) }
        #expect(a.percent.map { abs($0) < 0.01 } == true)
        #expect(abs(a.coveredSeconds - 60) < 0.01)
    }

    @Test("A late timer (5.01 s steps) keeps a full 60-second window")
    func cpuJitter() {
        var a = CPULoadAverage()
        var t = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        var time: TimeInterval = 0
        a.add(t, at: time)
        for _ in 0..<30 { t = Self.ticks(t, seconds: 5.01, busy: 0.4); time += 5.01; a.add(t, at: time) }
        #expect(a.coveredSeconds == 60)
        #expect(a.isComplete)
        #expect(a.percent.map { abs($0 - 40) < 0.1 } == true)
    }

    @Test("The first minute averages the seconds so far")
    func cpuWarmUp() {
        var a = CPULoadAverage()
        var t = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        a.add(t, at: 0)
        for i in 1...4 { t = Self.ticks(t, seconds: 5, busy: 0.8); a.add(t, at: Double(i) * 5) }
        #expect(a.coveredSeconds == 20)
        #expect(!a.isComplete)
        #expect(a.percent.map { abs($0 - 80) < 0.01 } == true)
    }

    @Test("Counters that wrap at UInt32.max still give the right average")
    func cpuWrap() {
        var a = CPULoadAverage()
        let start = CPUTicks(user: UInt32.max - 50, system: UInt32.max - 10, idle: UInt32.max - 200, nice: 0)
        a.add(start, at: 0)
        a.add(Self.ticks(start, seconds: 10, busy: 0.3), at: 10)
        #expect(a.percent.map { abs($0 - 30) < 0.01 } == true)
    }

    @Test("A time that does not move forward starts a new series")
    func cpuTimeReset() {
        var a = CPULoadAverage()
        let t0 = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        a.add(t0, at: 50)
        a.add(Self.ticks(t0, seconds: 5, busy: 1), at: 55)
        #expect(a.percent != nil)
        a.add(Self.ticks(t0, seconds: 10, busy: 1), at: 10)
        #expect(a.percent == nil)
        #expect(a.coveredSeconds == 0)
    }

    @Test("No ticks between samples gives no value instead of a division by zero")
    func cpuNoTicks() {
        var a = CPULoadAverage()
        let t = CPUTicks(user: 5, system: 5, idle: 5, nice: 5)
        a.add(t, at: 0)
        a.add(t, at: 5)
        #expect(a.percent == nil)
    }

    @Test("A missed sample at the window start: the straddling interval is prorated, 82.5 % is not shown as 90 %")
    func cpuMissedBoundary() {
        // The reviewer's case: the sample before the window start is 65 s
        // old, the next one 55 s old (the one at 60 s was missed). 5 idle
        // seconds of the minute lie before the next sample, then 55 s with
        // 49.5 busy seconds: 49.5 / 60 = 82.5 %.
        var a = CPULoadAverage()
        var t = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        a.add(t, at: 0)
        t = Self.ticks(t, seconds: 10, busy: 0)       // 0 → 10: idle
        a.add(t, at: 10)
        var time: TimeInterval = 10
        for _ in 0..<11 { t = Self.ticks(t, seconds: 5, busy: 0.9); time += 5; a.add(t, at: time) }
        #expect(time == 65)
        #expect(a.isComplete)
        #expect(a.coveredSeconds == 60)
        #expect(a.percent.map { abs($0 - 82.5) < 0.01 } == true)
        #expect(SystemStatusLevels.cpu(percent: a.percent ?? 0, defaults.cpu) == .warn)
    }

    @Test("Load that changes inside the straddling interval is estimated from that interval's share")
    func cpuProrated() {
        var a = CPULoadAverage()
        var t = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        a.add(t, at: 0)
        t = Self.ticks(t, seconds: 20, busy: 0.5)     // 0 → 20 at 50 %
        a.add(t, at: 20)
        t = Self.ticks(t, seconds: 50, busy: 1)       // 20 → 70 at 100 %
        a.add(t, at: 70)
        // Window 10 → 70: 10 s of the first interval at 50 % plus 50 s at 100 %.
        #expect(a.percent.map { abs($0 - (5.0 + 50) / 60 * 100) < 0.01 } == true)
    }

    // MARK: Sampler state

    @Test("A failed query makes its value unknown at once; the next success shows it again")
    func stateFailureAndRecovery() {
        var s = SystemStatusState()
        let t0 = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        s.cpuSample(t0, at: 0)
        let changed1 = s.cpuSample(Self.ticks(t0, seconds: 5, busy: 0.5), at: 5)
        #expect(changed1)
        #expect(s.reading.cpuPercent != nil)
        let changed2 = s.storage(80_000_000_000)
        #expect(changed2)
        let changed3 = s.memorySnapshot(.warning)
        #expect(changed3)

        let changed4 = s.cpuSample(nil, at: 10)
        #expect(changed4)
        #expect(s.reading.cpuPercent == nil && s.unreadable.contains(.cpu))
        let changed5 = s.storage(nil)
        #expect(changed5)
        #expect(s.reading.storageFreeBytes == nil && s.unreadable.contains(.storage))
        let changed6 = s.memorySnapshot(nil)
        #expect(changed6)
        #expect(s.reading.memory == nil && s.unreadable.contains(.memory))
        let d = SystemStatusDisplay.make(s.reading, defaults, unreadable: s.unreadable)
        #expect(d.cells.map(\.level) == [nil, nil, nil])

        // Recovery. The CPU series starts again after a failure.
        s.cpuSample(t0, at: 15)
        #expect(!s.unreadable.contains(.cpu))
        #expect(s.reading.cpuPercent == nil)
        s.cpuSample(Self.ticks(t0, seconds: 5, busy: 0.2), at: 20)
        #expect(s.reading.cpuPercent.map { abs($0 - 20) < 0.01 } == true)
        s.storage(150_000_000_000)
        s.memorySnapshot(.normal)
        #expect(s.unreadable.isEmpty)
        #expect(SystemStatusDisplay.make(s.reading, defaults).cells.map(\.level) == [.ok, .ok, .ok])
    }

    @Test("A memory event uses the sysctl snapshot, so combined flags of an ended warning do not show amber")
    func stateMemoryEvent() {
        var s = SystemStatusState()
        s.memorySnapshot(.warning)
        // Dispatch combined warning (2) and normal (1); the level is normal now.
        let changed7 = s.memoryEvent(flags: 2 | 1, snapshot: .normal)
        #expect(changed7)
        #expect(s.reading.memory == .normal)
        // Without a snapshot the flags are used.
        let changed8 = s.memoryEvent(flags: 4, snapshot: nil)
        #expect(changed8)
        #expect(s.reading.memory == .critical)
        // Neither: unknown.
        let changed9 = s.memoryEvent(flags: 0, snapshot: nil)
        #expect(changed9)
        #expect(s.reading.memory == nil && s.unreadable.contains(.memory))
        // No change: not reported as a change.
        s.memorySnapshot(.normal)
        let changed10 = s.memoryEvent(flags: 1, snapshot: .normal)
        #expect(!changed10)
    }

    @Test("Pause clears the reading and the CPU samples; a resume does not average across the gap")
    func statePause() {
        var s = SystemStatusState()
        var t = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        s.cpuSample(t, at: 0)
        t = Self.ticks(t, seconds: 5, busy: 1)
        s.cpuSample(t, at: 5)
        s.storage(10)
        s.memorySnapshot(.critical)
        s.pause()
        #expect(s.reading == SystemStatusReading())
        #expect(s.unreadable.isEmpty)
        // Resume 600 s later at 10 % load: the busy 5 s before the pause do not count.
        t = Self.ticks(t, seconds: 600, busy: 0)
        s.cpuSample(t, at: 605)
        #expect(s.reading.cpuPercent == nil)
        s.cpuSample(Self.ticks(t, seconds: 5, busy: 0.1), at: 610)
        #expect(s.reading.cpuPercent.map { abs($0 - 10) < 0.01 } == true)
        #expect(s.reading.cpuSeconds == 5)
    }
}
