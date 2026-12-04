import Foundation
import Testing
@testable import FreeDeskCore

/// A scripted Dock: which commands start or stop it, and whether a started
/// Dock keeps running. Time is virtual.
private final class FakeDock: DockProcessControl {
    var pid: Int32?
    var nextPid: Int32 = 500
    var commands: [String] = []

    var printStatus: Int32 = 0
    /// Status of `kickstart -k`.
    var kickKStatus: Int32 = 0
    /// `kickstart -k` with status 0 stops the Dock and starts a new one.
    var kickKStarts = true
    /// `kickstart -k` with a nonzero status still stops the old Dock.
    var refusalStopsDock = false
    var plainKickStarts = true
    var plainKickStatus: Int32 = 0
    var bootstrapStarts = false
    var bootstrapStatus: Int32 = 5
    var openStarts = true
    /// Started Dock processes exit right away (seen once, gone after a wait).
    var startedDocksExit = false
    /// Runs when `kickstart -k` is refused (launchd's own reaction).
    var onRefusal: (() -> Void)?
    private var exiting: Int32?

    init(running: Bool = true) { pid = running ? 100 : nil }

    func dockPid() -> Int32? { pid }
    func isAlive(_ p: Int32) -> Bool { pid == p }
    func wait(_ seconds: TimeInterval) {
        if let e = exiting, pid == e { pid = nil; exiting = nil }
    }

    private func start() {
        pid = nextPid
        nextPid += 1
        if startedDocksExit { exiting = pid }
    }

    func run(_ path: String, _ args: [String]) -> CommandResult {
        let name = ([URL(fileURLWithPath: path).lastPathComponent] + args.prefix(2)).joined(separator: " ")
        commands.append(name)
        switch (path, args.first) {
        case ("/bin/launchctl", "print"):
            return CommandResult(status: printStatus, output: printStatus == 0 ? "state = running" : "Could not find service")
        case ("/bin/launchctl", "kickstart") where args.contains("-k"):
            if kickKStatus != 0 {
                if refusalStopsDock { pid = nil }
                onRefusal?()
                return CommandResult(status: kickKStatus, output: "Operation not permitted")
            }
            pid = nil
            if kickKStarts { start() }
            return CommandResult(status: 0, output: "")
        case ("/bin/launchctl", "kickstart"):
            if plainKickStarts, pid == nil { start() }
            return CommandResult(status: plainKickStatus, output: plainKickStatus == 0 ? "" : "kickstart failed")
        case ("/bin/launchctl", "bootstrap"):
            if bootstrapStarts, pid == nil { start() }
            return CommandResult(status: bootstrapStatus, output: bootstrapStatus == 0 ? "" : "Bootstrap failed: 5: Input/output error")
        case ("/usr/bin/open", _):
            if openStarts, pid == nil { start() }
            return CommandResult(status: 0, output: "")
        default:
            Issue.record("unexpected command \(name)")
            return CommandResult(status: 1, output: "")
        }
    }
}

private func restarter(_ dock: FakeDock) -> LaunchdDockRestarter {
    LaunchdDockRestarter(control: dock, uid: 501, newProcessTimeout: 1, stableSeconds: 1, pollInterval: 0.5)
}

private func failure(_ body: () throws -> Void) -> String? {
    do { try body(); return nil } catch let MacDockError.dockRestartFailed(s) { return s } catch { return "\(error)" }
}

@Suite("Dock restart")
struct DockRestartTests {
    @Test("kickstart -k restarts the Dock; nothing else runs")
    func normal() throws {
        let dock = FakeDock()
        try restarter(dock).restartDock()
        #expect(dock.pid == 500)
        #expect(dock.commands == ["launchctl print gui/501/com.apple.Dock.agent", "launchctl kickstart -k"])
    }

    @Test("launchd refuses the restart: the running Dock is kept and the error names launchctl's message")
    func refusedKeepsDock() {
        let dock = FakeDock()
        dock.kickKStatus = 1
        let message = failure { try restarter(dock).restartDock() }
        #expect(dock.pid == 100)
        #expect(message?.contains("Operation not permitted") == true)
        #expect(message?.contains("was kept") == true)
        #expect(!dock.commands.contains { $0.hasPrefix("open") || $0.contains("bootstrap") })
    }

    @Test("A refusal after which launchd started a new Dock counts as a restart")
    func refusedButRestarted() throws {
        let dock = FakeDock()
        dock.kickKStatus = 1
        // launchd replaced the Dock although kickstart reported an error.
        dock.onRefusal = { dock.pid = 777 }
        try restarter(dock).restartDock()
        #expect(dock.pid == 777)
        #expect(!dock.commands.contains { $0.hasPrefix("open") || $0.contains("bootstrap") })
    }

