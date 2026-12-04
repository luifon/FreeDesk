import Foundation

/// One CoreAudio device as FreeDesk uses it.
public struct AudioDevice: Equatable, Sendable {
    /// `AudioObjectID`; valid only while the device is connected.
    public var id: UInt32
    /// `kAudioDevicePropertyDeviceUID`: stays the same across reconnects and
    /// restarts.
    public var uid: String
    public var name: String
    public var hasInput: Bool
    public var hasOutput: Bool
    /// `kAudioDevicePropertyDeviceCanBeDefaultDevice` on the output scope,
    /// and not hidden (`kAudioDevicePropertyIsHidden`): macOS's Sound
    /// settings list only such devices.
    public var selectableOutput: Bool

    public init(id: UInt32, uid: String, name: String, hasInput: Bool, hasOutput: Bool, selectableOutput: Bool) {
        self.id = id
        self.uid = uid
        self.name = name
        self.hasInput = hasInput
        self.hasOutput = hasOutput
        self.selectableOutput = selectableOutput
    }
}

/// A settable control on a device's input scope.
public struct InputControl: Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// `kAudioDevicePropertyMute`: 1 muted, 0 not muted.
        case mute
        /// `kAudioDevicePropertyVolumeScalar`: 0 … 1.
        case volume
    }

    public var kind: Kind
    /// 0 is the main element (the whole device); 1… are channels.
    public var element: UInt32
    public var value: Float

    public init(kind: Kind, element: UInt32, value: Float) {
        self.kind = kind
        self.element = element
        self.value = value
    }

    /// The value that silences the input.
    public var silentValue: Float { kind == .mute ? 1 : 0 }
    public var isSilent: Bool { kind == .mute ? value >= 0.5 : value <= 0.0001 }
}

/// Access to the audio hardware. The app and the guard implement it with
/// CoreAudio (`CoreAudioHardware`); the tests with a fake.
public protocol AudioHardware: AnyObject {
    func devices() -> [AudioDevice]
    /// The number of input channels of the device (0 when unknown).
    func inputChannels(of device: UInt32) -> Int
    /// The settable mute and volume controls of the device's input scope,
    /// with their current values.
    func inputControls(of device: UInt32) -> [InputControl]
    /// Sets one input control; false when CoreAudio refused.
    func setInput(_ kind: InputControl.Kind, element: UInt32, value: Float, on device: UInt32) -> Bool
    func defaultOutput() -> UInt32?
    /// The device for alerts and sound effects.
    func systemOutput() -> UInt32?
    func setDefaultOutput(_ device: UInt32) -> Bool
    func setSystemOutput(_ device: UInt32) -> Bool
}

/// Which input controls FreeDesk changes to silence a device, so that no
/// channel passes sound:
///
/// 1. The mute control of the main element (the whole device).
/// 2. Otherwise the mute control of every channel, when every channel has one.
/// 3. Otherwise the volume of the main element (set to 0).
/// 4. Otherwise, per channel, its mute control or else its volume.
///
/// When step 4 cannot cover every channel, the device is muted only in part
/// (`Coverage.partial`) and FreeDesk shows it as still live.
public enum MicMutePlan {
    public enum Coverage: Equatable, Sendable { case full, partial, none }

    public struct Plan: Equatable, Sendable {
        /// The controls to change, with their current values.
        public var targets: [InputControl]
        public var coverage: Coverage
    }

    public static func plan(_ controls: [InputControl], channels: Int) -> Plan {
        let mutes = controls.filter { $0.kind == .mute }
        let volumes = controls.filter { $0.kind == .volume }
        if let main = mutes.first(where: { $0.element == 0 }) { return Plan(targets: [main], coverage: .full) }
        // Channels: from the device, or from the controls when it reports none.
        let maxElement = controls.map(\.element).max() ?? 0
        let count = max(channels, Int(maxElement))
        let channelList = count > 0 ? (1...UInt32(count)).map { $0 } : []
        let channelMutes = channelList.compactMap { c in mutes.first { $0.element == c } }
        if !channelList.isEmpty, channelMutes.count == channelList.count {
            return Plan(targets: channelMutes, coverage: .full)
        }
        if let main = volumes.first(where: { $0.element == 0 }) { return Plan(targets: [main], coverage: .full) }
        var targets: [InputControl] = []
        for c in channelList {
            if let m = mutes.first(where: { $0.element == c }) { targets.append(m) }
            else if let v = volumes.first(where: { $0.element == c }) { targets.append(v) }
        }
        if targets.isEmpty { return Plan(targets: [], coverage: .none) }
        return Plan(targets: targets, coverage: targets.count == channelList.count ? .full : .partial)
    }

