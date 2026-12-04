import Foundation
import FreeDeskCore

// FreeDeskDockGuard restores the macOS Dock settings when FreeDesk exits
// without restoring them (a crash, `kill -9`, a hang that launchd ends).
//
//   FreeDeskDockGuard watch <pid> [--support <folder>]
//       Started by FreeDesk with FreeDesk's process id, in its own session so
//       that launchd does not stop it together with FreeDesk. When its exit
//       watcher is registered it writes "ready" to file descriptor 3 (if
//       open); FreeDesk hides the macOS Dock only after that. When the
//       process exits, it restores the backup if FreeDesk left one.
//   FreeDeskDockGuard restore [--support <folder>] [--wait <seconds>]
//       Restores a backup now. Waits up to --wait seconds (default 15) for a
//       running FreeDesk to release the lock.
//   FreeDeskDockGuard status [--support <folder>]
//       Prints whether a backup exists and whether it is valid.
//   FreeDeskDockGuard restore-mic [--follow] [--support <folder>]
//       Restores the input devices that FreeDesk muted (mic-mute.json), for
//       use while FreeDesk does not run (freedesk-off runs it). Prints what
//       it restored and what is still muted. With --follow and devices that
//       are not connected, it keeps running, restores each device when it
//       connects, and ends when nothing is left or when FreeDesk runs again
//       (FreeDesk holds mic-mute.lock and restores the rest itself).
//       Exit codes: 0 nothing left, 1 devices still muted, 2 FreeDesk runs.
//   FreeDeskDockGuard restart-dock
//       Restarts the macOS Dock as FreeDesk does (LaunchdDockRestarter);
//       exit 1 when it failed. Does not change any setting.
//
// Exit codes: 0 restored or nothing to restore, 1 the restore failed (the
// backup is kept; the message says why), 2 a running FreeDesk holds the
// lock, 64 usage.

func log(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    FileHandle.standardError.write(Data("\(f.string(from: Date())) FreeDeskDockGuard[\(getpid())]: \(s)\n".utf8))
}

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: FreeDeskDockGuard watch <pid> | restore [--wait <s>] | status | restart-dock | restore-mic [--follow]  [--support <folder>]\n".utf8))
    exit(64)
}

var args = Array(CommandLine.arguments.dropFirst())
var supportDirectory = FreeDeskPaths.standard.supportDirectory
var waitSeconds: TimeInterval = 15
if let i = args.firstIndex(of: "--support"), i + 1 < args.count {
    supportDirectory = URL(fileURLWithPath: args[i + 1], isDirectory: true)
    args.removeSubrange(i...(i + 1))
}
if let i = args.firstIndex(of: "--wait"), i + 1 < args.count, let s = TimeInterval(args[i + 1]) {
    waitSeconds = s
    args.removeSubrange(i...(i + 1))
}
guard let command = args.first else { usage() }

let restarter = LaunchdDockRestarter(log: log)
let settings = MacDockSettings(supportDirectory: supportDirectory, store: CFPreferenceStore(),
                               restarter: restarter, log: log)
let lock = FileLock(url: supportDirectory.appendingPathComponent(MacDockSettings.lockFileName))

/// Restores the backup if one exists, with up to three attempts. The lock
/// keeps the guard from acting while a FreeDesk process manages the
/// settings.
@MainActor func restoreIfNeeded(waitForLock seconds: TimeInterval) -> Int32 {
    guard settings.hasBackup else { return 0 }
    guard lock.lock(timeout: seconds) else {
        log("a running FreeDesk holds \(lock.url.lastPathComponent); it manages the macOS Dock settings")
        return 2
    }
    defer { lock.unlock() }
    for attempt in 1...3 {
        do {
            if try settings.restore() { log("restored and checked the macOS Dock settings") }
            return 0
        } catch let error as MacDockError {
            log("restore attempt \(attempt) failed: \(error); the backup is kept")
            if case .backupInvalid = error { return 1 }
            if case .backupUnreadable = error { return 1 }
            if case .dockRestartFailed = error {
                // Never retry a failed Dock restart: write the values back
                // without stopping the Dock, and make sure a Dock runs.
                do {
                    try settings.restore(restartDock: false)
                    log("wrote the saved values back without a Dock restart; the Dock reads them at its next start")
                } catch {
                    log("writing the saved values back failed: \(error); the backup is kept")
                }
                do { try restarter.ensureDockRunning() } catch {
                    log("NO DOCK PROCESS RUNS and it could not be started: \(error)")
                }
                return 1
            }
        } catch {
            log("restore attempt \(attempt) failed: \(error); the backup is kept")
        }
        sleep(2)
    }
    return 1
}

