import AppKit
import Carbon.HIToolbox
import FreeDeskCore
import IOKit

/// Receives the dictation hotkeys (`dictation.pt`, `dictation.en`).
///
/// 1. Each hotkey is registered with Carbon's `RegisterEventHotKey` (no
///    permission needed).
/// 2. When macOS refuses one (macOS 15 and later can refuse hotkeys whose
///    only modifiers are Option and Shift), FreeDesk reads that key with a
///    `CGEventTap` on the session instead. The tap removes the matching
///    key-down, its repeats and its key-up, so the focused app does not also
///    receive them. The tap needs Accessibility.
///
/// `FREEDESK_DICTATION_KEYS=tap` uses the event tap for both keys (to test
/// that path). The log and the controls panel say which path is active.
///
/// While an app holds macOS Secure Input, the event tap receives no key
/// events; Carbon hotkeys still work (checked on macOS 27.2). FreeDesk then
/// ignores the keys on both paths (`DictationMachine`), and
/// `SecureInputWatch` shows the pause.
///
/// When the event tap cannot start (no Accessibility), the listener checks
/// the permission every 3 seconds and starts the tap once it is granted.
@MainActor
final class DictationKeyListener {
    var onPress: ((DictationLanguage) -> Void)?
    /// The paths changed after `apply` (the event tap started later).
    var onPathsChanged: (() -> Void)?
    private var forceTap = false
    private var permissionTimer: Timer?
    /// The active path for each language, and problems to show.
    private(set) var paths: [DictationLanguage: DictationKeyPath] = [:]
    private(set) var problems: [String] = []

    private var keys = DictationKeys(pt: nil, en: nil)
    private var hotkeyRefs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    /// The key codes whose key-down the tap removed, so it also removes
    /// their key-up.
    fileprivate var swallowedKeyUps: Set<Int64> = []
    fileprivate var tapKeys = DictationKeys(pt: nil, en: nil)
    /// "FDdc": the signature of the dictation hotkey ids (the workspace
    /// hotkeys use another signature, so each handler passes the other's
    /// events on).
    fileprivate static let signature: OSType = 0x4644_6463

    /// Registers `keys`, replacing the earlier ones.
    func apply(_ keys: DictationKeys, forceTap: Bool) {
        let unavailable = paths.values.contains(DictationKeyPath.none)
        guard keys != self.keys || forceTap != self.forceTap || unavailable || paths.isEmpty && !keys.all.isEmpty else { return }
        removeAll()
        self.keys = keys
        self.forceTap = forceTap
        problems = keys.problems
        var needTap: [DictationLanguage] = []
        for (language, hotkey) in keys.all {
            if forceTap { needTap.append(language); continue }
            switch register(hotkey, language) {
            case nil:
                paths[language] = .hotkey
            case let status?:
                freedeskLog("dictation: RegisterEventHotKey refused \(hotkey.symbols) (status \(status)); using the event tap")
                needTap.append(language)
            }
        }
        if !needTap.isEmpty {
            tapKeys = DictationKeys(pt: needTap.contains(.pt) ? keys.pt : nil, en: needTap.contains(.en) ? keys.en : nil)
            if startTap() {
                for l in needTap { paths[l] = .eventTap }
            } else {
                for l in needTap { paths[l] = DictationKeyPath.none }
                problems.append("the event tap for \(needTap.map(\.rawValue).joined(separator: ", ")) could not start: FreeDesk needs Accessibility")
            }
        }
        for (language, hotkey) in keys.all {
            freedeskLog("dictation: \(language.rawValue) key \(hotkey.symbols) via \(paths[language]?.rawValue ?? "none")")
        }
        watchPermission(paths.values.contains(DictationKeyPath.none))
    }

    /// Checks Accessibility every 3 seconds while a key has no path, and
    /// registers the keys again once it is granted.
    private func watchPermission(_ on: Bool) {
        guard on else {
            permissionTimer?.invalidate()
            permissionTimer = nil
            return
        }
        guard permissionTimer == nil else { return }
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted() else { return }
                freedeskLog("dictation: Accessibility granted; starting the event tap")
                self.permissionTimer?.invalidate()
                self.permissionTimer = nil
                let keys = self.keys
                self.keys = DictationKeys(pt: nil, en: nil)
                self.apply(keys, forceTap: self.forceTap)
                self.onPathsChanged?()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        permissionTimer = t
    }

