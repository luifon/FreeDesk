import Foundation
import Testing
@testable import FreeDeskCore

// MARK: - Dictation state machine

@Suite struct DictationMachineTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func keyStartsRecordingInItsLanguage() {
        var m = DictationMachine()
        #expect(m.press(.pt, commandConfigured: true, now: t0) == .runStart(run: 1))
        #expect(m.phase == .recording(.pt, since: t0))
    }

    @Test func eitherKeyStopsAndTheStartingLanguageStays() {
        var m = DictationMachine()
        _ = m.press(.pt, commandConfigured: true, now: t0)
        let effect = m.press(.en, commandConfigured: true, now: t0 + 5)
        #expect(effect == .runStop(.pt, run: 1))
        #expect(m.phase == .transcribing(.pt, since: t0 + 5))

        var e = DictationMachine()
        _ = e.press(.en, commandConfigured: true, now: t0)
        #expect(e.press(.en, commandConfigured: true, now: t0 + 1) == .runStop(.en, run: 1))
    }

    @Test func pressesWhileTranscribingAreIgnored() {
        var m = DictationMachine()
        _ = m.press(.pt, commandConfigured: true, now: t0)
        _ = m.press(.pt, commandConfigured: true, now: t0 + 1)
        #expect(m.press(.en, commandConfigured: true, now: t0 + 2) == .none)
        #expect(m.phase.isTranscribing)
    }

    @Test func transcriptIsCleanedAndReturnedForPasting() {
        var m = DictationMachine()
        _ = m.press(.pt, commandConfigured: true, now: t0)
        _ = m.press(.pt, commandConfigured: true, now: t0 + 3)
        let text = m.stopFinished(run: 1, outcome: .success("Olá mundo. \n\n  "), now: t0 + 6)
        #expect(text == "Olá mundo.")
        #expect(m.phase == .idle)
        #expect(m.notice?.isError == false)
    }

    @Test func emptyTranscriptMeansNoSpeech() {
        var m = DictationMachine()
        _ = m.press(.en, commandConfigured: true, now: t0)
        _ = m.press(.en, commandConfigured: true, now: t0 + 1)
        #expect(m.stopFinished(run: 1, outcome: .success(" \n"), now: t0 + 2) == nil)
        #expect(m.notice?.text == "No speech detected (en)")
        #expect(m.phase == .idle)
    }

    @Test func noCommandGivesAMessageAndNoRun() {
        var m = DictationMachine()
        #expect(m.press(.pt, commandConfigured: false, now: t0) == .none)
        #expect(m.phase == .idle)
        #expect(m.notice?.isError == true)
    }

    @Test func failedStartEndsTheRecording() {
        var m = DictationMachine()
        _ = m.press(.pt, commandConfigured: true, now: t0)
        m.startFinished(run: 1, failure: "exit status 1", now: t0 + 1)
        #expect(m.phase == .idle)
        #expect(m.notice?.text.contains("exit status 1") == true)
    }

    @Test func failedStopKeepsNothingToPaste() {
        var m = DictationMachine()
        _ = m.press(.pt, commandConfigured: true, now: t0)
        _ = m.press(.pt, commandConfigured: true, now: t0 + 1)
        #expect(m.stopFinished(run: 1, outcome: .failure(DictationFailure("stopped after 600 s")), now: t0 + 2) == nil)
        #expect(m.notice?.isError == true)
    }

    @Test func lateResultOfAnEarlierRunIsIgnored() {
        var m = DictationMachine()
        _ = m.press(.pt, commandConfigured: true, now: t0)
        m.startFinished(run: 1, failure: "boom", now: t0)          // run 1 ends
        _ = m.press(.en, commandConfigured: true, now: t0 + 1)       // run 2
        m.startFinished(run: 1, failure: "late", now: t0 + 2)
        #expect(m.phase == .recording(.en, since: t0 + 1))
        _ = m.press(.en, commandConfigured: true, now: t0 + 3)
        #expect(m.stopFinished(run: 1, outcome: .success("old"), now: t0 + 4) == nil)
        #expect(m.stopFinished(run: 2, outcome: .success("new"), now: t0 + 4) == "new")
    }

    @Test func noticeExpires() {
        var m = DictationMachine()
        m.setNotice("x", isError: false, now: t0)
        #expect(m.visibleNotice(now: t0 + 5) != nil)
        #expect(m.visibleNotice(now: t0 + DictationNotice.lifetime + 1) == nil)
    }

    @Test func commandLines() {
        #expect(DictationCommand.start(["~/.local/bin/dictate"]) == ["~/.local/bin/dictate", "start"])
        #expect(DictationCommand.stop(["/bin/rec", "--quiet"], language: .en) == ["/bin/rec", "--quiet", "stop", "en"])
        #expect(DictationCommand.start([]) == nil)
        #expect(DictationCommand.stop([" "], language: .pt) == nil)
    }

    @Test func elapsedText() {
        #expect(DictationDisplay.elapsed(since: t0, now: t0 + 7) == "0:07")
        #expect(DictationDisplay.elapsed(since: t0, now: t0 + 125) == "2:05")
        #expect(DictationDisplay.elapsed(since: t0, now: t0 + 3723) == "1:02:03")
        #expect(DictationDisplay.elapsed(since: t0, now: t0 - 3) == "0:00")
    }

    @Test func clipboardIsRestoredOnlyWhenUnchanged() {
        #expect(ClipboardRestore.shouldRestore(changeCountAfterSet: 41, current: 41))
        #expect(!ClipboardRestore.shouldRestore(changeCountAfterSet: 41, current: 42))
    }
}

