import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import FreeDeskCore

/// The controls of W8: dictation, microphone mute for every app, and the
/// sound output. One instance for the whole app; the controls widget, the
/// notch (P6) and quick actions (W7) use it.
///
/// Dictation (the rules of the earlier Hammerspoon setup, `DictationMachine`):
/// a dictation key or a pt / en button runs `<command> start`; either key
/// runs `<command> stop <lang>` with the language and the command of the
/// recording. The command's standard output is put on the clipboard, ⌘V is
/// posted to the focused app (`CGEvent`; needs Accessibility), and the
/// earlier clipboard contents are put back 0.4 s later (`ClipboardRestore`).
/// While macOS Secure Input is on, a key starts no recording and no
/// transcript is pasted (`DictationDelivery`): the panel keeps the text with
/// a Copy button and the clipboard is not changed. The recorder runs as
/// FreeDesk's child, so macOS asks for the Microphone permission for
/// FreeDesk.
///
/// Microphone mute (`MicMuteController`): every input device is muted (or
/// set to volume 0 when it has no mute control) only after its earlier
/// values are written to `mic-mute.json`; devices that appear while muted
/// are muted too, and unmute restores each device's earlier values. FreeDesk
/// holds `mic-mute.lock` while it runs. Quitting FreeDesk unmutes; after a
/// crash, the next start unmutes from `mic-mute.json`; while FreeDesk is off,
/// `freedesk-off` runs `FreeDeskDockGuard restore-mic`.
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
    private var micLock: FileLock?
    private var machine = DictationMachine()
    private var settings = DictationSettings()
    private var dictationKeys = DictationKeys(pt: nil, en: nil)
    private var clipboard = ClipboardRestore<[NSPasteboardItem]>()
    /// The microphone state shown on the tile and in the panel.
    private(set) var micStatus = MicMuteController.Status(muted: false, live: [], pending: [], journalError: nil)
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
        guard !isMock else { return }
        // Without a dictation command the keys are not registered, so they
        // stay free for other apps while dictation is off.
        let keySet = DictationCommand.start(config.dictation.command) != nil
            ? DictationKeys(config.dictation) : DictationKeys(pt: nil, en: nil)
        dictationKeys = keySet
        keys.apply(keySet, forceTap: ProcessInfo.processInfo.environment["FREEDESK_DICTATION_KEYS"] == "tap")
        for p in keys.problems { freedeskLog("dictation: \(p)") }
        // Secure Input pauses every key; watch it while a key is set.
        secureInput.setActive(!keySet.all.isEmpty)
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
            refreshMicStatus()
            return
        }
        // FreeDesk manages the microphones while it runs; a restore-mic
        // helper that runs from an earlier Turn off stops when it sees this.
        let lock = FileLock(url: folder.appendingPathComponent(MicMuteStore.lockFileName))
        if lock.lock(timeout: 5) { micLock = lock } else {
            freedeskLog("mic: another process holds \(MicMuteStore.lockFileName); FreeDesk manages the microphones anyway")
        }
        let audio = CoreAudioHardware()
        coreAudio = audio
        hardware = audio
        mic = MicMuteController(hardware: audio, store: MicMuteStore(url: folder.appendingPathComponent(MicMuteStore.fileName)),
                                log: freedeskLog)
        if let report = mic.restoreAtStart(), !report.isComplete {
            micNotice = DictationNotice(text: Self.restoreText(report), isError: true, at: Date())
        }
        audio.onChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let report = self.mic.devicesChanged()
                if self.mic.isMuted, !report.changed.isEmpty {
                    self.micNotice = DictationNotice(text: "Muted \(report.changed.joined(separator: ", ")) too", isError: false, at: Date())
                } else if !self.mic.isMuted, !report.changed.isEmpty {
                    self.micNotice = DictationNotice(text: "Restored \(report.changed.joined(separator: ", "))", isError: false, at: Date())
                }
                if let e = report.journalError {
                    self.micNotice = DictationNotice(text: "Not muted: \(e)", isError: true, at: Date())
                }
                self.refreshMicStatus()
                self.changedWithNotice()
            }
        }
        audio.startListening()
        // The app that had focus before a FreeDesk panel took it: the paste
        // target of a pt / en button or a quick action.
        let own = NSRunningApplication.current.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != own { lastOtherApp = front }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != own else { return }
            MainActor.assumeIsolated { self?.lastOtherApp = app }
        }
        refreshMicStatus()
        keys.onPress = { [weak self] language in self?.toggleDictation(language, trigger: .key) }
        keys.onPathsChanged = { [weak self] in self?.changed.send() }
        secureInput.onChange = { [weak self] in self?.changed.send() }
        // Quitting FreeDesk (Quit, SIGTERM from launchd or freedesk-off:
        // both end in exit()) puts the clipboard back, unmutes, and stops a
        // running recorder.
        atexit {
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { ControlsCenter.shared.quitting() }
        }
    }

    private func quitting() {
        if let saved = clipboard.restoreAtQuit(current: NSPasteboard.general.changeCount) {
            Self.write(saved)
            freedeskLog("dictation: put the earlier clipboard back on quit")
        }
        if mic.isMuted || !mic.record.devices.isEmpty {
            let report = mic.unmute()
            if report.isComplete {
                freedeskLog("mic: unmuted on quit")
            } else {
                freedeskLog("mic: on quit, " + Self.restoreText(report) + "; FreeDesk restores the rest at its next start, freedesk-off runs FreeDeskDockGuard restore-mic")
            }
        }
        if let argv = machine.stopAtQuit {
            // The recorder would keep running without FreeDesk; stop it in
            // its own session (the text is not pasted).
            freedeskLog("dictation: FreeDesk quits during a recording; stopping the recorder")
            DetachedProcess.spawn([resolve(argv[0])] + argv.dropFirst())
        }
        micLock?.unlock()
    }

    static func restoreText(_ r: MicMuteController.Report) -> String {
        var parts: [String] = []
        if !r.changed.isEmpty { parts.append("restored \(r.changed.joined(separator: ", "))") }
        if !r.failed.isEmpty { parts.append("CoreAudio refused \(r.failed.joined(separator: ", "))") }
        if !r.pending.isEmpty { parts.append("still muted by FreeDesk: \(r.pending.joined(separator: ", ")) (restored when connected)") }
        if let e = r.journalError { parts.append(e) }
        return parts.isEmpty ? "nothing to restore" : parts.joined(separator: "; ")
    }

    // MARK: Dictation

    var dictationPhase: DictationPhase { machine.phase }
    func dictationNotice(now: Date = Date()) -> DictationNotice? { machine.visibleNotice(now: now) }
    var dictationSettings: DictationSettings { settings }
    var commandConfigured: Bool { DictationCommand.start(settings.command) != nil }
    /// The last transcript that was not pasted.
    var unpastedText: String? { machine.unpasted }

    /// The Secure Input state now (read at the moment of the call, not the
    /// one-second watch).
    private var secureInputNow: SecureInputState {
        if isMock { return mockSecureInput ? .on(holder: "Example Terminal") : .off }
        return IsSecureEventInputEnabled() ? .on(holder: SecureInputWatch.holderName()) : .off
    }

    /// The app that had keyboard focus before FreeDesk took it (a panel
    /// opened), for the paste target of a button press.
    private var lastOtherApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?
    /// The app that receives the transcript of the running dictation: the
    /// app with focus at the last key or button press.
    private(set) var pasteTarget: DictationPasteTarget?

    /// The app with keyboard focus now; when FreeDesk has it (a panel is
    /// open), the app that had it before.
    private func focusedApp() -> DictationPasteTarget? {
        let own = NSRunningApplication.current.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        let app = (front == nil || front?.processIdentifier == own) ? lastOtherApp : front
        guard let app, !app.isTerminated else { return nil }
        return DictationPasteTarget(pid: app.processIdentifier, name: app.localizedName ?? "pid \(app.processIdentifier)")
    }

    /// A dictation key (`trigger: .key`) or a pt / en button or quick action
    /// (`.button`). Each press that is used sets the paste target to the app
    /// with focus at that moment (`focusedApp`).
    func toggleDictation(_ language: DictationLanguage, trigger: DictationMachine.Trigger = .button) {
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
                            if granted { ControlsCenter.shared.toggleDictation(language, trigger: trigger) } else {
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
        let secure = secureInputNow
        let target = focusedApp()
        let effect = machine.press(language, trigger: trigger, command: settings.command, secureInput: secure, now: Date())
        if effect != .none || machine.stopPending { pasteTarget = target }
        if case .runStart = effect, mic.isMuted {
            machine.setNotice("The microphone is muted: this recording is silent", isError: true, now: Date())
        }
        if effect == .none, trigger == .key, secure.isOn, machine.phase == .idle {
            freedeskLog("dictation: key ignored: Secure Input is on")
        }
        perform(effect)
        publish()
    }

    private func perform(_ effect: DictationEffect) {
        switch effect {
        case .none:
            if machine.stopPending { freedeskLog("dictation: stop waits for start to end") }
        case .runStart(let run, let argv):
            freedeskLog("dictation: start \(machine.phase.language?.rawValue ?? "")")
            runCommand(argv, timeout: DictationCommand.startTimeout, options: CommandRunner.Options()) { [weak self] outcome in
                guard let self else { return }
                var failure: String?
                if case .failure(let message) = outcome {
                    failure = message
                    freedeskLog("dictation: start failed: \(message)")
                }
                self.perform(self.machine.startFinished(run: run, failure: failure, now: Date()))
                self.publish()
            }
        case .runStop(let language, let run, let argv):
            freedeskLog("dictation: stop \(language.rawValue)")
            let options = CommandRunner.Options(captureLimit: DictationCommand.outputLimit, overflow: .fail, trim: false)
            runCommand(argv, timeout: DictationCommand.stopTimeout, options: options) { [weak self] outcome in
                guard let self else { return }
                let result: Result<String, DictationFailure>
                switch outcome {
                case .success(let output): result = .success(output)
                case .failure(let message):
                    freedeskLog("dictation: stop failed: \(message)")
                    result = .failure(DictationFailure(message))
                }
                if let text = self.machine.stopFinished(run: run, outcome: result, now: Date()) {
                    self.deliver(text)
                } else {
                    freedeskLog("dictation: nothing to paste (\(self.machine.notice?.text ?? ""))")
                }
                self.publish()
            }
        }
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

    private func runCommand(_ argv: [String], timeout: TimeInterval, options: CommandRunner.Options,
                            completion: @escaping @MainActor (CommandRunner.Outcome) -> Void) {
        let home = NSHomeDirectory()
        let search = CommandLocator.searchPath(environmentPath: ProcessInfo.processInfo.environment["PATH"], home: home)
        guard let program = CommandLocator.locate(argv[0], searchPath: search, home: home) else {
            completion(.failure("program \(argv[0]) not found"))
            return
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = search.joined(separator: ":")
        CommandRunner.run(program: program, arguments: Array(argv.dropFirst()), environment: env, timeout: timeout,
                          options: options) { outcome in
            MainActor.assumeIsolated { completion(outcome) }
        }
    }

    // MARK: Paste

    /// Pastes `text`, or keeps it in the panel when pasting is not safe or
    /// not possible (`DictationDelivery`).
    private func deliver(_ text: String) {
        let own = NSRunningApplication.current.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication.map {
            DictationPasteTarget(pid: $0.processIdentifier, name: $0.localizedName ?? "pid \($0.processIdentifier)")
        }
        let target = pasteTarget
        pasteTarget = nil
        switch DictationDelivery.decide(secureInput: secureInputNow, accessibility: AXIsProcessTrusted(),
                                        target: target, front: front, ownPid: own) {
        case .keep(let reason):
            keep(text, reason: reason)
        case .paste:
            paste(text)
        case .activateThenPaste(let t):
            guard let app = NSRunningApplication(processIdentifier: t.pid), !app.isTerminated else {
                return keep(text, reason: "\(t.name) has quit")
            }
            app.activate()
            waitForFront(t, until: Date().addingTimeInterval(1)) { [weak self] ok in
                guard let self else { return }
                if ok { self.paste(text) } else { self.keep(text, reason: "\(t.name) did not come to the front") }
                self.publish()
            }
        }
    }

    private func keep(_ text: String, reason: String) {
        machine.keepUnpasted(text, reason: reason, now: Date())
        freedeskLog("dictation: not pasted: \(reason); the text is in the controls panel")
    }

    /// Calls `done(true)` when `target` is the front app, or `done(false)`
    /// at `deadline`.
    private func waitForFront(_ target: DictationPasteTarget, until deadline: Date, done: @escaping @MainActor (Bool) -> Void) {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid { return done(true) }
        if Date() >= deadline { return done(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { self?.waitForFront(target, until: deadline, done: done) }
        }
    }

    /// Puts `text` on the clipboard, posts ⌘V, and puts the earlier
    /// clipboard contents back after the delay.
    private func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved = clipboard.snapshotForPaste(currentChangeCount: pb.changeCount) { Self.copyItems(pb) }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Clipboard history apps skip transient items (nspasteboard.org).
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
        let ours = pb.changeCount
        clipboard.didWrite(saved, changeCount: ours)
        Self.postCommandV()
        freedeskLog("dictation: pasted \(text.count) characters into \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "the focused app")")
        DispatchQueue.main.asyncAfter(deadline: .now() + ClipboardRestore<[NSPasteboardItem]>.delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let back = self.clipboard.restoreDue(changeCount: ours, current: pb.changeCount) {
                    Self.write(back)
                } else if pb.changeCount != ours {
                    freedeskLog("dictation: the clipboard changed after the paste; the earlier contents are not put back")
                }
            }
        }
    }

    /// The Copy button for a transcript that was not pasted.
    func copyUnpasted() {
        guard let text = machine.unpasted else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        machine.clearUnpasted()
        machine.setNotice("Copied \(text.count) characters", isError: false, now: Date())
        publish()
    }

    private static func write(_ items: [NSPasteboardItem]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if !items.isEmpty { pb.writeObjects(items) }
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

    private func refreshMicStatus() {
        guard let mic else { return }
        micStatus = mic.status()
    }

    func toggleMicMute() {
        let report = mic.toggle()
        refreshMicStatus()
        let now = Date()
        var parts: [String] = []
        if let e = report.journalError, !mic.isMuted {
            parts.append("Not muted: \(e)")
        } else {
            parts.append(mic.isMuted ? "Microphone muted for every app" : "Microphone on")
        }
        if !report.cannotMute.isEmpty { parts.append("no mute control: \(report.cannotMute.joined(separator: ", "))") }
        if !report.partial.isEmpty { parts.append("only some channels: \(report.partial.joined(separator: ", "))") }
        if !report.failed.isEmpty { parts.append("refused: \(report.failed.joined(separator: ", "))") }
        if !mic.isMuted, !report.pending.isEmpty { parts.append("still to restore: \(report.pending.joined(separator: ", "))") }
        micNotice = DictationNotice(text: parts.joined(separator: " · "), isError: !report.isComplete, at: now)
        changedWithNotice()
    }

    func micNoticeVisible(now: Date = Date()) -> DictationNotice? { Self.visible(micNotice, now) }
    func outputNoticeVisible(now: Date = Date()) -> DictationNotice? { Self.visible(outputNotice, now) }

    private static func visible(_ n: DictationNotice?, _ now: Date) -> DictationNotice? {
        guard let n, now.timeIntervalSince(n.at) < DictationNotice.lifetime else { return nil }
        return n
    }

    /// The persistent microphone line of the panel (not a timed notice):
    /// inputs that still pass sound while muted, values still to restore, a
    /// journal that cannot be written.
    var micProblem: String? {
        var parts: [String] = []
        if micStatus.muted, !micStatus.live.isEmpty { parts.append("Still live: \(micStatus.live.joined(separator: ", "))") }
        if !micStatus.pending.isEmpty { parts.append("Still muted by FreeDesk until connected: \(micStatus.pending.joined(separator: ", "))") }
        if let e = micStatus.journalError { parts.append(e) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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

    // MARK: Secure Input display

    /// The dictation languages whose key Secure Input pauses now (empty
    /// while it is off).
    var pausedBySecureInput: [DictationLanguage] {
        if isMock { return mockSecureInput ? [.pt, .en] : [] }
        guard secureInput.isOn else { return [] }
        return dictationKeys.pausedBySecureInput
    }

    /// The panel line about Secure Input, while it pauses a dictation key.
    var secureInputMessage: String? {
        let paused = pausedBySecureInput
        guard !paused.isEmpty else { return nil }
        let keys = isMock ? DictationKeys(DictationSettings()) : dictationKeys
        return SecureInputText.message(holder: isMock ? "Example Terminal" : secureInput.holder,
                                       paused: paused.compactMap { keys.hotkey($0) })
    }

    // MARK: Mock (synthetic data only)

    private func applyMockState(_ state: String) {
        let now = Date()
        settings.command = ["/usr/bin/true"]
        switch state {
        case "muted": mic.mute()
        case "recording-pt", "recording-en", "transcribing":
            let lang: DictationLanguage = state == "recording-en" ? .en : .pt
            if case .runStart(let run, _) = machine.press(lang, trigger: .button, command: settings.command,
                                                          now: now.addingTimeInterval(-12)) {
                _ = machine.startFinished(run: run, failure: nil, now: now)
            }
            if state == "transcribing" { _ = machine.press(lang, trigger: .button, command: settings.command, now: now.addingTimeInterval(-2)) }
            publish()
        case "secure": mockSecureInput = true
        default: break
        }
    }

    /// `FREEDESK_MOCK_CONTROLS=secure` shows the Secure Input message.
    private(set) var mockSecureInput = false

    private func mockToggle(_ language: DictationLanguage) {
        let effect = machine.press(language, trigger: .button, command: ["/usr/bin/true"], now: Date())
        switch effect {
        case .runStart(let run, _):
            _ = machine.startFinished(run: run, failure: nil, now: Date())
        case .runStop(_, let run, _):
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    _ = self.machine.stopFinished(run: run, outcome: .success("Example dictated text"), now: Date())
                    self.publish()
                }
            }
        case .none:
            break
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
    func inputChannels(of device: UInt32) -> Int { 1 }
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
