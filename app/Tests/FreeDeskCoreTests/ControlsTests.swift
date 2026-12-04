import Foundation
import Testing
@testable import FreeDeskCore

// MARK: - Dictation state machine

@Suite struct DictationMachineTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let cmd = ["/usr/local/bin/dictate"]

    /// Starts a recording and reports that `start` ended.
    func recording(_ language: DictationLanguage = .pt) -> DictationMachine {
        var m = DictationMachine()
        _ = m.press(language, trigger: .key, command: cmd, now: t0)
        _ = m.startFinished(run: 1, failure: nil, now: t0)
        return m
    }

    @Test func keyStartsRecordingInItsLanguage() {
        var m = DictationMachine()
        #expect(m.press(.pt, trigger: .key, command: cmd, now: t0) == .runStart(run: 1, argv: cmd + ["start"]))
        #expect(m.phase == .recording(.pt, since: t0))
    }

    @Test func eitherKeyStopsAndTheStartingLanguageStays() {
        var m = recording(.pt)
        #expect(m.press(.en, trigger: .key, command: cmd, now: t0 + 5) == .runStop(.pt, run: 1, argv: cmd + ["stop", "pt"]))
        #expect(m.phase == .transcribing(.pt, since: t0 + 5))
    }

    @Test func pressesWhileTranscribingAreIgnored() {
        var m = recording()
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0 + 1)
        #expect(m.press(.en, trigger: .key, command: cmd, now: t0 + 2) == .none)
        #expect(m.phase.isTranscribing)
    }

    @Test func stopBeforeStartEndedWaitsForStart() {
        var m = DictationMachine()
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0)
        // A fast second press while `start` still runs.
        #expect(m.press(.pt, trigger: .key, command: cmd, now: t0 + 0.1) == .none)
        #expect(m.stopPending)
        #expect(m.phase.isTranscribing)
        // A stop result cannot arrive before the stop was sent.
        #expect(m.stopFinished(run: 1, outcome: .success("x"), now: t0 + 0.2) == nil)
        #expect(m.startFinished(run: 1, failure: nil, now: t0 + 0.3) == .runStop(.pt, run: 1, argv: cmd + ["stop", "pt"]))
        #expect(m.stopFinished(run: 1, outcome: .success("olá"), now: t0 + 2) == "olá")
    }

    @Test func failedStartWithAWaitingStopEndsTheRecording() {
        var m = DictationMachine()
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0)
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0 + 0.1)
        #expect(m.startFinished(run: 1, failure: "exit status 1", now: t0 + 0.2) == .none)
        #expect(m.phase == .idle)
        #expect(m.notice?.isError == true)
    }

    @Test func commandIsFixedForTheRecording() {
        var m = DictationMachine()
        _ = m.press(.en, trigger: .key, command: ["/old/dictate"], now: t0)
        _ = m.startFinished(run: 1, failure: nil, now: t0)
        // Settings cleared or replaced the command during the recording.
        #expect(m.press(.en, trigger: .key, command: [], now: t0 + 1) == .runStop(.en, run: 1, argv: ["/old/dictate", "stop", "en"]))
        var n = DictationMachine()
        _ = n.press(.pt, trigger: .key, command: ["/old/dictate"], now: t0)
        #expect(n.stopAtQuit == ["/old/dictate", "stop", "pt"])
    }

    @Test func stopAtQuitOnlyWhileTheRecorderRuns() {
        var m = recording()
        #expect(m.stopAtQuit == cmd + ["stop", "pt"])
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0 + 1)   // stop runs
        #expect(m.stopAtQuit == nil)
        #expect(DictationMachine().stopAtQuit == nil)
    }

    @Test func secureInputBlocksKeysButNotButtons() {
        var m = DictationMachine()
        #expect(m.press(.pt, trigger: .key, command: cmd, secureInput: .on(holder: "Example Terminal"), now: t0) == .none)
        #expect(m.phase == .idle)
        #expect(m.notice?.text.contains("held by Example Terminal") == true)
        #expect(m.press(.pt, trigger: .button, command: cmd, secureInput: .on(holder: nil), now: t0) == .runStart(run: 1, argv: cmd + ["start"]))
        _ = m.startFinished(run: 1, failure: nil, now: t0)
        // Stopping is allowed: the paste is checked separately.
        #expect(m.press(.pt, trigger: .key, command: cmd, secureInput: .on(holder: nil), now: t0 + 1) != .none)
    }

    @Test func deliveryNeverPastesDuringSecureInputOrWithoutAccessibility() {
        #expect(DictationDelivery.decide(secureInput: .off, accessibility: true) == .paste)
        if case .keep(let reason) = DictationDelivery.decide(secureInput: .on(holder: "Example App"), accessibility: true) {
            #expect(reason.contains("Secure Input"))
        } else {
            Issue.record("pasted during Secure Input")
        }
        #expect(DictationDelivery.decide(secureInput: .off, accessibility: false) != .paste)
    }

    @Test func unpastedTextIsKeptUntilCopiedOrANewRecording() {
        var m = recording()
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0 + 1)
        let text = m.stopFinished(run: 1, outcome: .success("segredo"), now: t0 + 2)
        m.keepUnpasted(text!, reason: "Secure Input is on", now: t0 + 2)
        #expect(m.unpasted == "segredo")
        _ = m.press(.pt, trigger: .button, command: cmd, now: t0 + 3)
        #expect(m.unpasted == nil)
    }

    @Test func transcriptKeepsLeadingAndDropsTrailingWhiteSpace() {
        var m = recording()
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0 + 3)
        #expect(m.stopFinished(run: 1, outcome: .success("  Olá mundo. \n\n  "), now: t0 + 6) == "  Olá mundo.")
        #expect(m.phase == .idle)
    }

    @Test func emptyTranscriptMeansNoSpeech() {
        var m = recording(.en)
        _ = m.press(.en, trigger: .key, command: cmd, now: t0 + 1)
        #expect(m.stopFinished(run: 1, outcome: .success(" \n"), now: t0 + 2) == nil)
        #expect(m.notice?.text == "No speech detected (en)")
    }

    @Test func noCommandGivesAMessageAndNoRun() {
        var m = DictationMachine()
        #expect(m.press(.pt, trigger: .key, command: [], now: t0) == .none)
        #expect(m.phase == .idle)
        #expect(m.notice?.isError == true)
    }

    @Test func failedStopKeepsNothingToPaste() {
        var m = recording()
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0 + 1)
        #expect(m.stopFinished(run: 1, outcome: .failure(DictationFailure("stopped after 600 s")), now: t0 + 2) == nil)
        #expect(m.notice?.isError == true)
    }

    @Test func lateResultOfAnEarlierRunIsIgnored() {
        var m = DictationMachine()
        _ = m.press(.pt, trigger: .key, command: cmd, now: t0)
        _ = m.startFinished(run: 1, failure: "boom", now: t0)
        _ = m.press(.en, trigger: .key, command: cmd, now: t0 + 1)       // run 2
        #expect(m.startFinished(run: 1, failure: "late", now: t0 + 2) == .none)
        #expect(m.phase == .recording(.en, since: t0 + 1))
        _ = m.startFinished(run: 2, failure: nil, now: t0 + 2)
        _ = m.press(.en, trigger: .key, command: cmd, now: t0 + 3)
        #expect(m.stopFinished(run: 1, outcome: .success("old"), now: t0 + 4) == nil)
        #expect(m.stopFinished(run: 2, outcome: .success("new"), now: t0 + 4) == "new")
    }

    @Test func noticeExpires() {
        var m = DictationMachine()
        m.setNotice("x", isError: false, now: t0)
        #expect(m.visibleNotice(now: t0 + 5) != nil)
        #expect(m.visibleNotice(now: t0 + DictationNotice.lifetime + 1) == nil)
    }

    @Test func elapsedText() {
        #expect(DictationDisplay.elapsed(since: t0, now: t0 + 7) == "0:07")
        #expect(DictationDisplay.elapsed(since: t0, now: t0 + 125) == "2:05")
        #expect(DictationDisplay.elapsed(since: t0, now: t0 + 3723) == "1:02:03")
        #expect(DictationDisplay.elapsed(since: t0, now: t0 - 3) == "0:00")
    }
}

