import Foundation

/// macOS's memory pressure level, as `kern.memorystatus_vm_pressure_level`
/// and the dispatch memory pressure source report it.
public enum MemoryPressure: String, CaseIterable, Equatable, Sendable {
    case normal, warning, critical

    /// The value of `kern.memorystatus_vm_pressure_level` or of the dispatch
    /// source's data: 1 normal, 2 warning, 4 critical
    /// (`DISPATCH_MEMORYPRESSURE_NORMAL`, `_WARN`, `_CRITICAL`). Other values
    /// are not known.
    public init?(rawLevel: Int) {
        switch rawLevel {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: return nil
        }
    }

    /// The highest level in a set of dispatch source flags (the source can
    /// report more than one flag in one event).
    public init?(flags: Int) {
        if flags & 4 != 0 { self = .critical }
        else if flags & 2 != 0 { self = .warning }
        else if flags & 1 != 0 { self = .normal }
        else { return nil }
    }

    public var level: WidgetLevel {
        switch self {
        case .normal: return .ok
        case .warning: return .warn
        case .critical: return .bad
        }
    }
}

/// The level rules of the system status widget (W9). Thresholds compare the
/// measured value, not the shown one: 69.6 % is below a 70 % threshold.
/// Shown numbers are rounded down, so a number at or above a threshold is
/// never shown in a lower level's color (69.6 % shows "69%" in blue,
/// 99.9 GB shows "99 GB" in amber).
public enum SystemStatusLevels {
    /// CPU use: amber at or above `amber` percent, red at or above `red`.
    public static func cpu(percent: Double, _ t: ThresholdPair) -> WidgetLevel {
        if percent >= Double(t.red) { return .bad }
        if percent >= Double(t.amber) { return .warn }
        return .ok
    }

    /// Free storage: amber below `amber` GB, red below `red` GB (decimal
    /// gigabytes, 10^9 bytes, as Finder counts).
    public static func storage(freeBytes: Int64, _ t: ThresholdPair) -> WidgetLevel {
        if freeBytes < Int64(t.red) * 1_000_000_000 { return .bad }
        if freeBytes < Int64(t.amber) * 1_000_000_000 { return .warn }
        return .ok
    }

    /// Whole percent as shown: rounded down.
    public static func shownPercent(_ percent: Double) -> Int {
        Int(min(100, max(0, percent)).rounded(.down))
    }

    /// Whole GB as shown: decimal gigabytes, rounded down.
    public static func shownGB(_ bytes: Int64) -> Int {
        Int(max(0, bytes) / 1_000_000_000)
    }
}

/// One reading of the three values. `nil` means the value could not be read.
public struct SystemStatusReading: Equatable, Sendable {
    /// CPU use in percent over `cpuSeconds`.
    public var cpuPercent: Double?
    /// The seconds the CPU average covers (60 after the first minute).
    public var cpuSeconds: TimeInterval
    public var memory: MemoryPressure?
    /// Free bytes on the start-up volume, purgeable space counted as free
    /// (`volumeAvailableCapacityForImportantUsage`, the value Finder shows).
    public var storageFreeBytes: Int64?

    public init(cpuPercent: Double? = nil, cpuSeconds: TimeInterval = 0, memory: MemoryPressure? = nil,
                storageFreeBytes: Int64? = nil) {
        self.cpuPercent = cpuPercent
        self.cpuSeconds = cpuSeconds
        self.memory = memory
        self.storageFreeBytes = storageFreeBytes
    }

    /// Synthetic readings for `FREEDESK_MOCK=1` with
    /// `FREEDESK_MOCK_SYSTEM=ok|warn|bad`: every value at that level under
    /// the default thresholds (CPU 70/90 %, storage 100/50 GB).
    public static func mock(_ level: WidgetLevel) -> SystemStatusReading {
        switch level {
        case .ok: return .init(cpuPercent: 23, cpuSeconds: 60, memory: .normal, storageFreeBytes: 183_000_000_000)
        case .warn: return .init(cpuPercent: 76, cpuSeconds: 60, memory: .warning, storageFreeBytes: 82_000_000_000)
        case .bad: return .init(cpuPercent: 94, cpuSeconds: 60, memory: .critical, storageFreeBytes: 41_000_000_000)
        }
    }
}

