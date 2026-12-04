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

    /// (percent, expected level) with the default thresholds.
    static let cpuCases: [(Int, WidgetLevel)] = [
        (0, .ok), (69, .ok), (70, .warn), (89, .warn), (90, .bad), (100, .bad),
    ]

    @Test("CPU: amber at 70 % or more, red at 90 % or more", arguments: cpuCases)
    func cpuLevels(_ c: (Int, WidgetLevel)) {
        #expect(SystemStatusLevels.cpu(percent: c.0, defaults.cpu) == c.1)
    }

    /// (free GB, expected level) with the default thresholds.
    static let storageCases: [(Int, WidgetLevel)] = [
        (500, .ok), (100, .ok), (99, .warn), (50, .warn), (49, .bad), (0, .bad),
    ]

    @Test("Storage: amber under 100 GB, red under 50 GB", arguments: storageCases)
    func storageLevels(_ c: (Int, WidgetLevel)) {
        #expect(SystemStatusLevels.storage(freeGB: c.0, defaults.storageFreeGB) == c.1)
    }

    @Test("Configured thresholds replace the defaults")
    func customThresholds() {
        let t = SystemThresholds(cpu: .init(50, 60), storageFreeGB: .init(300, 200))
        #expect(SystemStatusLevels.cpu(percent: 49, t.cpu) == .ok)
        #expect(SystemStatusLevels.cpu(percent: 55, t.cpu) == .warn)
        #expect(SystemStatusLevels.cpu(percent: 60, t.cpu) == .bad)
        #expect(SystemStatusLevels.storage(freeGB: 250, t.storageFreeGB) == .warn)
        #expect(SystemStatusLevels.storage(freeGB: 199, t.storageFreeGB) == .bad)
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

    @Test("The level uses the shown value: 69.6 % shows 70% and is amber; 99.9 GB shows 99 GB and is amber")
    func shownValueDecidesLevel() {
        let r = SystemStatusReading(cpuPercent: 69.6, cpuSeconds: 60, memory: .normal, storageFreeBytes: 99_900_000_000)
        let d = SystemStatusDisplay.make(r, defaults)
        #expect(d.rows[0].value == "70%")
        #expect(d.rows[0].level == .warn)
        #expect(d.rows[2].value == "99 GB")
        #expect(d.rows[2].level == .warn)
        #expect(SystemStatusLevels.shownGB(100_000_000_000) == 100)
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
        #expect(d.rows[0].detail == "measuring (first value after 5 seconds)")
    }

    @Test("During the first minute the CPU row says how many seconds the average covers")
    func firstMinute() {
        let d = SystemStatusDisplay.make(.init(cpuPercent: 10, cpuSeconds: 25, memory: .normal, storageFreeBytes: 1), defaults)
        #expect(d.rows[0].detail == "first minute: average of the last 25 s")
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
        t.user = t.user &+ UInt32((total * busy * 0.75).rounded())
        t.system = t.system &+ UInt32((total * busy * 0.25).rounded())
        t.idle = t.idle &+ UInt32((total * (1 - busy)).rounded())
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
        #expect(a.coveredSeconds >= 60 && a.coveredSeconds <= 62.5)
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
}