// MARK: - Clipboard

@Suite struct ClipboardRestoreTests {
    @Test func restoredAfterTheDelayWhenUnchanged() {
        var c = ClipboardRestore<String>()
        let s = c.snapshotForPaste(currentChangeCount: 10) { "earlier" }
        c.didWrite(s, changeCount: 11)
        #expect(c.restoreDue(changeCount: 11, current: 11) == "earlier")
        #expect(!c.hasPending)
    }

    @Test func aNewerCopyIsKept() {
        var c = ClipboardRestore<String>()
        c.didWrite(c.snapshotForPaste(currentChangeCount: 10) { "earlier" }, changeCount: 11)
        #expect(c.restoreDue(changeCount: 11, current: 12) == nil)
    }

    @Test func overlappingPastesKeepTheFirstSnapshot() {
        var c = ClipboardRestore<String>()
        c.didWrite(c.snapshotForPaste(currentChangeCount: 10) { "earlier" }, changeCount: 11)
        // The second paste comes before the first restore: the clipboard
        // holds FreeDesk's first transcript, which must not be saved.
        let second = c.snapshotForPaste(currentChangeCount: 11) { "first transcript" }
        #expect(second == "earlier")
        c.didWrite(second, changeCount: 12)
        #expect(c.restoreDue(changeCount: 11, current: 12) == nil)    // the first timer
        #expect(c.restoreDue(changeCount: 12, current: 12) == "earlier")
    }

