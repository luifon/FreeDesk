import Foundation
import Combine
import FreeDeskCore

/// Audio controls shared by the controls widget and quick actions.
///
/// Microphone mute (`MicMuteController`): every input device is muted (or
/// set to volume 0 when it has no mute control) only after its earlier
/// values are written to `mic-mute.json`; devices that appear while muted
/// are muted too, and unmute restores each device's earlier values. FreeDesk
/// holds `mic-mute.lock` while it runs. Quitting FreeDesk unmutes; after a
/// crash, the next start unmutes from `mic-mute.json`; while FreeDesk is off,
/// `freedesk-off` runs `FreeDeskDockGuard restore-mic`.
@MainActor
final class ControlsCenter {
    static let shared = ControlsCenter()

    /// Publishes after every change the tile or the panel shows.
    let changed = PassthroughSubject<Void, Never>()

    private var started = false
    private var hardware: AudioHardware!
    private var mic: MicMuteController!
    private var micLock: FileLock?
    /// The microphone state shown on the tile and in the panel.
    private(set) var micStatus = MicMuteController.Status(muted: false, live: [], pending: [], journalError: nil)
    /// A short message about the last mute change, and one about the last
    /// output change.
    private var micNotice: AudioControlNotice?
    private var outputNotice: AudioControlNotice?

    // MARK: Start and configuration

    /// Called by the controls widget at start (it is a background widget)
    /// and after configuration changes. Start the audio controls once.
    func configure(mock: Bool) {
        if !started { start(mock: mock) }
    }

    private func start(mock: Bool) {
        started = true
        let folder = FreeDeskPaths.standard.supportDirectory
        if mock {
            let fake = MockAudioHardware()
            hardware = fake
            mic = MicMuteController(hardware: fake, store: MicMuteStore(url: folder.appendingPathComponent("mic-mute.mock.json")))
            if ProcessInfo.processInfo.environment["FREEDESK_MOCK_CONTROLS"] == "muted" { mic.mute() }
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
        hardware = audio
        mic = MicMuteController(hardware: audio, store: MicMuteStore(url: folder.appendingPathComponent(MicMuteStore.fileName)),
                                log: freedeskLog)
        if let report = mic.restoreAtStart(), !report.isComplete {
            micNotice = AudioControlNotice(text: Self.restoreText(report), isError: true, at: Date())
        }
        audio.onChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let report = self.mic.devicesChanged()
                if self.mic.isMuted, !report.changed.isEmpty {
                    self.micNotice = AudioControlNotice(text: "Muted \(report.changed.joined(separator: ", ")) too", isError: false, at: Date())
                } else if !self.mic.isMuted, !report.changed.isEmpty {
                    self.micNotice = AudioControlNotice(text: "Restored \(report.changed.joined(separator: ", "))", isError: false, at: Date())
                }
                if let e = report.journalError {
                    self.micNotice = AudioControlNotice(text: "Not muted: \(e)", isError: true, at: Date())
                }
                self.refreshMicStatus()
                self.changedWithNotice()
            }
        }
        audio.startListening()
        refreshMicStatus()
        // Quitting FreeDesk (Quit, SIGTERM from launchd or freedesk-off:
        // both end in exit()) restores FreeDesk-managed microphone settings.
        atexit {
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { ControlsCenter.shared.quitting() }
        }
    }

    private func quitting() {
        if mic.isMuted || !mic.record.devices.isEmpty {
            let report = mic.unmute()
            if report.isComplete {
                freedeskLog("mic: unmuted on quit")
            } else {
                freedeskLog("mic: on quit, " + Self.restoreText(report) + "; FreeDesk restores the rest at its next start, freedesk-off runs FreeDeskDockGuard restore-mic")
            }
        }
        micLock?.unlock()
    }

    private static func restoreText(_ r: MicMuteController.Report) -> String {
        var parts: [String] = []
        if !r.changed.isEmpty { parts.append("restored \(r.changed.joined(separator: ", "))") }
        if !r.failed.isEmpty { parts.append("CoreAudio refused \(r.failed.joined(separator: ", "))") }
        if !r.pending.isEmpty { parts.append("still muted by FreeDesk: \(r.pending.joined(separator: ", ")) (restored when connected)") }
        if let e = r.journalError { parts.append(e) }
        return parts.isEmpty ? "nothing to restore" : parts.joined(separator: "; ")
    }

    /// Publishes a change now and again when a message shown now expires,
    /// so the tile and the panel drop it.
    private func changedWithNotice() {
        changed.send()
        DispatchQueue.main.asyncAfter(deadline: .now() + AudioControlNotice.lifetime + 0.1) { [weak self] in
            MainActor.assumeIsolated { self?.changed.send() }
        }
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
        micNotice = AudioControlNotice(text: parts.joined(separator: " · "), isError: !report.isComplete, at: now)
        changedWithNotice()
    }

    func micNoticeVisible(now: Date = Date()) -> AudioControlNotice? { Self.visible(micNotice, now) }
    func outputNoticeVisible(now: Date = Date()) -> AudioControlNotice? { Self.visible(outputNotice, now) }

    private static func visible(_ n: AudioControlNotice?, _ now: Date) -> AudioControlNotice? {
        guard let n, now.timeIntervalSince(n.at) < AudioControlNotice.lifetime else { return nil }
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
            outputNotice = AudioControlNotice(text: "\(row.name): \(problem)", isError: true, at: Date())
            freedeskLog("audio: \(row.name): \(problem)")
        } else {
            outputNotice = AudioControlNotice(text: "Sound output: \(row.name)", isError: false, at: Date())
            freedeskLog("audio: sound output \(row.name)")
        }
        changedWithNotice()
    }
}

/// A timed status message in the controls panel.
struct AudioControlNotice {
    let text: String
    let isError: Bool
    let at: Date

    static let lifetime: TimeInterval = 10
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