// MARK: - Keys and Secure Input

@Suite struct DictationKeysTests {
    @Test func defaultKeysMatchExactModifiers() {
        let keys = DictationKeys(DictationSettings())
        #expect(keys.problems.isEmpty)
        // ⌥Space: alternate flag only.
        #expect(keys.match(keyCode: 0x31, flags: 0x80000) == .pt)
        // ⌥⇧Space.
        #expect(keys.match(keyCode: 0x31, flags: 0x80000 | 0x20000) == .en)
        // ⌘⌥Space and plain Space do not match.
        #expect(keys.match(keyCode: 0x31, flags: 0x80000 | 0x100000) == nil)
        #expect(keys.match(keyCode: 0x31, flags: 0) == nil)
        // Caps Lock (0x10000) and the Fn bit (0x800000) are ignored.
        #expect(keys.match(keyCode: 0x31, flags: 0x80000 | 0x10000 | 0x800000) == .pt)
        // Another key with Option.
        #expect(keys.match(keyCode: 0x00, flags: 0x80000) == nil)
    }

    @Test func emptyKeyIsOffAndBadKeyIsReported() {
        let keys = DictationKeys(DictationSettings(pt: "", en: "opt+bogus", command: []))
        #expect(keys.pt == nil)
        #expect(keys.en == nil)
        #expect(keys.problems.count == 1)
    }

    @Test func duplicateKeyKeepsPortuguese() {
        let keys = DictationKeys(DictationSettings(pt: "ctrl+d", en: "ctrl+d", command: []))
        #expect(keys.pt != nil)
        #expect(keys.en == nil)
        #expect(keys.problems.count == 1)
    }

    @Test func secureInputPausesOnlyEventTapKeysWithoutCommandOrControl() {
        let defaults = DictationKeys(DictationSettings())
        // Carbon hotkeys keep working under Secure Input.
        #expect(defaults.pausedBySecureInput(paths: [.pt: .hotkey, .en: .hotkey]).isEmpty)
        #expect(defaults.pausedBySecureInput(paths: [.pt: .eventTap, .en: .hotkey]) == [.pt])
        #expect(defaults.pausedBySecureInput(paths: [.pt: .eventTap, .en: .eventTap]) == [.pt, .en])
        let withControl = DictationKeys(DictationSettings(pt: "ctrl+opt+space", en: "cmd+shift+d", command: []))
        #expect(withControl.pausedBySecureInput(paths: [.pt: .eventTap, .en: .eventTap]).isEmpty)
    }

    @Test func secureInputMessageAndHolder() {
        let key = Hotkey(modifiers: [.option], key: "space")
        let text = SecureInputText.message(holder: "Terminal", paused: [key])
        #expect(text.contains("held by Terminal"))
        #expect(text.contains("⌥Space paused"))
        #expect(!SecureInputText.message(holder: nil, paused: [key]).contains("held by"))
        #expect(SecureInputText.holderPid(NSNumber(value: 412)) == 412)
        #expect(SecureInputText.holderPid("  87 ") == 87)
        #expect(SecureInputText.holderPid(NSNumber(value: 0)) == nil)
        #expect(SecureInputText.holderPid(nil) == nil)
    }
}

// MARK: - Audio

/// A fake audio system: devices with input controls and the default outputs.
final class FakeAudio: AudioHardware {
    var list: [AudioDevice] = []
    var controls: [UInt32: [InputControl]] = [:]
    var refuse: Set<UInt32> = []
    var currentOutput: UInt32?
    var currentSystem: UInt32?
    var refuseOutput = false
    var sets = 0