    @Test func quitPutsTheSnapshotBack() {
        var c = ClipboardRestore<String>()
        c.didWrite(c.snapshotForPaste(currentChangeCount: 1) { "a copied file" }, changeCount: 2)
        #expect(c.restoreAtQuit(current: 2) == "a copied file")
        #expect(c.restoreAtQuit(current: 2) == nil)
        var d = ClipboardRestore<String>()
        d.didWrite("x", changeCount: 2)
        #expect(d.restoreAtQuit(current: 3) == nil)    // the user copied something newer
    }
}

// MARK: - Keys and Secure Input

@Suite struct DictationKeysTests {
    @Test func defaultKeysMatchExactModifiers() {
        let keys = DictationKeys(DictationSettings())
        #expect(keys.problems.isEmpty)
        #expect(keys.match(keyCode: 0x31, flags: 0x80000) == .pt)
        #expect(keys.match(keyCode: 0x31, flags: 0x80000 | 0x20000) == .en)
        #expect(keys.match(keyCode: 0x31, flags: 0x80000 | 0x100000) == nil)
        #expect(keys.match(keyCode: 0x31, flags: 0) == nil)
        #expect(keys.match(keyCode: 0x31, flags: 0x80000 | 0x10000 | 0x800000) == .pt)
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

    @Test func secureInputPausesEveryConfiguredKey() {
        #expect(DictationKeys(DictationSettings()).pausedBySecureInput == [.pt, .en])
        #expect(DictationKeys(DictationSettings(pt: "", en: "cmd+shift+d", command: [])).pausedBySecureInput == [.en])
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
    var channels: [UInt32: Int] = [:]
    /// Devices where every write fails.
    var refuse: Set<UInt32> = []
    var currentOutput: UInt32?
    var currentSystem: UInt32?
    var refuseOutput = false

    func add(_ id: UInt32, _ name: String, input: Bool = true, output: Bool = false, selectable: Bool = true,
             channels: Int = 1, _ c: [InputControl] = []) {
        list.append(AudioDevice(id: id, uid: "uid-\(name)", name: name, hasInput: input, hasOutput: output,
                                selectableOutput: selectable))
        controls[id] = c
        self.channels[id] = input ? channels : 0
    }

    func devices() -> [AudioDevice] { list }
    func inputChannels(of device: UInt32) -> Int { channels[device] ?? 0 }
    func inputControls(of device: UInt32) -> [InputControl] { controls[device] ?? [] }
    func setInput(_ kind: InputControl.Kind, element: UInt32, value: Float, on device: UInt32) -> Bool {
        guard !refuse.contains(device), list.contains(where: { $0.id == device }) else { return false }
        guard let i = controls[device]?.firstIndex(where: { $0.kind == kind && $0.element == element }) else { return false }
        controls[device]![i].value = value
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

    /// A store whose folder is a regular file: every write fails.
    func brokenStore() throws -> MicMuteStore {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-mic-file-\(UUID().uuidString)")
        try Data("x".utf8).write(to: file)
        return MicMuteStore(url: file.appendingPathComponent(MicMuteStore.fileName))
    }

    let mute0 = InputControl(kind: .mute, element: 0, value: 0)

    @Test func planCoversEveryChannel() {
        let mute1 = InputControl(kind: .mute, element: 1, value: 0)
        let mute2 = InputControl(kind: .mute, element: 2, value: 0)
        let vol0 = InputControl(kind: .volume, element: 0, value: 0.7)
        let vol2 = InputControl(kind: .volume, element: 2, value: 0.7)
        #expect(MicMutePlan.plan([vol0, mute1, mute0], channels: 2) == .init(targets: [mute0], coverage: .full))
        #expect(MicMutePlan.plan([vol0, mute1, mute2], channels: 2) == .init(targets: [mute1, mute2], coverage: .full))
        // Mute only on channel 1 of 2: the whole-device volume covers both.
        #expect(MicMutePlan.plan([mute1, vol0], channels: 2) == .init(targets: [vol0], coverage: .full))
        // No whole-device control: channel 1 by mute, channel 2 by volume.
        #expect(MicMutePlan.plan([mute1, vol2], channels: 2) == .init(targets: [mute1, vol2], coverage: .full))
        // Channel 2 has no control at all.
        #expect(MicMutePlan.plan([mute1], channels: 2) == .init(targets: [mute1], coverage: .partial))
        #expect(MicMutePlan.plan([], channels: 1).coverage == .none)
        #expect(!MicMutePlan.isSilenced([InputControl(kind: .mute, element: 1, value: 1)], channels: 2))
        #expect(MicMutePlan.isSilenced([InputControl(kind: .volume, element: 0, value: 0)], channels: 2))
    }

    @Test func muteAndUnmuteRestoreEachDevice() {
        let hw = FakeAudio()
        hw.add(1, "Built-in Microphone", [mute0, InputControl(kind: .volume, element: 0, value: 0.6)])
        hw.add(2, "Headset", [InputControl(kind: .volume, element: 0, value: 0.8)])
        hw.add(3, "Speakers", input: false, output: true)
        let s = store()
        let mic = MicMuteController(hardware: hw, store: s)

        let r = mic.mute()
        #expect(r.changed.sorted() == ["Built-in Microphone", "Headset"])
        #expect(r.isComplete)
        #expect(mic.status().fullyMuted)
        #expect(hw.value(1, .mute) == 1)
        #expect(hw.value(1, .volume) == 0.6)
        #expect(hw.value(2, .volume) == 0)
        #expect(s.load()?.active == true)

        mic.unmute()
        #expect(!mic.isMuted)
        #expect(hw.value(1, .mute) == 0)
        #expect(hw.value(2, .volume) == 0.8)
        #expect(s.load() == nil)
    }

    @Test func journalWriteFailureRefusesTheMuteAndChangesNothing() throws {
        let hw = FakeAudio()
        hw.add(1, "Built-in Microphone", [mute0])
        let mic = MicMuteController(hardware: hw, store: try brokenStore())
        let r = mic.mute()
        #expect(r.journalError != nil)
        #expect(r.changed.isEmpty)
        #expect(hw.value(1, .mute) == 0)          // never muted without a saved value
        #expect(!mic.isMuted)
        #expect(mic.status().journalError != nil)
    }

    @Test func newDeviceIsNotMutedWhenItsValuesCannotBeSaved() throws {
        let hw = FakeAudio()
        hw.add(1, "Mic", [mute0])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-mic-\(UUID().uuidString)")
        let s = MicMuteStore(url: dir.appendingPathComponent(MicMuteStore.fileName))
        let mic = MicMuteController(hardware: hw, store: s)
        mic.mute()
        // The folder becomes unwritable, then a headset connects.
        try FileManager.default.removeItem(at: dir)
        try Data("x".utf8).write(to: dir)
        hw.add(7, "Headset", [InputControl(kind: .volume, element: 0, value: 0.5)])
        let r = mic.devicesChanged()
        #expect(r.journalError != nil)
        #expect(hw.value(7, .volume) == 0.5)
        #expect(mic.status().live == ["Headset"])
        try FileManager.default.removeItem(at: dir)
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
        hw.add(1, "Mic", [mute0])
        let mic = MicMuteController(hardware: hw, store: store())
        mic.mute()
        hw.add(7, "AirPods", [InputControl(kind: .volume, element: 0, value: 0.5)])
        #expect(mic.devicesChanged().changed == ["AirPods"])
        #expect(hw.value(7, .volume) == 0)
        mic.unmute()
        #expect(hw.value(7, .volume) == 0.5)
    }

    @Test func inputTurnedUpByAnotherAppIsSilencedAgainAndKeepsTheFirstValue() {
        let hw = FakeAudio()
        hw.add(2, "Headset", [InputControl(kind: .volume, element: 0, value: 0.8)])
        let mic = MicMuteController(hardware: hw, store: store())
        mic.mute()
        _ = hw.setInput(.volume, element: 0, value: 0.9, on: 2)
        mic.devicesChanged()
        #expect(hw.value(2, .volume) == 0)
        mic.unmute()
        #expect(hw.value(2, .volume) == 0.8)
    }

    @Test func disconnectedDeviceIsRestoredWhenItReturns() {
        let hw = FakeAudio()
        hw.add(1, "Mic", [mute0])
        hw.add(7, "Receiver", [mute0])
        let s = store()
        let mic = MicMuteController(hardware: hw, store: s)
        mic.mute()
        let receiver = hw.list.removeLast()              // unplugged while muted
        let r = mic.unmute()
        #expect(hw.value(1, .mute) == 0)
        #expect(r.pending == ["Receiver"])
        #expect(!r.isComplete)
        #expect(mic.status().pending == ["Receiver"])
        #expect(s.load()?.devices.keys.sorted() == ["uid-Receiver"])
        hw.list.append(receiver)                         // plugged in again, still muted
        mic.devicesChanged()
        #expect(hw.value(7, .mute) == 0)
        #expect(s.load() == nil)
    }

    @Test func refusedRestoreIsKeptAndTriedAgain() {
        let hw = FakeAudio()
        hw.add(1, "Mic", [mute0])
        let s = store()
        let mic = MicMuteController(hardware: hw, store: s)
        mic.mute()
        hw.refuse = [1]
        let r = mic.unmute()
        #expect(r.failed == ["Mic"])
        #expect(r.pending == ["Mic"])
        #expect(s.load()?.devices["uid-Mic"]?.previous == [mute0])   // the value is not lost
        hw.refuse = []
        mic.devicesChanged()
        #expect(hw.value(1, .mute) == 0)
        #expect(s.load() == nil)
    }

    @Test func crashWhileMutedIsRestoredByTheNextProcess() {
        // Simulated crash: the controller that muted is never asked to unmute.
        let hw = FakeAudio()
        hw.add(1, "Mic", [mute0])
        hw.add(7, "Receiver", [mute0])
        let s = store()
        MicMuteController(hardware: hw, store: s).mute()
        #expect(hw.value(1, .mute) == 1)
        // The receiver is unplugged before the next start.
        let receiver = hw.list.removeLast()
        let next = MicMuteController(hardware: hw, store: s)
        let r = next.restoreAtStart()
        #expect(r?.changed == ["Mic"])
        #expect(r?.pending == ["Receiver"])
        #expect(hw.value(1, .mute) == 0)
        // A third process (FreeDesk off: restore-mic) restores the receiver later.
        hw.list.append(receiver)
        let helper = MicMuteController(hardware: hw, store: s)
        #expect(helper.restoreAtStart()?.changed == ["Receiver"])
        #expect(hw.value(7, .mute) == 0)
        #expect(s.load() == nil)
    }

    @Test func partialDeviceIsShownAsLive() {
        let hw = FakeAudio()
        hw.add(4, "USB Interface", channels: 2, [InputControl(kind: .mute, element: 1, value: 0)])
        let mic = MicMuteController(hardware: hw, store: store())
        let r = mic.mute()
        #expect(r.partial == ["USB Interface"])
        #expect(hw.value(4, .mute, 1) == 1)
        #expect(mic.status().live == ["USB Interface"])
        #expect(!mic.status().fullyMuted)
    }

    @Test func deviceWithoutControlsIsReportedAndLive() {
        let hw = FakeAudio()
        hw.add(4, "Interface")
        let mic = MicMuteController(hardware: hw, store: store())
        let r = mic.mute()
        #expect(r.cannotMute == ["Interface"])
        #expect(mic.status().live == ["Interface"])
    }

    @Test func unreadableRecordIsKeptAndReported() throws {
        let s = store()
        try FileManager.default.createDirectory(at: s.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"format\":\"other\"}".utf8).write(to: s.url)
        let hw = FakeAudio()
        let r = MicMuteController(hardware: hw, store: s).restoreAtStart()
        #expect(r?.journalError != nil)
        #expect(FileManager.default.fileExists(atPath: s.url.path + ".unreadable"))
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
        hw.currentSystem = 2
        #expect(AudioOutputs.select(5, on: hw) == nil)
        #expect(hw.currentOutput == 5)
        #expect(hw.currentSystem == 2)
    }

    @Test func refusedSwitchIsReported() {
        let hw = FakeAudio()
        hw.currentOutput = 2
        hw.refuseOutput = true
        #expect(AudioOutputs.select(3, on: hw) != nil)
        #expect(AudioOutputs.select(2, on: hw) == nil)
    }
}

// MARK: - Command runner (dictation needs)

@Suite struct CommandRunnerGroupTests {
    let env = ["PATH": "/usr/bin:/bin"]

    func tempFile(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-\(name)-\(UUID().uuidString)")
    }

    func alive(_ pidFile: URL) -> Bool {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return kill(pid, 0) == 0
    }

    @Test func timeoutEndsTheChildrenOfTheCommand() throws {
        let pidFile = tempFile("child")
        // The script starts a child that would run 30 s, then waits.
        let r = CommandRunner.runSync(program: "/bin/sh",
                                      arguments: ["-c", "sleep 30 & echo $! > \(pidFile.path); wait"],
                                      environment: env, timeout: 1)
        #expect(r == .failure("stopped after 1 s"))
        usleep(200_000)
        #expect(!alive(pidFile))
        try? FileManager.default.removeItem(at: pidFile)
    }

    @Test func aBackgroundProcessOfASuccessfulCommandKeepsRunning() throws {
        let pidFile = tempFile("recorder")
        // Like `nucleus-dictate start`: a recorder with its own output.
        let r = CommandRunner.runSync(program: "/bin/sh",
                                      arguments: ["-c", "nohup sleep 30 >/dev/null 2>&1 & echo $! > \(pidFile.path)"],
                                      environment: env, timeout: 5)
        #expect(r == .success(output: ""))
        #expect(alive(pidFile))
        if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            kill(pid, SIGKILL)
        }
        try? FileManager.default.removeItem(at: pidFile)
    }

    @Test func aChildHoldingThePipeDoesNotHoldTheResult() {
        let started = Date()
        let r = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "(sleep 20 &) ; echo ok"],
                                      environment: env, timeout: 10)
        #expect(r == .success(output: "ok"))
        #expect(Date().timeIntervalSince(started) < 4)
    }

