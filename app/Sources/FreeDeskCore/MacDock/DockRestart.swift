import Foundation

/// The result of a command.
public struct CommandResult: Equatable, Sendable {
    public var status: Int32
    /// Standard output and standard error together.
    public var output: String
    public init(status: Int32, output: String) {
        self.status = status
        self.output = output
    }
}

/// The process operations that restarting the Dock needs. The system
/// implementation runs real commands; tests use a scripted one.
public protocol DockProcessControl: AnyObject {
    /// The process id of the current user's Dock, if one runs.
    func dockPid() -> Int32?
    func isAlive(_ pid: Int32) -> Bool
    /// Runs a program and waits for it. A program that cannot start gives
    /// status 127 and the reason in `output`.
    func run(_ path: String, _ args: [String]) -> CommandResult
    func wait(_ seconds: TimeInterval)
}

/// Restarts the macOS Dock so it reads its preferences again, and makes
/// sure a Dock process runs afterwards.
///
/// Rules (the Dock gives ⌘Tab, Mission Control and Space switching; a Mac
/// without a Dock process has none of them):
/// - A running Dock is stopped only through launchd's own restart,
///   `launchctl kickstart -k gui/<uid>/com.apple.Dock.agent`, and only after
///   `launchctl print` shows that launchd knows that job. Nothing else stops
///   the Dock (no `killall`).
/// - When launchd refuses the restart and the old Dock still runs, the old
///   Dock is kept and the restart fails with launchctl's message.
/// - A restart counts only when a new Dock process runs and still runs 2
///   seconds later.
/// - When no Dock process runs (after a refused or failed restart, or
///   before), the Dock is started in this order until one stays running:
///   `launchctl kickstart`, `launchctl bootstrap` of
///   `/System/Library/LaunchAgents/com.apple.Dock.plist`, `open -a Dock`.
///   When all fail, the restart fails with every step's error, and callers
///   stop changing the Dock.
///
/// Background: on 2026-12-04 (macOS 27.2), after about 65 restarts in one
/// night, `killall Dock` left the Mac without a Dock: the Dock exited with
/// status 1 and launchd did not start it again.
public final class LaunchdDockRestarter: DockRestarter {
    public static let plistPath = "/System/Library/LaunchAgents/com.apple.Dock.plist"

    private let control: DockProcessControl
    private let uid: uid_t
    private let log: (String) -> Void
    /// How long to wait for a new Dock process after a start command.
    let newProcessTimeout: TimeInterval
    /// How long a new Dock process must keep running to count.
    let stableSeconds: TimeInterval
    let pollInterval: TimeInterval

    public init(control: DockProcessControl = SystemDockProcessControl(), uid: uid_t = getuid(),
                newProcessTimeout: TimeInterval = 5, stableSeconds: TimeInterval = 2, pollInterval: TimeInterval = 0.1,
                log: @escaping (String) -> Void = { _ in }) {
        self.control = control
        self.uid = uid
        self.newProcessTimeout = newProcessTimeout
        self.stableSeconds = stableSeconds
        self.pollInterval = pollInterval
        self.log = log
    }

    public var service: String { "gui/\(uid)/com.apple.Dock.agent" }

    public func restartDock() throws {
        let before = control.dockPid()
        let listed = control.run("/bin/launchctl", ["print", service])
        guard listed.status == 0 else {
            let why = "launchctl print \(service) failed (status \(listed.status)\(Self.detail(listed.output)))"
            if let pid = before {
                throw MacDockError.dockRestartFailed("\(why); the running Dock (pid \(pid)) was not stopped")
            }
            try startDock(reason: "\(why) and no Dock process runs")
            return
        }
        let kick = control.run("/bin/launchctl", ["kickstart", "-k", service])
        if kick.status != 0 {
            let why = "launchctl kickstart -k failed (status \(kick.status)\(Self.detail(kick.output)))"
            if let pid = control.dockPid(), stays(pid) {
                if pid != before {
                    // The old Dock stopped and launchd started a new one: the
                    // new process has read the settings.
                    log("macOS Dock: \(why), but a new Dock process runs (pid \(pid))")
                    return
                }
                throw MacDockError.dockRestartFailed("\(why); the running Dock (pid \(pid)) was kept, so it has not read the new settings")
            }
            try startDock(reason: "\(why) and no Dock process runs")
            return
        }
        if let pid = waitForDock(notEqualTo: before), stays(pid) { return }
        try startDock(reason: "no new Dock process kept running after launchctl kickstart -k")
    }

