import AppKit
import Carbon.HIToolbox
import FreeDeskCore

/// Global hotkeys through Carbon's `RegisterEventHotKey`. It needs no
/// permission. Hotkeys with Command or Control keep working while another
/// app holds Secure Input (plan section 7).
///
/// Hotkeys are registered in named groups: a part replaces its whole group
/// when its configuration changes (`set(group:hotkeys:)`), without touching
/// the hotkeys of other parts.
@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    struct Registration {
        var hotkey: Hotkey
        var action: () -> Void
    }

    private var handlerInstalled = false
    private var nextId: UInt32 = 1
    private var groups: [String: [(id: UInt32, ref: EventHotKeyRef)]] = [:]
    fileprivate var actions: [UInt32: () -> Void] = [:]
    /// "FDsk": the signature of FreeDesk's hotkey ids.
    private static let signature: OSType = 0x4644_736B

    /// Replaces the hotkeys of `group`. Returns a message for each hotkey that
    /// macOS refused (for example one that another app registered first).
    @discardableResult
    func set(group: String, hotkeys: [Registration]) -> [String] {
        installHandler()
        for entry in groups[group] ?? [] {
            UnregisterEventHotKey(entry.ref)
            actions[entry.id] = nil
        }
        groups[group] = []
        var problems: [String] = []
        for registration in hotkeys {
            let code = registration.hotkey.keyCode
            guard code >= 0 else {
                problems.append("\(registration.hotkey): unknown key")
                continue
            }
            let id = nextId
            nextId += 1
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(code), Self.carbonModifiers(registration.hotkey.modifiers),
                                             EventHotKeyID(signature: Self.signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else {
                problems.append("\(registration.hotkey.symbols): macOS refused the hotkey (status \(status)); another app may use it")
                continue
            }
            actions[id] = registration.action
            groups[group, default: []].append((id, ref))
        }
        return problems
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyId = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyId)
            guard status == noErr, hotKeyId.signature == HotkeyCenter.signature else { return OSStatus(eventNotHandledErr) }
            let id = hotKeyId.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotkeyCenter.shared.actions[id]?() }
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, nil, nil)
    }

    static func carbonModifiers(_ m: Hotkey.Modifiers) -> UInt32 {
        var out: UInt32 = 0
        if m.contains(.command) { out |= UInt32(cmdKey) }
        if m.contains(.option) { out |= UInt32(optionKey) }
        if m.contains(.control) { out |= UInt32(controlKey) }
        if m.contains(.shift) { out |= UInt32(shiftKey) }
        return out
    }
}
