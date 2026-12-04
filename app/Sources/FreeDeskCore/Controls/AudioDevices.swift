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

/// Access to the audio hardware. The app implements it with CoreAudio; the
/// tests with a fake.
public protocol AudioHardware: AnyObject {
    func devices() -> [AudioDevice]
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

/// Which input controls FreeDesk changes to silence a device.
///
/// 1. The mute control of the main element, when settable.
/// 2. Otherwise the mute control of every channel that has one.
/// 3. Otherwise the volume of the main element (set to 0).
/// 4. Otherwise the volume of every channel.
/// A device with none of these cannot be muted by FreeDesk.
public enum MicMutePlan {
    /// The controls to change, with their current values.
    public static func targets(_ controls: [InputControl]) -> [InputControl] {
        let mutes = controls.filter { $0.kind == .mute }
        if let main = mutes.first(where: { $0.element == 0 }) { return [main] }
        if !mutes.isEmpty { return mutes }
        let volumes = controls.filter { $0.kind == .volume }
        if let main = volumes.first(where: { $0.element == 0 }) { return [main] }
        return volumes
    }

    public static func canMute(_ controls: [InputControl]) -> Bool { !targets(controls).isEmpty }

    /// True when every target control is at its silent value.
    public static func isSilenced(_ controls: [InputControl]) -> Bool {
        let t = targets(controls)
        return !t.isEmpty && t.allSatisfy(\.isSilent)
    }
}

/// What FreeDesk changed to mute the microphones: the earlier value of each
/// control, by device UID. Saved in `mic-mute.json` before any device is
/// changed, so a FreeDesk that crashes while muted restores the devices at
/// its next start (launchd starts it again).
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
    /// By device UID. While `active` is false, the entries are devices that
    /// were not connected at unmute time; they are restored when they appear.
    public var devices: [String: Device]

    public init(active: Bool = false, devices: [String: Device] = [:]) {
        self.active = active
        self.devices = devices
    }

    public var isEmpty: Bool { !active && devices.isEmpty }
}