    /// Starts the Dock when no Dock process runs. Returns at once when one
    /// runs; throws when every way to start it failed.
    public func ensureDockRunning() throws {
        try startDock(reason: "no Dock process runs")
    }

    private func startDock(reason: String) throws {
        if let pid = control.dockPid(), stays(pid) { return }
        var errors = [reason]
        let steps: [(String, String, [String])] = [
            ("launchctl kickstart", "/bin/launchctl", ["kickstart", service]),
            ("launchctl bootstrap", "/bin/launchctl", ["bootstrap", "gui/\(uid)", Self.plistPath]),
            ("open -a Dock", "/usr/bin/open", ["-a", "Dock"]),
        ]
        for (label, path, args) in steps {
            let r = control.run(path, args)
            if let pid = waitForDock(notEqualTo: nil), stays(pid) {
                log("macOS Dock: started with \(label) (pid \(pid)) after: \(errors.joined(separator: "; "))")
                return
            }
            errors.append(r.status == 0 ? "\(label): no Dock process kept running"
                                        : "\(label) failed (status \(r.status)\(Self.detail(r.output)))")
        }
        throw MacDockError.dockRestartFailed(errors.joined(separator: "; "))
    }

    /// Waits for a Dock process whose id differs from `old`.
    private func waitForDock(notEqualTo old: Int32?) -> Int32? {
        var waited: TimeInterval = 0
        while true {
            if let pid = control.dockPid(), pid != old { return pid }
            if waited >= newProcessTimeout { return nil }
            control.wait(pollInterval)
            waited += pollInterval
        }
    }

    /// True when the process still runs after `stableSeconds`.
    private func stays(_ pid: Int32) -> Bool {
        control.wait(stableSeconds)
        return control.isAlive(pid) && control.dockPid() == pid
    }

    private static func detail(_ output: String) -> String {
        let t = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "" : ": " + t.split(separator: "\n").prefix(2).joined(separator: " ")
    }
}

/// Real processes and commands.
///
/// Test switch for live checks of the failure paths, without breaking
/// launchd: `FREEDESK_TEST_DOCK_RESTART` =
/// - `refuse`: `launchctl kickstart -k` is not run and reports status 1;
/// - `no-service`: `launchctl print` is not run and reports status 113;
/// - `stop-and-refuse`: stops the Dock with `killall Dock`, then reports
///   `kickstart -k` as failed and also fails `launchctl kickstart` and
///   `launchctl bootstrap` (not run). launchd usually starts a new Dock on
///   its own after `killall`; if not, only `open -a Dock` can.
/// - `no-dock`: the real Dock keeps running, but it is reported as absent
///   until `open -a Dock` has run; `kickstart -k`, `kickstart` and
///   `bootstrap` report failures (not run). This runs the whole start order
///   without stopping the Dock.
public final class SystemDockProcessControl: DockProcessControl {
    private let testMode: String?
    /// `no-dock` test mode: `open -a Dock` has run.
    private var openRan = false

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        testMode = environment["FREEDESK_TEST_DOCK_RESTART"]
    }

    public func dockPid() -> Int32? {
        if testMode == "no-dock" && !openRan { return nil }
        let out = execute("/usr/bin/pgrep", ["-x", "-U", String(getuid()), "Dock"])
        guard out.status == 0 else { return nil }
        return out.output.split(separator: "\n").first.flatMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }

    public func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    public func run(_ path: String, _ args: [String]) -> CommandResult {
        if let mode = testMode, path == "/bin/launchctl" {
            let simulated = CommandResult(status: 1, output: "simulated failure (FREEDESK_TEST_DOCK_RESTART=\(mode))")
            switch (mode, args.first, args.contains("-k")) {
            case ("refuse", "kickstart", true):
                return simulated
            case ("no-service", "print", _):
                return CommandResult(status: 113, output: "simulated: could not find service (FREEDESK_TEST_DOCK_RESTART=no-service)")
            case ("stop-and-refuse", "kickstart", true):
                _ = execute("/usr/bin/killall", ["Dock"])
                return simulated
            case ("stop-and-refuse", "kickstart", false), ("stop-and-refuse", "bootstrap", _),
                 ("no-dock", "kickstart", _), ("no-dock", "bootstrap", _):
                return simulated
            default:
                break
            }
        }
        if testMode == "no-dock", path == "/usr/bin/open" { openRan = true }
        return execute(path, args)
    }

    public func wait(_ seconds: TimeInterval) {
        usleep(useconds_t(max(0, seconds) * 1_000_000))
    }

    private func execute(_ path: String, _ args: [String]) -> CommandResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch {
            return CommandResult(status: 127, output: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return CommandResult(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}
