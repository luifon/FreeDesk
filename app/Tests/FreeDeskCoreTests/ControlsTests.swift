import Foundation
import Testing
@testable import FreeDeskCore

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

// MARK: - Command runner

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
        let pidFile = tempFile("background")
        // The background process redirects both output streams.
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

    @Test func overflowCanBeConfiguredAsAFailure() {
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