/// Tells FreeDesk that the exit watcher is registered.
func signalReady() {
    guard fcntl(3, F_GETFD) != -1 else { return }
    _ = "ready\n".withCString { write(3, $0, 6) }
    close(3)
}

switch command {
case "watch":
    guard args.count >= 2, let pid = Int32(args[1]), pid > 0 else { usage() }
    // Ignore the signals that end a session; only FreeDesk's exit matters.
    signal(SIGHUP, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    signal(SIGPIPE, SIG_IGN)

    let onExit: @MainActor () -> Void = {
        // A FreeDesk that quits normally restores and deletes the backup
        // before it exits; then there is nothing to do.
        if settings.hasBackup { log("FreeDesk (pid \(pid)) exited without restoring the macOS Dock") }
        exit(restoreIfNeeded(waitForLock: 5))
    }
    if kill(pid, 0) != 0 && errno == ESRCH { onExit() }
    let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { onExit() } }
    source.resume()
    // The process may have exited between the check and the source start.
    if kill(pid, 0) != 0 && errno == ESRCH { onExit() }
    signalReady()
    dispatchMain()

case "restore":
    exit(restoreIfNeeded(waitForLock: waitSeconds))

case "restart-dock":
    // Restarts the macOS Dock the way FreeDesk does (for checks of the
    // restart, with FREEDESK_TEST_DOCK_RESTART for its failure paths).
    do {
        try restarter.restartDock()
        log("the Dock restarted (pid \(SystemDockProcessControl(environment: [:]).dockPid().map(String.init) ?? "none"))")
        exit(0)
    } catch {
        log("restart failed: \(error)")
        exit(1)
    }

case "restore-mic":
    let follow = args.contains("--follow")
    let micStore = MicMuteStore(url: supportDirectory.appendingPathComponent(MicMuteStore.fileName))
    let micLock = FileLock(url: supportDirectory.appendingPathComponent(MicMuteStore.lockFileName))
    let audio = CoreAudioHardware()
    let mic = MicMuteController(hardware: audio, store: micStore, log: log)

    /// One attempt under the lock. Returns the exit code, or nil to keep
    /// following.
    @MainActor func attempt(first: Bool) -> Int32? {
        guard micLock.lock(timeout: first ? 3 : 0.5) else {
            print("microphones: FreeDesk runs; it restores them")
            return 2
        }
        defer { micLock.unlock() }
        guard let report = mic.restoreAtStart() else {
            if first { print("microphones: nothing to restore") }
            return 0
        }
        if !report.changed.isEmpty { print("microphones: restored \(report.changed.joined(separator: ", "))") }
        if !report.failed.isEmpty { print("microphones: CoreAudio refused \(report.failed.joined(separator: ", "))") }
        if let e = report.journalError { print("microphones: \(e)") }
        guard !report.pending.isEmpty else { return report.journalError == nil ? 0 : 1 }
        if first { print("microphones: still muted by FreeDesk: \(report.pending.joined(separator: ", "))") }
        return follow ? nil : 1
    }

    if let code = attempt(first: true) { exit(code) }
    signal(SIGHUP, SIG_IGN)
    log("restore-mic: waiting for the devices to connect")
    audio.onChange = {
        MainActor.assumeIsolated {
            if let code = attempt(first: false) {
                log("restore-mic: done (\(code == 2 ? "FreeDesk runs" : "nothing left"))")
                exit(code == 2 ? 0 : code)
            }
        }
    }
    audio.startListening()
    // FreeDesk can start without a device change; check the lock each minute.
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 60, repeating: 60)
    timer.setEventHandler {
        MainActor.assumeIsolated {
            if micLock.tryLock() { micLock.unlock() } else {
                log("restore-mic: FreeDesk runs; it restores the rest")
                exit(0)
            }
        }
    }
    timer.resume()
    dispatchMain()

case "status":
    do {
        if let backup = try settings.readBackup() {
            print("hidden by FreeDesk: backup present (format \(backup.format), saved \(ISO8601DateFormatter().string(from: backup.savedAt)))")
        } else {
            print("not changed by FreeDesk (no backup)")
        }
        exit(0)
    } catch {
        print("backup present but not usable: \(error)")
        exit(1)
    }

default:
    usage()
}
