import AppKit
import AVFoundation
import Combine
import FreeDeskCore

/// The controls of W8: dictation, microphone mute for every app, and the
/// sound output. One instance for the whole app; the controls widget, the
/// notch (P6) and quick actions (W7) use it.
///
/// Dictation (the rules of the earlier Hammerspoon setup, `DictationMachine`):
/// a dictation key or a pt / en button runs `<command> start`; either key
/// runs `<command> stop <lang>` with the language of the key that started.
/// The command's standard output is put on the clipboard, ⌘V is posted to
/// the focused app (`CGEvent`; needs Accessibility), and the earlier
/// clipboard contents are put back 0.4 s later (`ClipboardRestore`).
/// The recorder runs as FreeDesk's child, so macOS asks for the Microphone
/// permission for FreeDesk.
///
/// Microphone mute (`MicMuteController`): every input device is muted (or
/// set to volume 0 when it has no mute control), devices that appear while
/// muted are muted too, and unmute restores each device's earlier values.
/// Quitting FreeDesk unmutes; after a crash, the next start unmutes from
/// `mic-mute.json`.
///
/// For the notch: `phase` publishes the dictation state (language, recording
/// or transcribing, start time).
@MainActor
final class ControlsCenter {
    static let shared = ControlsCenter()

    let keys = DictationKeyListener()
    let secureInput = SecureInputWatch()
    /// Publishes after every change the tile or the panel shows.
    let changed = PassthroughSubject<Void, Never>()
    /// The dictation state, for the notch and the tile.
    let phase = CurrentValueSubject<DictationPhase, Never>(.idle)

    private(set) var isMock = false
    private var started = false
    private var hardware: AudioHardware!
    private var coreAudio: CoreAudioHardware?
    private(set) var mic: MicMuteController!
    private var machine = DictationMachine()
    private var command: [String] = []
    private var settings = DictationSettings()
    /// A short message about the last mute change, and one about the last
    /// output change.
    private(set) var micNotice: DictationNotice?
    private(set) var outputNotice: DictationNotice?
    private var tick: Timer?

    // MARK: Start and configuration

    /// Called by the controls widget at start (it is a background widget)
    /// and after every configuration change.
    func configure(_ config: FreeDeskConfig, mock: Bool) {
        if !started { start(mock: mock) }
        settings = config.dictation
        command = config.dictation.command
        guard !isMock else { return }
        let keySet = DictationKeys(config.dictation)
        keys.apply(keySet, forceTap: ProcessInfo.processInfo.environment["FREEDESK_DICTATION_KEYS"] == "tap")
        for p in keys.problems { freedeskLog("dictation: \(p)") }
        // Secure Input matters only for keys that it stops (event-tap keys
        // without Command or Control).
        dictationKeys = keySet
        secureInput.setActive(!keySet.pausedBySecureInput(paths: keys.paths).isEmpty)
        changed.send()
    }

    private func start(mock: Bool) {
        started = true
        isMock = mock
        let folder = FreeDeskPaths.standard.supportDirectory
        if mock {
            let fake = MockAudioHardware()
            hardware = fake
            mic = MicMuteController(hardware: fake, store: MicMuteStore(url: folder.appendingPathComponent("mic-mute.mock.json")))
            applyMockState(ProcessInfo.processInfo.environment["FREEDESK_MOCK_CONTROLS"] ?? "")
        } else {
            let audio = CoreAudioHardware()
            coreAudio = audio
            hardware = audio
            mic = MicMuteController(hardware: audio, store: MicMuteStore(url: folder.appendingPathComponent(MicMuteStore.fileName)),
                                    log: freedeskLog)
            mic.restoreAtStart()
            audio.onChange = { [weak self] in
                guard let self else { return }
                let report = self.mic.devicesChanged()
                if !report.changed.isEmpty, self.mic.isMuted {
                    self.micNotice = DictationNotice(text: "Muted \(report.changed.joined(separator: ", ")) too", isError: false, at: Date())
                    self.changedWithNotice()
                } else {
                    self.changed.send()
                }
            }
            audio.startListening()
            keys.onPress = { [weak self] language in self?.toggleDictation(language) }
            secureInput.onChange = { [weak self] in self?.changed.send() }
            // Quitting FreeDesk (Quit, SIGTERM from launchd or freedesk-off:
            // both end in exit()) unmutes and stops a running recorder.
            atexit {
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { ControlsCenter.shared.quitting() }
            }
        }
    }

