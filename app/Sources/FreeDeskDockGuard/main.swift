import Foundation
import FreeDeskCore

// FreeDeskDockGuard restores the macOS Dock settings when FreeDesk exits
// without restoring them (a crash, `kill -9`, a hang that launchd ends).
//
//   FreeDeskDockGuard watch <pid> [--support <folder>]
//       Started by FreeDesk with FreeDesk's process id, in its own session so
//       that launchd does not stop it together with FreeDesk. Waits until that
//       process exits, then restores the backup if FreeDesk left one.
//   FreeDeskDockGuard restore [--support <folder>] [--wait <seconds>]
//       Restores a backup now. Used by `freedesk-off`. Waits up to --wait
//       seconds (default 15) for a running FreeDesk to release the lock.
//   FreeDeskDockGuard status [--support <folder>]
//       Prints whether a backup exists (FreeDesk's values are in place).
//
// Exit codes: 0 done or nothing to do, 1 error, 2 a running FreeDesk holds
// the lock, 64 usage.

func log(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    FileHandle.standardError.write(Data("\(f.string(from: Date())) FreeDeskDockGuard[\(getpid())]: \(s)\n".utf8))
}

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: FreeDeskDockGuard watch <pid> | restore [--wait <s>] | status  [--support <folder>]\n".utf8))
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

let settings = MacDockSettings(supportDirectory: supportDirectory, store: CFPreferenceStore(),
                               restarter: KillallDockRestarter(), log: log)
let lock = FileLock(url: supportDirectory.appendingPathComponent(MacDockSettings.lockFileName))

/// Restores the backup if one exists. The lock keeps the guard from acting
/// while a FreeDesk process manages the settings.
@MainActor func restoreIfNeeded(waitForLock seconds: TimeInterval) -> Int32 {
    guard settings.hasBackup else {
        return 0
    }
    guard lock.lock(timeout: seconds) else {
        log("a running FreeDesk holds \(lock.url.lastPathComponent); it manages the macOS Dock settings")
        return 2
    }
    defer { lock.unlock() }
    do {
        if try settings.restore() { log("restored the macOS Dock settings") }
        return 0
    } catch {
        log("restore failed: \(error)")
        return 1
    }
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
        // before it exits; then there is nothing to do. After a crash
        // launchd starts FreeDesk again within about 10 seconds; the lock
        // is free until then.
        if settings.hasBackup { log("FreeDesk (pid \(pid)) exited without restoring the macOS Dock") }
        exit(restoreIfNeeded(waitForLock: 1))
    }
    if kill(pid, 0) != 0 && errno == ESRCH {
        onExit()
    }
    let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { onExit() } }
    source.resume()
    // The process may have exited between the check and the source start.
    if kill(pid, 0) != 0 && errno == ESRCH { onExit() }
    dispatchMain()

case "restore":
    exit(restoreIfNeeded(waitForLock: waitSeconds))

case "status":
    print(settings.hasBackup ? "hidden by FreeDesk (backup present)" : "not changed by FreeDesk (no backup)")
    exit(0)

default:
    usage()
}
