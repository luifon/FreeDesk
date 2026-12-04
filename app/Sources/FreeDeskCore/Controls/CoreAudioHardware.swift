import CoreAudio
import Foundation

/// `AudioHardware` with the public CoreAudio property API
/// (`AudioObjectGetPropertyData` / `AudioObjectSetPropertyData`).
///
/// `onChange` is called on the main queue when the device list, the
/// default output, or an input device's mute or volume changes. FreeDesk
/// and `FreeDeskDockGuard restore-mic` use it.
public final class CoreAudioHardware: AudioHardware {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    public var onChange: (() -> Void)?

    public init() {}
    private var listenedDevices: Set<AudioObjectID> = []
    private var listening = false

    // MARK: Devices

    public func devices() -> [AudioDevice] {
        deviceIds().compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? uid
            let hasInput = streamCount(id, kAudioObjectPropertyScopeInput) > 0
            let hasOutput = streamCount(id, kAudioObjectPropertyScopeOutput) > 0
            let hidden = uint32(id, kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal) == 1
            let canBeDefault = uint32(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) == 1
            return AudioDevice(id: id, uid: uid, name: name, hasInput: hasInput, hasOutput: hasOutput,
                               selectableOutput: hasOutput && canBeDefault && !hidden)
        }
    }

    private func deviceIds() -> [AudioObjectID] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private func streamCount(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var address = Self.address(kAudioDevicePropertyStreams, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    private func channelCount(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    // MARK: Input controls

    public func inputChannels(of device: UInt32) -> Int { channelCount(device, kAudioObjectPropertyScopeInput) }

    public func inputControls(of device: UInt32) -> [InputControl] {
        let channels = channelCount(device, kAudioObjectPropertyScopeInput)
        var out: [InputControl] = []
        for element in 0...UInt32(max(0, channels)) {
            if let v = settableValue(device, kAudioDevicePropertyMute, element, isUInt32: true) {
                out.append(InputControl(kind: .mute, element: element, value: v))
            }
            if let v = settableValue(device, kAudioDevicePropertyVolumeScalar, element, isUInt32: false) {
                out.append(InputControl(kind: .volume, element: element, value: v))
            }
        }
        return out
    }

    private func settableValue(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ element: UInt32,
                               isUInt32: Bool) -> Float? {
        var address = Self.address(selector, kAudioObjectPropertyScopeInput, element)
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue else { return nil }
        if isUInt32 {
            var v: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &v) == noErr else { return nil }
            return Float(v)
        }
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &v) == noErr else { return nil }
        return v
    }

    public func setInput(_ kind: InputControl.Kind, element: UInt32, value: Float, on device: UInt32) -> Bool {
        switch kind {
        case .mute:
            var address = Self.address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput, element)
            var v: UInt32 = value >= 0.5 ? 1 : 0
            return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
        case .volume:
            var address = Self.address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, element)
            var v = Float32(min(1, max(0, value)))
            return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
        }
    }

    // MARK: Outputs

    public func defaultOutput() -> UInt32? { uint32(system, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal) }
    public func systemOutput() -> UInt32? { uint32(system, kAudioHardwarePropertyDefaultSystemOutputDevice, kAudioObjectPropertyScopeGlobal) }

    public func setDefaultOutput(_ device: UInt32) -> Bool { setSystemProperty(kAudioHardwarePropertyDefaultOutputDevice, device) }
    public func setSystemOutput(_ device: UInt32) -> Bool { setSystemProperty(kAudioHardwarePropertyDefaultSystemOutputDevice, device) }

    private func setSystemProperty(_ selector: AudioObjectPropertySelector, _ device: AudioObjectID) -> Bool {
        var address = Self.address(selector)
        var v = device
        return AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &v) == noErr
    }

    // MARK: Change listeners

    /// Listens for device list and default output changes, and for mute and
    /// volume changes of every input device (updated when devices change).
    public func startListening() {
        guard !listening else { return }
        listening = true
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(system, &address, .main) { [weak self] _, _ in
                self?.listenToInputs()
                self?.onChange?()
            }
        }
        listenToInputs()
    }

    private func listenToInputs() {
        for d in devices() where d.hasInput && !listenedDevices.contains(d.id) {
            listenedDevices.insert(d.id)
            let channels = channelCount(d.id, kAudioObjectPropertyScopeInput)
            for element in 0...UInt32(max(0, channels)) {
                for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
                    var address = Self.address(selector, kAudioObjectPropertyScopeInput, element)
                    guard AudioObjectHasProperty(d.id, &address) else { continue }
                    AudioObjectAddPropertyListenerBlock(d.id, &address, .main) { [weak self] _, _ in self?.onChange?() }
                }
            }
        }
        // Ids of removed devices are not reused while the system runs; the
        // listeners of a removed device are removed by CoreAudio with it.
        let present = Set(deviceIds())
        listenedDevices.formIntersection(present)
    }

    // MARK: Helpers

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                _ element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32? {
        var address = Self.address(selector, scope)
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &v) == noErr else { return nil }
        return v
    }

    private func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = Self.address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