    private func quitting() {
        if mic?.isMuted == true || mic?.record.devices.isEmpty == false {
            mic.unmute()
            freedeskLog("mic: unmuted on quit")
        }
        if case .recording(let language, _) = machine.phase, let argv = DictationCommand.stop(command, language: language) {
            // The recorder would keep running without FreeDesk; stop it in
            // its own session (the text is not pasted).
            freedeskLog("dictation: FreeDesk quits during a recording; stopping the recorder")
            DetachedProcess.spawn([resolve(argv[0])] + argv.dropFirst())
        }
    }

    // MARK: Dictation

    var dictationPhase: DictationPhase { machine.phase }
    func dictationNotice(now: Date = Date()) -> DictationNotice? { machine.visibleNotice(now: now) }
    var dictationSettings: DictationSettings { settings }
    var commandConfigured: Bool { DictationCommand.start(command) != nil }

    /// A dictation key or a pt / en button.
    func toggleDictation(_ language: DictationLanguage) {
        if isMock {
            mockToggle(language)
            return
        }
        // Before the first recording, ask for the Microphone permission
        // (the recorder is FreeDesk's child, so macOS asks for FreeDesk).
        if machine.phase == .idle, commandConfigured {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if granted { ControlsCenter.shared.toggleDictation(language) } else {
                                ControlsCenter.shared.denyMicrophone()
                            }
                        }
                    }
                }
                return
            case .denied, .restricted:
                denyMicrophone()
                return
            default:
                break
            }
        }
        let effect = machine.press(language, commandConfigured: commandConfigured, now: Date())
        switch effect {
        case .none:
            if machine.phase.isTranscribing { freedeskLog("dictation: key ignored while transcribing") }
        case .runStart(let run):
            guard let argv = DictationCommand.start(command) else { break }
            if mic.isMuted {
                machine.setNotice("The microphone is muted: this recording is silent", isError: true, now: Date())
            }
            freedeskLog("dictation: start \(language.rawValue)")
            runCommand(argv, timeout: DictationCommand.startTimeout) { [weak self] outcome in
                guard let self else { return }
                if case .failure(let message) = outcome { freedeskLog("dictation: start failed: \(message)") }
                if case .failure(let message) = outcome {
                    self.machine.startFinished(run: run, failure: message, now: Date())
                    self.publish()
                }
            }
        case .runStop(let started, let run):
            guard let argv = DictationCommand.stop(command, language: started) else { break }
            freedeskLog("dictation: stop \(started.rawValue)")
            runCommand(argv, timeout: DictationCommand.stopTimeout) { [weak self] outcome in
                guard let self else { return }
                let result: Result<String, DictationFailure>
                switch outcome {
                case .success(let output): result = .success(output)
                case .failure(let message):
                    freedeskLog("dictation: stop failed: \(message)")
                    result = .failure(DictationFailure(message))
                }
                if let text = self.machine.stopFinished(run: run, outcome: result, now: Date()) {
                    self.paste(text)
                } else {
                    freedeskLog("dictation: nothing to paste (\(self.machine.notice?.text ?? ""))")
                }
                self.publish()
            }
        }
        publish()
    }

    private func denyMicrophone() {
        machine.setNotice("FreeDesk has no Microphone access: allow it in System Settings › Privacy & Security › Microphone",
                          isError: true, now: Date())
        freedeskLog("dictation: Microphone access denied for FreeDesk; not recording")
        publish()
    }

    private func publish() {
        if phase.value != machine.phase { phase.send(machine.phase) }
        updateTick()
        changedWithNotice()
    }

    /// Publishes a change now and again when a message shown now expires,
    /// so the tile and the panel drop it.
    private func changedWithNotice() {
        changed.send()
        DispatchQueue.main.asyncAfter(deadline: .now() + DictationNotice.lifetime + 0.1) { [weak self] in
            MainActor.assumeIsolated { self?.changed.send() }
        }
    }

    /// A one-second redraw while recording or transcribing (elapsed time).
    private func updateTick() {
        let busy = machine.phase != .idle
        if busy, tick == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed.send() }
            }
            t.tolerance = 0.2
            RunLoop.main.add(t, forMode: .common)
            tick = t
        } else if !busy {
            tick?.invalidate()
            tick = nil
        }
    }

    private func resolve(_ program: String) -> String {
        let home = NSHomeDirectory()
        let search = CommandLocator.searchPath(environmentPath: ProcessInfo.processInfo.environment["PATH"], home: home)
        return CommandLocator.locate(program, searchPath: search, home: home) ?? program
    }

    private func runCommand(_ argv: [String], timeout: TimeInterval,
                            completion: @escaping @MainActor (CommandRunner.Outcome) -> Void) {
        let home = NSHomeDirectory()
        let search = CommandLocator.searchPath(environmentPath: ProcessInfo.processInfo.environment["PATH"], home: home)
        guard let program = CommandLocator.locate(argv[0], searchPath: search, home: home) else {
            completion(.failure("program \(argv[0]) not found"))
            return
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = search.joined(separator: ":")
        CommandRunner.run(program: program, arguments: Array(argv.dropFirst()), environment: env, timeout: timeout) { outcome in
            MainActor.assumeIsolated { completion(outcome) }
        }
    }

    // MARK: Paste

    /// Puts `text` on the clipboard, posts ⌘V, and puts the earlier
    /// clipboard contents back after `ClipboardRestore.delay`.
    private func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved = Self.copyItems(pb)
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Clipboard history apps skip transient items (nspasteboard.org).
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
        let ours = pb.changeCount
        guard AXIsProcessTrusted() else {
            machine.setNotice("The text is on the clipboard; FreeDesk needs Accessibility to paste it", isError: true, now: Date())
            freedeskLog("dictation: no Accessibility permission; the text stays on the clipboard")
            return
        }
        Self.postCommandV()
        freedeskLog("dictation: pasted \(text.count) characters into \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "the focused app")")
        DispatchQueue.main.asyncAfter(deadline: .now() + ClipboardRestore.delay) {
            guard ClipboardRestore.shouldRestore(changeCountAfterSet: ours, current: pb.changeCount) else {
                freedeskLog("dictation: the clipboard changed after the paste; the earlier contents are not put back")
                return
            }
            pb.clearContents()
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
    }

    /// Copies every item and type of the clipboard (text, images, files).
    private static func copyItems(_ pb: NSPasteboard) -> [NSPasteboardItem] {
        (pb.pasteboardItems ?? []).compactMap { old in
            let copy = NSPasteboardItem()
            var any = false
            for type in old.types {
                if let data = old.data(forType: type) {
                    copy.setData(data, forType: type)
                    any = true
                }
            }
            return any ? copy : nil
        }
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(Hotkey.keyCodes["v"] ?? 0x09)
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    // MARK: Microphone and output

    var micMuted: Bool { mic?.isMuted ?? false }

    func toggleMicMute() {
        let report = mic.toggle()
        let now = Date()
        var parts: [String] = []
        parts.append(mic.isMuted ? "Microphone muted for every app" : "Microphone on")
        if !report.cannotMute.isEmpty { parts.append("no mute control: \(report.cannotMute.joined(separator: ", "))") }
        if !report.failed.isEmpty { parts.append("refused: \(report.failed.joined(separator: ", "))") }
        micNotice = DictationNotice(text: parts.joined(separator: " · "), isError: !report.failed.isEmpty || !report.cannotMute.isEmpty, at: now)
        changedWithNotice()
    }

    func micNoticeVisible(now: Date = Date()) -> DictationNotice? { Self.visible(micNotice, now) }
    func outputNoticeVisible(now: Date = Date()) -> DictationNotice? { Self.visible(outputNotice, now) }

    private static func visible(_ n: DictationNotice?, _ now: Date) -> DictationNotice? {
        guard let n, now.timeIntervalSince(n.at) < DictationNotice.lifetime else { return nil }
        return n
    }

    var outputs: [AudioOutputRow] {
        guard let hardware else { return [] }
        return AudioOutputs.rows(hardware.devices(), current: hardware.defaultOutput())
    }

    func selectOutput(_ row: AudioOutputRow) {
        if let problem = AudioOutputs.select(row.id, on: hardware) {
            outputNotice = DictationNotice(text: "\(row.name): \(problem)", isError: true, at: Date())
            freedeskLog("audio: \(row.name): \(problem)")
        } else {
            outputNotice = DictationNotice(text: "Sound output: \(row.name)", isError: false, at: Date())
            freedeskLog("audio: sound output \(row.name)")
        }
        changedWithNotice()
    }

    // MARK: Mock (synthetic data only)

    private func applyMockState(_ state: String) {
        let now = Date()
        switch state {
        case "muted": mic.mute()
        case "recording-pt", "recording-en", "transcribing":
            let lang: DictationLanguage = state == "recording-en" ? .en : .pt
            command = ["/usr/bin/true"]
            _ = machine.press(lang, commandConfigured: true, now: now.addingTimeInterval(-12))
            if state == "transcribing" { _ = machine.press(lang, commandConfigured: true, now: now.addingTimeInterval(-2)) }
            publish()
        case "secure": mockSecureInput = true
        default: break
        }
    }

    /// `FREEDESK_MOCK_CONTROLS=secure` shows the Secure Input message.
    private(set) var mockSecureInput = false

    private var dictationKeys = DictationKeys(pt: nil, en: nil)

    /// The dictation languages whose key Secure Input stops now (empty while
    /// Secure Input is off).
    var pausedBySecureInput: [DictationLanguage] {
        if isMock { return mockSecureInput ? [.pt, .en] : [] }
        guard secureInput.isOn else { return [] }
        return dictationKeys.pausedBySecureInput(paths: keys.paths)
    }

    /// The panel line about Secure Input, while it stops a dictation key.
    var secureInputMessage: String? {
        let paused = pausedBySecureInput
        guard !paused.isEmpty else { return nil }
        let keys = isMock ? DictationKeys(DictationSettings()) : dictationKeys
        return SecureInputText.message(holder: isMock ? "Example Terminal" : secureInput.holder,
                                       paused: paused.compactMap { keys.hotkey($0) })
    }

    private func mockToggle(_ language: DictationLanguage) {
        let effect = machine.press(language, commandConfigured: true, now: Date())
        if case .runStop(_, let run) = effect {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    _ = self.machine.stopFinished(run: run, outcome: .success("Example dictated text"), now: Date())
                    self.publish()
                }
            }
        }
        publish()
    }
}