    /// True when the device passes no sound: full coverage and every target
    /// at its silent value.
    public static func isSilenced(_ controls: [InputControl], channels: Int) -> Bool {
        let p = plan(controls, channels: channels)
        return p.coverage == .full && p.targets.allSatisfy(\.isSilent)
    }
}

/// What FreeDesk changed to mute the microphones: the earlier value of each
/// control, by device UID. Written to `mic-mute.json` before any device is
/// changed (`MicMuteController` refuses to change a device when the write
/// fails), so a FreeDesk that ends while muted (crash, kill, Turn off) leaves
/// everything needed to restore the devices: FreeDesk restores them at its
/// next start, `FreeDeskDockGuard restore-mic` while FreeDesk is off.
public struct MicMuteRecord: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var name: String
        /// The controls FreeDesk changed, with their values before the change.
        public var previous: [InputControl]
        public init(name: String, previous: [InputControl]) {
            self.name = name
            self.previous = previous
        }
    }

    public static let format = "freedesk.mic-mute/1"
    public var format: String = MicMuteRecord.format
    /// True while FreeDesk keeps every input muted.
    public var active: Bool
    /// By device UID. While `active` is false, the entries are values that
    /// are not back yet: the device was not connected, or CoreAudio refused
    /// the write. They are restored when the device appears, and at start.
    public var devices: [String: Device]

    public init(active: Bool = false, devices: [String: Device] = [:]) {
        self.active = active
        self.devices = devices
    }

    public var isEmpty: Bool { !active && devices.isEmpty }
}

/// Reads and writes `mic-mute.json` (temporary file + rename). The file
/// exists only while there is something to restore. `mic-mute.lock` is held
/// by the process that manages the microphones (FreeDesk while it runs, or
/// `FreeDeskDockGuard restore-mic` while it restores).
public struct MicMuteStore: Sendable {
    public static let fileName = "mic-mute.json"
    public static let lockFileName = "mic-mute.lock"
    public let url: URL

    public init(url: URL) { self.url = url }

    public enum LoadResult: Equatable, Sendable {
        case missing
        case loaded(MicMuteRecord)
        /// The file exists and cannot be read; it was moved to `keptAt`.
        case unreadable(reason: String, keptAt: URL?)
    }