    @Test("launchd does not list the job: the running Dock is not stopped")
    func unknownService() {
        let dock = FakeDock()
        dock.printStatus = 113
        let message = failure { try restarter(dock).restartDock() }
        #expect(dock.pid == 100)
        #expect(message?.contains("was not stopped") == true)
        #expect(dock.commands == ["launchctl print gui/501/com.apple.Dock.agent"])
    }

    @Test("A refused restart that stopped the Dock: it is started again by plain kickstart")
    func refusedAndStopped() throws {
        let dock = FakeDock()
        dock.kickKStatus = 1
        dock.refusalStopsDock = true
        try restarter(dock).restartDock()
        #expect(dock.pid == 500)
        #expect(dock.commands.last == "launchctl kickstart gui/501/com.apple.Dock.agent")
    }

    @Test("No new Dock after kickstart -k: kickstart, then bootstrap, then open -a Dock")
    func fallbackOrder() throws {
        let dock = FakeDock()
        dock.kickKStarts = false
        dock.plainKickStarts = false
        dock.plainKickStatus = 37
        dock.bootstrapStarts = false
        try restarter(dock).restartDock()
        #expect(dock.pid == 500)
        #expect(Array(dock.commands.suffix(3)) == ["launchctl kickstart gui/501/com.apple.Dock.agent",
                                                   "launchctl bootstrap gui/501", "open -a Dock"])
    }

    @Test("Bootstrap starts the Dock when kickstart cannot")
    func bootstrapStarts() throws {
        let dock = FakeDock()
        dock.kickKStarts = false
        dock.plainKickStarts = false
        dock.bootstrapStarts = true
        dock.bootstrapStatus = 0
        try restarter(dock).restartDock()
        #expect(dock.pid == 500)
        #expect(!dock.commands.contains("open -a Dock"))
    }

    @Test("A new Dock that exits at once does not count; every way failing is a failure with each step")
    func replacementExits() {
        let dock = FakeDock()
        dock.startedDocksExit = true
        let message = failure { try restarter(dock).restartDock() }
        #expect(dock.pid == nil)
        #expect(message?.contains("no new Dock process kept running") == true)
        #expect(message?.contains("launchctl kickstart") == true)
        #expect(message?.contains("launchctl bootstrap failed (status 5") == true)
        #expect(message?.contains("open -a Dock: no Dock process kept running") == true)
    }

    @Test("ensureDockRunning does nothing while a Dock runs and starts one when none runs")
    func ensure() throws {
        let running = FakeDock()
        try restarter(running).ensureDockRunning()
        #expect(running.commands.isEmpty && running.pid == 100)
        let stopped = FakeDock(running: false)
        try restarter(stopped).ensureDockRunning()
        #expect(stopped.pid == 500)
        #expect(stopped.commands == ["launchctl kickstart gui/501/com.apple.Dock.agent"])
    }

    @Test("No Dock and an unknown job: started without kickstart -k")
    func noDockUnknownJob() throws {
        let dock = FakeDock(running: false)
        dock.printStatus = 113
        try restarter(dock).restartDock()
        #expect(dock.pid == 500)
        #expect(!dock.commands.contains("launchctl kickstart -k"))
    }
}

@Suite("Restore without a Dock restart")
struct RestoreWithoutRestartTests {
    private final class Store: PreferenceStore {
        var values: [String: PreferenceValue] = [:]
        func value(forKey key: String) -> PreferenceValue? { values[key] }
        func setValue(_ value: PreferenceValue?, forKey key: String) { values[key] = value }
        func synchronize() -> Bool { true }
    }
    private final class FailingRestarter: DockRestarter {
        var calls = 0
        func restartDock() throws { calls += 1; throw MacDockError.dockRestartFailed("refused") }
    }

    @Test("After a failed restart the saved values are written back without another restart")
    func restoreNoRestart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store()
        let restarter = FailingRestarter()
        let s = MacDockSettings(supportDirectory: dir, store: store, restarter: restarter)
        #expect(throws: MacDockError.dockRestartFailed("refused")) { try s.hide(ownerPid: 1) }
        #expect(s.hasBackup)
        #expect(try s.restore(restartDock: false))
        #expect(restarter.calls == 1)
        #expect(store.values["autohide"] == nil && store.values["autohide-delay"] == nil)
        #expect(!s.hasBackup)
    }
}