/// The synthetic audio devices of `FREEDESK_MOCK=1`.
final class MockAudioHardware: AudioHardware {
    private let list = [
        AudioDevice(id: 1, uid: "mock-mic", name: "Example Microphone", hasInput: true, hasOutput: false, selectableOutput: false),
        AudioDevice(id: 2, uid: "mock-speakers", name: "Example Speakers", hasInput: false, hasOutput: true, selectableOutput: true),
        AudioDevice(id: 3, uid: "mock-headphones", name: "Example Headphones", hasInput: true, hasOutput: true, selectableOutput: true),
        AudioDevice(id: 4, uid: "mock-display", name: "Example Display", hasInput: false, hasOutput: true, selectableOutput: true),
    ]
    private var controls: [UInt32: [InputControl]] = [
        1: [InputControl(kind: .mute, element: 0, value: 0)],
        3: [InputControl(kind: .volume, element: 0, value: 0.7)],
    ]
    private var output: UInt32 = 2
    private var system: UInt32 = 2

    func devices() -> [AudioDevice] { list }
    func inputControls(of device: UInt32) -> [InputControl] { controls[device] ?? [] }
    func setInput(_ kind: InputControl.Kind, element: UInt32, value: Float, on device: UInt32) -> Bool {
        guard let i = controls[device]?.firstIndex(where: { $0.kind == kind && $0.element == element }) else { return false }
        controls[device]![i].value = value
        return true
    }
    func defaultOutput() -> UInt32? { output }
    func systemOutput() -> UInt32? { system }
    func setDefaultOutput(_ device: UInt32) -> Bool { output = device; return true }
    func setSystemOutput(_ device: UInt32) -> Bool { system = device; return true }
}