    public func read() -> LoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        do {
            let data = try Data(contentsOf: url)
            let r = try JSONDecoder().decode(MicMuteRecord.self, from: data)
            guard r.format == MicMuteRecord.format else { throw StoreError.format(r.format) }
            return .loaded(r)
        } catch {
            let kept = url.appendingPathExtension("unreadable")
            try? FileManager.default.removeItem(at: kept)
            let moved = (try? FileManager.default.moveItem(at: url, to: kept)) != nil
            return .unreadable(reason: "\(error)", keptAt: moved ? kept : nil)
        }
    }

    public func load() -> MicMuteRecord? {
        if case .loaded(let r) = read() { return r }
        return nil
    }

    enum StoreError: Error, CustomStringConvertible {
        case format(String)
        var description: String {
            switch self { case .format(let f): return "unknown format \(f)" }
        }
    }

    public func save(_ record: MicMuteRecord) throws {
        if record.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

/// Mutes and unmutes every input device (every app's microphone).
///
/// - `mute()` adds each device's earlier control values to the record and
///   writes the record. Only after a successful write does it silence the
///   devices (`MicMutePlan`). When the write fails, no device changes and
///   the mute is refused (`Report.journalError`).
/// - While muted, `devicesChanged()` (a device appeared, or a control
///   changed) silences every input that is not silent, including new
///   devices and inputs that another app turned up again; again only after
///   the record with their values is written.
/// - `unmute()` puts the saved values back. Each value is removed from the
///   record only when CoreAudio accepted it; a device that is not connected,
///   or a refused value, stays in the record and is tried again when a
///   device appears (`devicesChanged`) and at the next start.
/// - `restoreAtStart()` unmutes a record left by a process that ended
///   without unmuting (crash, kill, Turn off).
/// - `status()` reads the devices: which inputs still pass sound while the
///   mute is on, and which values are still to restore.
///
/// Call every method on one thread (the app uses the main thread).
public final class MicMuteController {
    public struct Report: Equatable, Sendable {
        /// Names of devices that FreeDesk silenced or restored.
        public var changed: [String] = []
        /// Names of input devices that have no mute or volume control.
        public var cannotMute: [String] = []
        /// Names of input devices with channels FreeDesk cannot silence.
        public var partial: [String] = []
        /// Names of devices where CoreAudio refused a change.
        public var failed: [String] = []
        /// Names of devices whose earlier values are still to restore.
        public var pending: [String] = []
        /// `mic-mute.json` could not be written; nothing was changed.
        public var journalError: String?
        public init() {}

        public var isComplete: Bool {
            cannotMute.isEmpty && partial.isEmpty && failed.isEmpty && pending.isEmpty && journalError == nil
        }
    }

    public struct Status: Equatable, Sendable {
        /// The mute is on.
        public var muted: Bool
        /// While muted: inputs that still pass sound (no control, a part of
        /// the channels, or a refused write).
        public var live: [String]
        /// Devices whose earlier values are still to restore.
        public var pending: [String]
        /// The last write of `mic-mute.json` failed.
        public var journalError: String?

        public init(muted: Bool, live: [String], pending: [String], journalError: String?) {
            self.muted = muted
            self.live = live
            self.pending = pending
            self.journalError = journalError
        }

        /// Every input is silent.
        public var fullyMuted: Bool { muted && live.isEmpty }
    }

    private let hardware: AudioHardware
    private let store: MicMuteStore
    private let log: (String) -> Void
    public private(set) var record: MicMuteRecord
    private var lastJournalError: String?

    public init(hardware: AudioHardware, store: MicMuteStore, log: @escaping (String) -> Void = { _ in }) {
        self.hardware = hardware
        self.store = store
        self.log = log
        record = MicMuteRecord()
    }

    public var isMuted: Bool { record.active }

    /// Reads the record left by an earlier run (or by another process) and
    /// restores it. Returns nil when there is nothing to restore.
    @discardableResult
    public func restoreAtStart() -> Report? {
        switch store.read() {
        case .missing:
            return nil
        case .unreadable(let reason, let kept):
            log("mic: \(MicMuteStore.fileName) cannot be read (\(reason)); kept as \(kept?.lastPathComponent ?? "nothing"). Check the input devices in System Settings › Sound")
            var r = Report()
            r.journalError = "\(MicMuteStore.fileName) cannot be read"
            return r
        case .loaded(let left):
            guard !left.isEmpty else { return nil }
            record = left
            log("mic: \(MicMuteStore.fileName) from an earlier run (active \(left.active), \(left.devices.count) device(s)); restoring")
            return unmute()
        }
    }

    @discardableResult
    public func mute() -> Report {
        let wasActive = record.active
        record.active = true
        let report = silenceAll()
        if report.journalError != nil, !wasActive {
            // Nothing was changed: the mute is refused.
            record.active = false
        }
        return report
    }

    @discardableResult
    public func unmute() -> Report {
        record.active = false
        var report = restorePresent()
        if let e = persist() { report.journalError = e }
        return report
    }

    @discardableResult
    public func toggle() -> Report { isMuted ? unmute() : mute() }

    /// A device appeared or went away, or an input control changed.
    @discardableResult
    public func devicesChanged() -> Report {
        if record.active { return silenceAll() }
        guard !record.devices.isEmpty else { return Report() }
        var report = restorePresent()
        if let e = persist() { report.journalError = e }
        return report
    }

    /// The state of the inputs now.
    public func status() -> Status {
        var live: [String] = []
        if record.active {
            for d in hardware.devices() where d.hasInput {
                if !MicMutePlan.isSilenced(hardware.inputControls(of: d.id), channels: hardware.inputChannels(of: d.id)) {
                    live.append(d.name)
                }
            }
        }
        let pending = record.active ? [] : record.devices.values.map(\.name).sorted()
        return Status(muted: record.active, live: live, pending: pending, journalError: lastJournalError)
    }

    // MARK: Steps

    private func silenceAll() -> Report {
        var report = Report()
        var work: [(AudioDevice, [InputControl])] = []
        var next = record
        for d in hardware.devices() where d.hasInput {
            let p = MicMutePlan.plan(hardware.inputControls(of: d.id), channels: hardware.inputChannels(of: d.id))
            switch p.coverage {
            case .none: report.cannotMute.append(d.name); continue
            case .partial: report.partial.append(d.name)
            case .full: break
            }
            let loud = p.targets.filter { !$0.isSilent }
            guard !loud.isEmpty else { continue }
            // Keep the first saved value of each control: a device silenced
            // earlier by FreeDesk and turned up by another app gets its value
            // from before FreeDesk's mute back.
            var saved = next.devices[d.uid] ?? .init(name: d.name, previous: [])
            for t in p.targets where !saved.previous.contains(where: { $0.kind == t.kind && $0.element == t.element }) {
                saved.previous.append(t)
            }
            next.devices[d.uid] = saved
            work.append((d, loud))
        }
        // The record with every value is on disk before the first device
        // changes; without it nothing changes.
        if !work.isEmpty || next != record {
            do {
                try store.save(next)
                lastJournalError = nil
            } catch {
                let message = "cannot write \(MicMuteStore.fileName): \(error.localizedDescription)"
                lastJournalError = message
                report.journalError = message
                log("mic: \(message); no input was muted")
                return report
            }
        }
        record = next
        for (d, loud) in work {
            var ok = true
            for c in loud where !hardware.setInput(c.kind, element: c.element, value: c.silentValue, on: d.id) { ok = false }
            if ok { report.changed.append(d.name) } else { report.failed.append(d.name) }
        }
        if !report.changed.isEmpty { log("mic: muted \(report.changed.joined(separator: ", "))") }
        if !report.failed.isEmpty { log("mic: CoreAudio refused to mute \(report.failed.joined(separator: ", "))") }
        if !report.partial.isEmpty { log("mic: only some channels of \(report.partial.joined(separator: ", ")) can be muted") }
        return report
    }

    private func restorePresent() -> Report {
        var report = Report()
        let present = Dictionary(hardware.devices().filter(\.hasInput).map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        for (uid, saved) in record.devices.sorted(by: { $0.key < $1.key }) {
            guard let d = present[uid] else { continue }
            // Keep each value that CoreAudio refused; drop the confirmed ones.
            let refused = saved.previous.filter { !hardware.setInput($0.kind, element: $0.element, value: $0.value, on: d.id) }
            if refused.isEmpty {
                report.changed.append(d.name)
                record.devices[uid] = nil
            } else {
                report.failed.append(d.name)
                record.devices[uid] = .init(name: saved.name, previous: refused)
            }
        }
        report.pending = record.devices.values.map(\.name).sorted()
        if !report.changed.isEmpty { log("mic: restored \(report.changed.joined(separator: ", "))") }
        if !report.failed.isEmpty { log("mic: CoreAudio refused to restore \(report.failed.joined(separator: ", ")); kept to try again") }
        if !report.pending.isEmpty {
            log("mic: earlier values of \(report.pending.joined(separator: ", ")) are kept until they can be restored (device connected)")
        }
        return report
    }

    /// Writes the record; returns the error text on failure.
    private func persist() -> String? {
        do {
            try store.save(record)
            lastJournalError = nil
            return nil
        } catch {
            let message = "cannot write \(MicMuteStore.fileName): \(error.localizedDescription)"
            lastJournalError = message
            log("mic: \(message)")
            return message
        }
    }
}

/// The sound output list of the controls panel.
public struct AudioOutputRow: Equatable, Sendable {
    public var id: UInt32
    public var uid: String
    public var name: String
    public var isCurrent: Bool
}

public enum AudioOutputs {
    /// The devices macOS's Sound settings offer as outputs, in CoreAudio's
    /// order, with the current default marked.
    public static func rows(_ devices: [AudioDevice], current: UInt32?) -> [AudioOutputRow] {
        devices.filter { $0.hasOutput && $0.selectableOutput }
            .map { AudioOutputRow(id: $0.id, uid: $0.uid, name: $0.name, isCurrent: $0.id == current) }
    }

    /// Whether the alert and sound-effect device follows the switch. It
    /// follows when it was the same device as the earlier default output
    /// (macOS's "Selected sound output device"); a separate choice is kept.
    public static func moveSystemOutput(previousDefault: UInt32?, system: UInt32?) -> Bool {
        guard let system else { return true }
        return system == previousDefault
    }

    /// Switches the default output (and the system output when it followed
    /// the default). Returns a message on failure.
    public static func select(_ device: UInt32, on hardware: AudioHardware) -> String? {
        let previous = hardware.defaultOutput()
        guard previous != device else { return nil }
        let moveSystem = moveSystemOutput(previousDefault: previous, system: hardware.systemOutput())
        guard hardware.setDefaultOutput(device) else { return "macOS refused the output device" }
        if moveSystem, !hardware.setSystemOutput(device) {
            return "the output changed, but macOS refused the alert-sound device"
        }
        return nil
    }
}
