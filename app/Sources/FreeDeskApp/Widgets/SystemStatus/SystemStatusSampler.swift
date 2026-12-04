import Darwin
import Foundation
import FreeDeskCore

/// Reads the three values of the system status widget (W9):
///
/// - CPU: `host_statistics(HOST_CPU_LOAD_INFO)` every 5 seconds, averaged
///   over the last 60 seconds by `CPULoadAverage`.
/// - Memory: macOS's memory pressure level. `kern.memorystatus_vm_pressure_level`
///   gives the level at start and on every CPU sample; a dispatch memory
///   pressure source reports a change at once.
/// - Storage: the free capacity of the start-up volume for important use
///   (`volumeAvailableCapacityForImportantUsage`, purgeable space counted as
///   free, the value Finder shows; it differs from `df`). Read every 60
///   seconds on a background queue, because macOS computes it on request.
///
/// None of these needs a permission.
@MainActor
final class SystemStatusSampler {
    static let cpuInterval: TimeInterval = 5
    static let storageInterval: TimeInterval = 60

    private(set) var reading = SystemStatusReading()
    /// Called on the main thread after a value changed.
    var onChange: (() -> Void)?

    private var cpu = CPULoadAverage(window: 60)
    private var cpuTimer: Timer?
    private var storageTimer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private let storageQueue = DispatchQueue(label: "dev.freedesk.system.storage", qos: .utility)
    /// The host port, taken once (each `mach_host_self()` call adds a
    /// reference to the port).
    private let host = mach_host_self()
    private var loggedFailures = Set<String>()

    var isRunning: Bool { cpuTimer != nil }

    func start() {
        guard cpuTimer == nil else { return }
        sampleCPUAndMemory()
        readStorage()

        let c = Timer(timeInterval: Self.cpuInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleCPUAndMemory() }
        }
        c.tolerance = 0.5
        RunLoop.main.add(c, forMode: .common)
        cpuTimer = c

        let s = Timer(timeInterval: Self.storageInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readStorage() }
        }
        s.tolerance = 5
        RunLoop.main.add(s, forMode: .common)
        storageTimer = s

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            let flags = Int(source.data.rawValue)
            MainActor.assumeIsolated {
                guard let self, let level = MemoryPressure(flags: flags) else { return }
                self.setMemory(level)
            }
        }
        source.resume()
        pressureSource = source
    }

    func stop() {
        cpuTimer?.invalidate(); cpuTimer = nil
        storageTimer?.invalidate(); storageTimer = nil
        pressureSource?.cancel(); pressureSource = nil
    }

    // MARK: CPU and memory

    private func sampleCPUAndMemory() {
        var changed = false
        if let ticks = readTicks() {
            cpu.add(ticks, at: ProcessInfo.processInfo.systemUptime)
            let percent = cpu.percent
            if percent != reading.cpuPercent || cpu.coveredSeconds != reading.cpuSeconds {
                reading.cpuPercent = percent
                reading.cpuSeconds = cpu.coveredSeconds
                changed = true
            }
        }
        if let level = Self.readPressureLevel(), level != reading.memory {
            reading.memory = level
            changed = true
        }
        if changed { onChange?() }
    }

    private func setMemory(_ level: MemoryPressure) {
        guard level != reading.memory else { return }
        freedeskLog("system: memory pressure \(level.rawValue)")
        reading.memory = level
        onChange?()
    }

    private func readTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            logOnce("cpu", "system: host_statistics failed (\(result)); CPU not shown")
            return nil
        }
        let t = info.cpu_ticks   // indexed by CPU_STATE_USER, _SYSTEM, _IDLE, _NICE
        return CPUTicks(user: t.0, system: t.1, idle: t.2, nice: t.3)
    }

    private static func readPressureLevel() -> MemoryPressure? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(rawLevel: Int(value))
    }

    // MARK: Storage

    private func readStorage() {
        storageQueue.async { [weak self] in
            // A new URL each time: URL caches resource values.
            let url = URL(fileURLWithPath: "/")
            let result: Result<Int64?, Error> = Result {
                try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch result {
                    case .success(let bytes?):
                        if bytes != self.reading.storageFreeBytes {
                            self.reading.storageFreeBytes = bytes
                            self.onChange?()
                        }
                    case .success(nil):
                        self.logOnce("storage", "system: the start-up volume reports no available capacity")
                    case .failure(let error):
                        self.logOnce("storage", "system: cannot read free storage: \(error)")
                    }
                }
            }
        }
    }

    private func logOnce(_ key: String, _ message: String) {
        guard loggedFailures.insert(key).inserted else { return }
        freedeskLog(message)
    }
}