/// Reads and writes `mic-mute.json` (temporary file + rename). The file
/// exists only while there is something to restore.
public struct MicMuteStore: Sendable {
    public static let fileName = "mic-mute.json"
    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() -> MicMuteRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let r = try? JSONDecoder().decode(MicMuteRecord.self, from: data), r.format == MicMuteRecord.format else {
            return nil
        }
        return r
    }

    public func save(_ record: MicMuteRecord) throws {
        if record.isEmpty {
            try? FileManager.default.removeItem(at: url)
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
/// - `mute()` saves each device's earlier control values in the record,
///   writes the record, then silences the device (`MicMutePlan`).
/// - While muted, `devicesChanged()` (a device appeared, or a control
///   changed) silences every input that is not silent, including new
///   devices and inputs that another app turned up again.
/// - `unmute()` puts the saved values back. A device that is not connected
///   keeps its entry and gets its values back when it appears.
/// - `restoreAtStart()` unmutes a record left by a FreeDesk that ended
///   without unmuting (crash, kill).
///
/// Call every method on one thread (the app uses the main thread).
public final class MicMuteController {
    public struct Report: Equatable, Sendable {
        /// Names of devices that FreeDesk silenced or restored.
        public var changed: [String] = []
        /// Names of input devices that have no mute or volume control.
        public var cannotMute: [String] = []
        /// Names of devices where CoreAudio refused a change.
        public var failed: [String] = []
        public init() {}
    }

    private let hardware: AudioHardware
    private let store: MicMuteStore
    private let log: (String) -> Void
    public private(set) var record: MicMuteRecord

    public init(hardware: AudioHardware, store: MicMuteStore, log: @escaping (String) -> Void = { _ in }) {
        self.hardware = hardware
        self.store = store
        self.log = log
        record = MicMuteRecord()
    }

    public var isMuted: Bool { record.active }

    /// Reads a record left by an earlier run and unmutes it.
    @discardableResult
    public func restoreAtStart() -> Report? {
        guard let left = store.load(), !left.isEmpty else { return nil }
        record = left
        log("mic: \(MicMuteStore.fileName) from an earlier run (active \(left.active), \(left.devices.count) device(s)); restoring")
        return unmute()
    }

    @discardableResult
    public func mute() -> Report {
        record.active = true
        return silenceAll()
    }

    @discardableResult
    public func unmute() -> Report {
        record.active = false
        let report = restorePresent()
        persist()
        return report
    }

    @discardableResult
    public func toggle() -> Report { isMuted ? unmute() : mute() }

    /// A device appeared or went away, or an input control changed.
    @discardableResult
    public func devicesChanged() -> Report {
        if record.active { return silenceAll() }
        guard !record.devices.isEmpty else { return Report() }
        let report = restorePresent()
        persist()
        return report
    }

    /// Input devices and whether each is silent now.
    public func inputs() -> [(device: AudioDevice, silenced: Bool, canMute: Bool)] {
        hardware.devices().filter(\.hasInput).map { d in
            let c = hardware.inputControls(of: d.id)
            return (d, MicMutePlan.isSilenced(c), MicMutePlan.canMute(c))
        }
    }

    // MARK: Steps

    private func silenceAll() -> Report {
        var report = Report()
        var pending: [(AudioDevice, [InputControl])] = []
        for d in hardware.devices() where d.hasInput {
            let targets = MicMutePlan.targets(hardware.inputControls(of: d.id))
            if targets.isEmpty {
                report.cannotMute.append(d.name)
                continue
            }
            let loud = targets.filter { !$0.isSilent }
            guard !loud.isEmpty else { continue }
            // Keep the first saved values: a device silenced earlier by
            // FreeDesk and turned up by another app gets its values from
            // before FreeDesk's mute back.
            if record.devices[d.uid] == nil {
                record.devices[d.uid] = .init(name: d.name, previous: targets)
            } else {
                var saved = record.devices[d.uid]!
                for t in targets where !saved.previous.contains(where: { $0.kind == t.kind && $0.element == t.element }) {
                    saved.previous.append(t)
                }
                record.devices[d.uid] = saved
            }
            pending.append((d, loud))
        }
        // The record is on disk before the first device changes.
        persist()
        for (d, loud) in pending {
            var ok = true
            for c in loud where !hardware.setInput(c.kind, element: c.element, value: c.silentValue, on: d.id) { ok = false }
            if ok { report.changed.append(d.name) } else { report.failed.append(d.name) }
        }
        if !report.changed.isEmpty { log("mic: muted \(report.changed.joined(separator: ", "))") }
        if !report.failed.isEmpty { log("mic: CoreAudio refused to mute \(report.failed.joined(separator: ", "))") }
        return report
    }

    private func restorePresent() -> Report {
        var report = Report()
        let present = Dictionary(hardware.devices().filter(\.hasInput).map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        for (uid, saved) in record.devices.sorted(by: { $0.key < $1.key }) {
            guard let d = present[uid] else { continue }
            var ok = true
            for c in saved.previous where !hardware.setInput(c.kind, element: c.element, value: c.value, on: d.id) { ok = false }
            if ok {
                report.changed.append(d.name)
            } else {
                report.failed.append(d.name)
            }
            // A refused restore is not tried again forever; it is logged.
            record.devices[uid] = nil
        }
        if !report.changed.isEmpty { log("mic: restored \(report.changed.joined(separator: ", "))") }
        if !report.failed.isEmpty { log("mic: CoreAudio refused to restore \(report.failed.joined(separator: ", "))") }
        if !record.devices.isEmpty {
            log("mic: kept saved values for \(record.devices.values.map(\.name).sorted().joined(separator: ", ")) until connected")
        }
        return report
    }

    private func persist() {
        do { try store.save(record) } catch { log("mic: cannot write \(MicMuteStore.fileName): \(error)") }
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