    @Test func overflowIsAFailureForDictation() {
        let options = CommandRunner.Options(captureLimit: 1000, overflow: .fail, trim: false)
        let r = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "head -c 5000 /dev/zero | tr '\\\\0' a"],
                                      environment: env, timeout: 10, options: options)
        #expect(r == .failure("the output is longer than 1000 bytes"))
        let fits = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "printf 'abc'"],
                                         environment: env, timeout: 10, options: options)
        #expect(fits == .success(output: "abc"))
    }

    @Test func truncationEndsAtAWholeCharacter() {
        // "é" is two bytes; a limit of 3 bytes cuts the second "é".
        let options = CommandRunner.Options(captureLimit: 3, overflow: .truncate, trim: false)
        let r = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "printf 'aéé'"],
                                      environment: env, timeout: 10, options: options)
        #expect(r == .success(output: "aé"))
        #expect(CommandRunner.utf8Prefix(Array("aéé".utf8), limit: 4) == Array("aé".utf8))
        #expect(CommandRunner.utf8Prefix(Array("abc".utf8), limit: 5) == Array("abc".utf8))
    }

    @Test func withoutTrimLeadingWhiteSpaceStays() {
        let r = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "printf '  indented\\n'"],
                                      environment: env, timeout: 10,
                                      options: CommandRunner.Options(trim: false))
        #expect(r == .success(output: "  indented\n"))
    }

    @Test func signalsIgnoredOrBlockedInFreeDeskAreDefaultInTheCommand() {
        // FreeDesk ignores SIGTERM, and dispatch worker threads block
        // signals; the command must get neither.
        let old = signal(SIGTERM, SIG_IGN)
        var block = sigset_t(), previous = sigset_t()
        sigemptyset(&block)
        sigaddset(&block, SIGTERM)
        pthread_sigmask(SIG_BLOCK, &block, &previous)
        defer {
            pthread_sigmask(SIG_SETMASK, &previous, nil)
            signal(SIGTERM, old)
        }
        let r = CommandRunner.runSync(program: "/bin/sh",
                                      arguments: ["-c", "/bin/sleep 5 & p=$!; sleep 0.3; kill -TERM $p; sleep 0.3; kill -0 $p 2>/dev/null && echo survived || echo ended"],
                                      environment: env, timeout: 10)
        #expect(r == .success(output: "ended"))
    }

    @Test func aMissingProgramFailsToStart() {
        let r = CommandRunner.runSync(program: "/nonexistent/program", arguments: [], environment: env, timeout: 5)
        if case .failure(let m) = r { #expect(m.hasPrefix("cannot start")) } else { Issue.record("started") }
    }
}
