import Darwin
import Foundation
import FreeDeskCore

/// Runs the queries of the system status widget (W9) and passes each result
/// to `SystemStatusState`, which owns the rules for failures, recovery and
/// pauses:
///
/// - CPU: `host_statistics(HOST_CPU_LOAD_INFO)` every 5 seconds, averaged
///   over the last 60 seconds by `CPULoadAverage`.
/// - Memory: `kern.memorystatus_vm_pressure_level` (readable without root;
///   1 normal, 2 warning, 4 critical) every 5 seconds, and again at once on
///   each event of a dispatch memory pressure source, so a change and a
///   recovery show without waiting for the next 5-second read.
/// - Storage: the free capacity of the start-up volume for important use
///   (`volumeAvailableCapacityForImportantUsage`, purgeable space counted as
///   free, the value Finder shows; it differs from `df`). Read every 60
///   seconds on a background queue, because macOS computes it on request.
///
/// The sampler runs only while a Dock shows the widget (`start` / `stop`).
/// None of these queries needs a permission.
@MainActor
final class SystemStatusSampler {
    private(set) var state = SystemStatusState()
    /// Called on the main thread after the reading changed.
    var onChange: (() -> Void)?

    private var cpuTimer: Timer?
    private var storageTimer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private let storageQueue = DispatchQueue(label: "dev.freedesk.system.storage", qos: .utility)
    /// Storage reads started before the last `stop` are ignored.
    private var generation = 0
    /// The host port, taken once (each `mach_host_self()` call adds a
    /// reference to the port).
    private let host = mach_host_self()
    /// Values whose failure was logged; cleared on success, so a new failure
    /// is logged again.
    private var loggedFailures = Set<SystemStatusValue>()

    var isRunning: Bool { cpuTimer != nil }

    func start() {
        guard cpuTimer == nil else { return }
        freedeskLog("system: sampling started")
        sampleCPUAndMemory()
        readStorage()

        let c = Timer(timeInterval: CPUSampling.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleCPUAndMemory() }
        }
        c.tolerance = 0.5
        RunLoop.main.add(c, forMode: .common)
        cpuTimer = c

        let s = Timer(timeInterval: CPUSampling.storageInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readStorage() }
        }
        s.tolerance = 5
        RunLoop.main.add(s, forMode: .common)
        storageTimer = s

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            let flags = Int(source.data.rawValue)
            MainActor.assumeIsolated { self?.memoryEvent(flags: flags) }
        }
        source.resume()
        pressureSource = source
    }

    /// Stops every timer and the pressure source and clears the reading; the
    /// next `start` begins a new CPU average.
    func stop() {
        guard cpuTimer != nil else { return }
        freedeskLog("system: sampling stopped (no Dock shows the widget)")
        cpuTimer?.invalidate(); cpuTimer = nil
        storageTimer?.invalidate(); storageTimer = nil
        pressureSource?.cancel(); pressureSource = nil
        generation += 1
        state.pause()
        onChange?()
    }

    // MARK: CPU and memory

    private func sampleCPUAndMemory() {
        let ticks = readTicks()
        var changed = state.cpuSample(ticks, at: ProcessInfo.processInfo.systemUptime)
        note(.cpu, failed: ticks == nil, "host_statistics(HOST_CPU_LOAD_INFO) failed; CPU shown as unknown")
        let level = Self.readPressureLevel()
        changed = state.memorySnapshot(level) || changed
        note(.memory, failed: level == nil, "kern.memorystatus_vm_pressure_level cannot be read; memory shown as unknown")
        if changed { onChange?() }
    }

    private func memoryEvent(flags: Int) {
        let snapshot = Self.readPressureLevel()
        let before = state.reading.memory
        if state.memoryEvent(flags: flags, snapshot: snapshot) {
            freedeskLog("system: memory pressure \(state.reading.memory?.rawValue ?? "unknown") (was \(before?.rawValue ?? "unknown"))")
            onChange?()
        }
    }

    private func readTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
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
        let generation = self.generation
        storageQueue.async { [weak self] in
            // A new URL each time: URL caches resource values.
            let url = URL(fileURLWithPath: "/")
            var bytes: Int64?
            var failure = "the start-up volume reports no available capacity"
            do {
                bytes = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage
            } catch {
                failure = "\(error)"
            }
            let result = bytes
            let message = failure
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation, self.isRunning else { return }
                    let changed = self.state.storage(result)
                    self.note(.storage, failed: result == nil, "cannot read free storage (\(message)); storage shown as unknown")
                    if changed { self.onChange?() }
                }
            }
        }
    }

    /// Logs the first failure of a value and the recovery after it.
    private func note(_ value: SystemStatusValue, failed: Bool, _ message: String) {
        if failed {
            if loggedFailures.insert(value).inserted { freedeskLog("system: \(message)") }
        } else if loggedFailures.remove(value) != nil {
            freedeskLog("system: \(value.rawValue) readable again")
        }
    }
}