    func add(_ id: UInt32, _ name: String, input: Bool = true, output: Bool = false, selectable: Bool = true,
             _ c: [InputControl] = []) {
        list.append(AudioDevice(id: id, uid: "uid-\(name)", name: name, hasInput: input, hasOutput: output,
                                selectableOutput: selectable))
        controls[id] = c
    }

    func devices() -> [AudioDevice] { list }
    func inputControls(of device: UInt32) -> [InputControl] { controls[device] ?? [] }
    func setInput(_ kind: InputControl.Kind, element: UInt32, value: Float, on device: UInt32) -> Bool {
        guard !refuse.contains(device) else { return false }
        guard let i = controls[device]?.firstIndex(where: { $0.kind == kind && $0.element == element }) else { return false }
        controls[device]![i].value = value
        sets += 1
        return true
    }
    func defaultOutput() -> UInt32? { currentOutput }
    func systemOutput() -> UInt32? { currentSystem }
    func setDefaultOutput(_ device: UInt32) -> Bool {
        guard !refuseOutput else { return false }
        currentOutput = device
        return true
    }
    func setSystemOutput(_ device: UInt32) -> Bool { currentSystem = device; return true }

    func value(_ id: UInt32, _ kind: InputControl.Kind, _ element: UInt32 = 0) -> Float? {
        controls[id]?.first { $0.kind == kind && $0.element == element }?.value
    }
}

@Suite struct MicMuteTests {
    func store() -> MicMuteStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-mic-\(UUID().uuidString)")
        return MicMuteStore(url: dir.appendingPathComponent(MicMuteStore.fileName))
    }

    @Test func planPrefersMainMuteThenChannelsThenVolume() {
        let mainMute = InputControl(kind: .mute, element: 0, value: 0)
        let ch1 = InputControl(kind: .mute, element: 1, value: 0)
        let ch2 = InputControl(kind: .mute, element: 2, value: 0)
        let vol = InputControl(kind: .volume, element: 0, value: 0.7)
        let vol1 = InputControl(kind: .volume, element: 1, value: 0.7)
        #expect(MicMutePlan.targets([vol, ch1, mainMute]) == [mainMute])
        #expect(MicMutePlan.targets([vol, ch1, ch2]) == [ch1, ch2])
        #expect(MicMutePlan.targets([vol1, vol]) == [vol])
        #expect(MicMutePlan.targets([vol1]) == [vol1])
        #expect(MicMutePlan.targets([]).isEmpty)
        #expect(!MicMutePlan.isSilenced([vol]))
        #expect(MicMutePlan.isSilenced([InputControl(kind: .volume, element: 0, value: 0)]))
    }

    @Test func muteAndUnmuteRestoreEachDevice() {
        let hw = FakeAudio()
        hw.add(1, "Built-in Microphone", [InputControl(kind: .mute, element: 0, value: 0),
                                          InputControl(kind: .volume, element: 0, value: 0.6)])
        hw.add(2, "Headset", [InputControl(kind: .volume, element: 0, value: 0.8)])   // no mute control
        hw.add(3, "Speakers", input: false, output: true)
        let s = store()
        let mic = MicMuteController(hardware: hw, store: s)

        let r = mic.mute()
        #expect(r.changed.sorted() == ["Built-in Microphone", "Headset"])
        #expect(mic.isMuted)
        #expect(hw.value(1, .mute) == 1)
        #expect(hw.value(1, .volume) == 0.6)          // the volume is left alone when mute exists
        #expect(hw.value(2, .volume) == 0)
        #expect(s.load()?.active == true)

        mic.unmute()
        #expect(!mic.isMuted)
        #expect(hw.value(1, .mute) == 0)
        #expect(hw.value(2, .volume) == 0.8)
        #expect(s.load() == nil)                       // nothing left to restore: no file
    }

    @Test func aDeviceAlreadyMutedByTheUserStaysMuted() {
        let hw = FakeAudio()
        hw.add(1, "Mic", [InputControl(kind: .mute, element: 0, value: 1)])
        let mic = MicMuteController(hardware: hw, store: store())
        mic.mute()
        mic.unmute()
        #expect(hw.value(1, .mute) == 1)
    }

    @Test func newDeviceWhileMutedIsMutedAndRestored() {
        let hw = FakeAudio()
        hw.add(1, "Mic", [InputControl(kind: .mute, element: 0, value: 0)])
        let mic = MicMuteController(hardware: hw, store: store())
        mic.mute()
        hw.add(7, "AirPods", [InputControl(kind: .volume, element: 0, value: 0.5)])
        let r = mic.devicesChanged()
        #expect(r.changed == ["AirPods"])
        #expect(hw.value(7, .volume) == 0)
        mic.unmute()
        #expect(hw.value(7, .volume) == 0.5)
    }

    @Test func inputTurnedUpByAnotherAppIsSilencedAgainAndKeepsTheFirstValue() {
        let hw = FakeAudio()
        hw.add(2, "Headset", [InputControl(kind: .volume, element: 0, value: 0.8)])
        let mic = MicMuteController(hardware: hw, store: store())
        mic.mute()
        _ = hw.setInput(.volume, element: 0, value: 0.9, on: 2)   // a call app raised the gain
        mic.devicesChanged()
        #expect(hw.value(2, .volume) == 0)
        mic.unmute()
        #expect(hw.value(2, .volume) == 0.8)
    }

    @Test func disconnectedDeviceIsRestoredWhenItReturns() {
        let hw = FakeAudio()
        hw.add(1, "Mic", [InputControl(kind: .mute, element: 0, value: 0)])
        hw.add(7, "AirPods", [InputControl(kind: .mute, element: 0, value: 0)])
        let s = store()
        let mic = MicMuteController(hardware: hw, store: s)
        mic.mute()
        let airpods = hw.list.removeLast()                // disconnected while muted
        mic.unmute()
        #expect(hw.value(1, .mute) == 0)
        #expect(s.load()?.devices.keys.sorted() == ["uid-AirPods"])
        #expect(s.load()?.active == false)
        hw.list.append(airpods)                           // connected again, still muted
        mic.devicesChanged()
        #expect(hw.value(7, .mute) == 0)
        #expect(s.load() == nil)
    }

    @Test func recordLeftByACrashIsRestoredAtStart() {
        let hw = FakeAudio()
        hw.add(1, "Mic", [InputControl(kind: .mute, element: 0, value: 0)])
        let s = store()
        MicMuteController(hardware: hw, store: s).mute()   // the process "ends" while muted
        #expect(hw.value(1, .mute) == 1)
        let next = MicMuteController(hardware: hw, store: s)
        let r = next.restoreAtStart()
        #expect(r?.changed == ["Mic"])
        #expect(hw.value(1, .mute) == 0)
        #expect(!next.isMuted)
        #expect(s.load() == nil)
    }

    @Test func recordIsWrittenBeforeTheFirstDeviceChanges() {
        let hw = FakeAudio()
        hw.add(1, "Mic", [InputControl(kind: .mute, element: 0, value: 0)])
        hw.refuse = [1]
        let s = store()
        let mic = MicMuteController(hardware: hw, store: s)
        let r = mic.mute()
        #expect(r.failed == ["Mic"])
        #expect(s.load()?.devices["uid-Mic"]?.previous == [InputControl(kind: .mute, element: 0, value: 0)])
    }

    @Test func deviceWithoutControlsIsReported() {
        let hw = FakeAudio()
        hw.add(4, "USB Interface")
        let r = MicMuteController(hardware: hw, store: store()).mute()
        #expect(r.cannotMute == ["USB Interface"])
        #expect(r.changed.isEmpty)
    }

    @Test func unreadableRecordIsIgnored() throws {
        let s = store()
        try FileManager.default.createDirectory(at: s.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"format\":\"other\"}".utf8).write(to: s.url)
        #expect(s.load() == nil)
    }
}