    func removeAll() {
        for ref in hotkeyRefs { UnregisterEventHotKey(ref) }
        hotkeyRefs.removeAll()
        stopTap()
        watchPermission(false)
        paths = [:]
        problems = []
        keys = DictationKeys(pt: nil, en: nil)
    }

    // MARK: Carbon hotkey

    /// Returns nil on success, otherwise the OSStatus.
    private func register(_ hotkey: Hotkey, _ language: DictationLanguage) -> OSStatus? {
        installHandler()
        let code = hotkey.keyCode
        guard code >= 0 else { return OSStatus(paramErr) }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: language == .pt ? 1 : 2)
        let status = RegisterEventHotKey(UInt32(code), Self.carbonModifiers(hotkey.modifiers), id,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return status == noErr ? OSStatus(paramErr) : status }
        hotkeyRefs.append(ref)
        return nil
    }

    private static func carbonModifiers(_ m: Hotkey.Modifiers) -> UInt32 {
        var out: UInt32 = 0
        if m.contains(.command) { out |= UInt32(cmdKey) }
        if m.contains(.option) { out |= UInt32(optionKey) }
        if m.contains(.control) { out |= UInt32(controlKey) }
        if m.contains(.shift) { out |= UInt32(shiftKey) }
        return out
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyId = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyId)
            guard status == noErr, hotKeyId.signature == DictationKeyListener.signature else { return OSStatus(eventNotHandledErr) }
            let language: DictationLanguage = hotKeyId.id == 1 ? .pt : .en
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ControlsCenter.shared.keys.onPress?(language) }
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, nil, &handler)
    }

    // MARK: Event tap

    private func startTap() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, _ in
            // Runs on the main run loop (the source is added there).
            MainActor.assumeIsolated { ControlsCenter.shared.keys.handleTap(type, event) }
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: CGEventMask(mask), callback: callback, userInfo: nil) else {
            freedeskLog("dictation: CGEvent.tapCreate failed (Accessibility not granted?)")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        tapSource = source
        return true
    }

    private func stopTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        swallowedKeyUps.removeAll()
        tapKeys = DictationKeys(pt: nil, en: nil)
    }

    fileprivate func handleTap(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a slow tap off; turn it on again.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            freedeskLog("dictation: the event tap was turned off by macOS (\(type.rawValue)); turned on again")
            return Unmanaged.passUnretained(event)
        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            guard let language = tapKeys.match(keyCode: Int(code), flags: event.flags.rawValue) else {
                return Unmanaged.passUnretained(event)
            }
            swallowedKeyUps.insert(code)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                DispatchQueue.main.async { [weak self] in self?.onPress?(language) }
            }
            return nil
        case .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if swallowedKeyUps.remove(code) != nil { return nil }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }
}

/// Watches macOS Secure Input (`IsSecureEventInputEnabled`) once a second
/// while a dictation key is set, and finds the app that holds it
/// (`kCGSSessionSecureInputPID` in the registry's `IOConsoleUsers`).
@MainActor
final class SecureInputWatch {
    private(set) var isOn = false
    private(set) var holder: String?
    var onChange: (() -> Void)?
    private var timer: Timer?

    func setActive(_ active: Bool) {
        if active, timer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            t.tolerance = 0.3
            RunLoop.main.add(t, forMode: .common)
            timer = t
            check()
        } else if !active {
            timer?.invalidate()
            timer = nil
            if isOn {
                isOn = false
                holder = nil
                onChange?()
            }
        }
    }

    private func check() {
        let on = IsSecureEventInputEnabled()
        guard on != isOn else { return }
        isOn = on
        holder = on ? Self.holderName() : nil
        freedeskLog(on ? "dictation: Secure Input on\(holder.map { " (held by \($0))" } ?? ""); dictation keys paused"
                       : "dictation: Secure Input off; dictation keys work again")
        onChange?()
    }

    static func holderName() -> String? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]] else { return nil }
        for user in users {
            guard let pid = SecureInputText.holderPid(user["kCGSSessionSecureInputPID"]) else { continue }
            if let app = NSRunningApplication(processIdentifier: pid) {
                return app.localizedName ?? app.bundleIdentifier ?? "process \(pid)"
            }
            var name = [CChar](repeating: 0, count: 1024)
            if proc_name(pid, &name, UInt32(name.count)) > 0 { return String(cString: name) }
            return "process \(pid)"
        }
        return nil
    }
}