/// What the tile and the panel show for a reading and the configured
/// thresholds.
public struct SystemStatusDisplay: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var label: String
        /// A second, smaller line under the label, or `nil`.
        public var detail: String?
        public var value: String
        /// `nil` when the value could not be read (shown gray).
        public var level: WidgetLevel?
    }

    /// The three tile cells: CPU, memory, storage.
    public var cells: [WidgetMetric]
    /// The three panel rows, in the same order.
    public var rows: [Row]
    /// The legend under the rows: what amber and red mean with the current
    /// thresholds.
    public var legend: String
    /// The tile's tool tip.
    public var toolTip: String

    /// The text for a value that could not be read.
    public static let unknown = "–"

    /// The detail line of a value whose last query failed.
    public static let unreadableDetail = "cannot be read; see the FreeDesk log"

    /// `unreadable` names the values whose last query failed (from
    /// `SystemStatusState`); their rows say so.
    public static func make(_ r: SystemStatusReading, _ t: SystemThresholds,
                            unreadable: Set<SystemStatusValue> = []) -> SystemStatusDisplay {
        // CPU
        let cpuShown = r.cpuPercent.map(SystemStatusLevels.shownPercent)
        let cpuLevel = r.cpuPercent.map { SystemStatusLevels.cpu(percent: $0, t.cpu) }
        let cpuValue = cpuShown.map { "\($0)%" } ?? unknown
        var cpuDetail: String?
        if unreadable.contains(.cpu) {
            cpuDetail = unreadableDetail
        } else if r.cpuPercent == nil {
            cpuDetail = "measuring (first value after \(Int(CPUSampling.interval)) s)"
        } else if r.cpuSeconds < CPUSampling.window - 0.5 {
            cpuDetail = "average of the last \(Int(r.cpuSeconds.rounded())) s (sampling started recently)"
        }

        // Memory
        let memLevel = r.memory?.level
        let memValue = r.memory?.rawValue ?? unknown

        // Storage
        let gb = r.storageFreeBytes.map(SystemStatusLevels.shownGB)
        let diskLevel = r.storageFreeBytes.map { SystemStatusLevels.storage(freeBytes: $0, t.storageFreeGB) }

        let cells = [
            WidgetMetric(label: "CPU", value: cpuValue, level: cpuLevel),
            WidgetMetric(label: "Memory", value: "MEM", level: memLevel),
            WidgetMetric(label: "Storage", value: gb.map(tileGB) ?? unknown, level: diskLevel),
        ]
        let rows = [
            Row(label: "CPU, 1-minute average", detail: cpuDetail, value: cpuValue, level: cpuLevel),
            Row(label: "Memory pressure (macOS)", detail: unreadable.contains(.memory) ? unreadableDetail : nil, value: memValue, level: memLevel),
            Row(label: "Free storage", detail: unreadable.contains(.storage) ? unreadableDetail : nil, value: gb.map { "\($0) GB" } ?? unknown, level: diskLevel),
        ]
        let legend = "Blue: fine. Amber: CPU ≥ \(t.cpu.amber)%, memory warning, storage under \(t.storageFreeGB.amber) GB. "
            + "Red: CPU ≥ \(t.cpu.red)%, memory critical, storage under \(t.storageFreeGB.red) GB. "
            + "Thresholds: Settings › Widgets."
        let toolTip = [
            "CPU (1-minute average): \(cpuValue)",
            "Memory pressure: \(memValue)",
            "Free storage: \(gb.map { "\($0) GB" } ?? unknown)",
        ].joined(separator: "\n")
        return SystemStatusDisplay(cells: cells, rows: rows, legend: legend, toolTip: toolTip)
    }

    /// Free storage in a 28-point tile cell (at most 4 characters): `183G`,
    /// `1.2T` from 1000 GB, `12T` from 10 000 GB. Terabytes are rounded down,
    /// as gigabytes are.
    public static func tileGB(_ gb: Int) -> String {
        if gb < 1000 { return "\(gb)G" }
        if gb < 10_000 { return "\(gb / 1000).\(gb % 1000 / 100)T" }
        return "\(gb / 1000)T"
    }
}