@Suite struct AudioOutputTests {
    @Test func rowsListSelectableOutputsAndMarkTheCurrentOne() {
        let hw = FakeAudio()
        hw.add(1, "Mic")
        hw.add(2, "Speakers", input: false, output: true)
        hw.add(3, "AirPods", input: true, output: true)
        hw.add(4, "Hidden Aggregate", input: false, output: true, selectable: false)
        let rows = AudioOutputs.rows(hw.list, current: 3)
        #expect(rows.map(\.name) == ["Speakers", "AirPods"])
        #expect(rows.map(\.isCurrent) == [false, true])
    }

    @Test func systemOutputFollowsOnlyWhenItWasTheSameDevice() {
        let hw = FakeAudio()
        hw.currentOutput = 2
        hw.currentSystem = 2
        #expect(AudioOutputs.select(3, on: hw) == nil)
        #expect(hw.currentOutput == 3)
        #expect(hw.currentSystem == 3)

        hw.currentSystem = 2                           // a separate alert device
        #expect(AudioOutputs.select(5, on: hw) == nil)
        #expect(hw.currentOutput == 5)
        #expect(hw.currentSystem == 2)
    }

    @Test func refusedSwitchIsReported() {
        let hw = FakeAudio()
        hw.currentOutput = 2
        hw.refuseOutput = true
        #expect(AudioOutputs.select(3, on: hw) != nil)
        #expect(AudioOutputs.select(2, on: hw) == nil)   // already current: nothing to do
    }
}
