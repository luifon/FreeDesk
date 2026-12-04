import AppKit
import FreeDeskCore

/// Keeps the macOS Dock hidden while FreeDesk runs and restores it when
/// FreeDesk quits.
///
/// Order at start, so that no moment exists in which the macOS Dock is
/// hidden without a way back:
/// 1. Take the lock `macos-dock.lock`. Only the lock holder changes the
///    macOS Dock settings. If another process holds it (for example a guard
///    that is still restoring after a crash), retry every 2 seconds.
/// 2. Restore a backup left by a run that ended without restoring.
/// 3. Start `FreeDeskDockGuard` and wait until it reports that its exit
///    watcher is registered (up to 5 seconds). Without a ready guard the
///    macOS Dock stays visible and FreeDesk tries again every 30 seconds.
/// 4. Save the current values and hide the macOS Dock (`MacDockSettings`).
///
/// While it runs: every 5 seconds it sets the values again when ⌥⌘D or
/// System Settings changed them. If the guard exits, FreeDesk restores the
/// macOS Dock at once, starts a new guard, and hides the Dock again when the
/// new guard is ready.
///
/// On quit (menu, `freedesk-off`, SIGTERM from launchd) it restores the
/// values. If that restore fails, the backup stays and the guard, which sees
/// FreeDesk exit, tries again.
///
/// When restarting the macOS Dock fails (`LaunchdDockRestarter`: launchd
/// refused, or no new Dock kept running), FreeDesk writes the saved values
/// back without another restart, makes sure a Dock process runs, logs the
/// failure and stops changing the macOS Dock until FreeDesk starts again.
/// It never retries a failed restart in a loop.
@MainActor
final class MacDockManager {
    private let paths: FreeDeskPaths
    private let settings: MacDockSettings
    private let lock: FileLock
    private var checkTimer: Timer?
    private var retryWork: DispatchWorkItem?
    private var guardPid: pid_t?
    private var guardReady = false
    private var stopping = false
    private var loggedLockWait = false
    /// A Dock restart failed: no more changes to the macOS Dock in this run.
    private(set) var restartFailed = false
    private let restarter: LaunchdDockRestarter
    private(set) var isActive = false

    init(paths: FreeDeskPaths = .standard) {
        self.paths = paths
        restarter = LaunchdDockRestarter(log: freedeskLog)
        settings = MacDockSettings(supportDirectory: paths.supportDirectory, store: CFPreferenceStore(),
                                   restarter: restarter, log: freedeskLog)
        lock = FileLock(url: paths.macDockLock)
    }

    func start() {
        guard !stopping else { return }
        guard lock.tryLock() else {
            if !loggedLockWait {
                freedeskLog("macOS Dock: another process holds \(paths.macDockLock.lastPathComponent) (a guard restoring after a crash, or another FreeDesk); trying again every 2 seconds")
                loggedLockWait = true
            }
            schedule(after: 2) { $0.start() }
            return
        }
        isActive = true
        if settings.hasBackup {
            freedeskLog("macOS Dock: a backup from a run that did not restore it is present; restoring it first")
            restoreNow()
        }
        startGuard()
        checkTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        guard isActive, guardReady, !stopping, !restartFailed else { return }
        do { try settings.reapplyIfChanged(ownerPid: getpid()) } catch {
            freedeskLog("macOS Dock: hiding again failed: \(error)")
            if case MacDockError.dockRestartFailed = error { restartDidFail() }
        }
    }

    private func hideNow() {
        guard isActive, guardReady, !stopping, !restartFailed else { return }
        do {
            try settings.hide(ownerPid: getpid())
        } catch {
            freedeskLog("macOS Dock: cannot hide the macOS Dock: \(error); restoring")
            if case MacDockError.dockRestartFailed = error { restartDidFail() } else { restoreNow() }
        }
    }

    @discardableResult
    private func restoreNow() -> Bool {
        do {
            try settings.restore(restartDock: !restartFailed)
            return true
        } catch {
            freedeskLog("macOS Dock: restore failed: \(error); the backup is kept")
            if case MacDockError.dockRestartFailed = error { restartDidFail() }
            return false
        }
    }

    /// A Dock restart failed. Writes the saved values back without stopping
    /// the Dock again, makes sure a Dock process runs, and stops all further
    /// changes to the macOS Dock in this run.
    private func restartDidFail() {
        guard !restartFailed else { return }
        restartFailed = true
        checkTimer?.invalidate()
        do { try settings.restore(restartDock: false) } catch {
            freedeskLog("macOS Dock: writing the saved values back failed: \(error); the backup is kept")
        }
        do { try restarter.ensureDockRunning() } catch {
            freedeskLog("macOS Dock: NO DOCK PROCESS RUNS and it could not be started: \(error). Start it with: launchctl kickstart \(restarter.service)")
        }
        freedeskLog("macOS Dock: a Dock restart failed; FreeDesk does not change the macOS Dock again until it restarts (the macOS Dock stays visible)")
    }

    /// Restores the macOS Dock settings. Called once when FreeDesk quits.
    func stop() {
        stopping = true
        retryWork?.cancel()
        checkTimer?.invalidate()
        guard isActive else { return }
        if !restoreNow() {
            freedeskLog("macOS Dock: FreeDeskDockGuard tries again after FreeDesk exits")
        }
        lock.unlock()
        isActive = false
    }

    private func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor (MacDockManager) -> Void) {
        retryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self { action(self) } } }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: guard process

    /// The guard is next to FreeDesk's executable (`Contents/MacOS/` in the
    /// bundle, `.build/<config>/` for a development build).
    private var guardURL: URL? {
        guard let exe = Bundle.main.executableURL else { return nil }
        let url = exe.deletingLastPathComponent().appendingPathComponent("FreeDeskDockGuard")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private func startGuard() {
        guard isActive, !stopping else { return }
        guardReady = false
        guard let url = guardURL else {
            freedeskLog("macOS Dock: FreeDeskDockGuard is missing next to the executable; the macOS Dock stays visible (trying again in 30 seconds)")
            schedule(after: 30) { $0.startGuard() }
            return
        }
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else {
            freedeskLog("macOS Dock: cannot create a pipe for the guard; trying again in 30 seconds")
            schedule(after: 30) { $0.startGuard() }
            return
        }
        let readEnd = fds[0], writeEnd = fds[1]
        let argv = [url.path, "watch", String(getpid()), "--support", paths.supportDirectory.path]
        let pid = DetachedProcess.spawn(argv, fd3: writeEnd) { [weak self] status in
            MainActor.assumeIsolated { self?.guardExited(status: status) }
        }
        close(writeEnd)
        guard let pid else {
            close(readEnd)
            freedeskLog("macOS Dock: FreeDeskDockGuard did not start; the macOS Dock stays visible (trying again in 30 seconds)")
            schedule(after: 30) { $0.startGuard() }
            return
        }
        guardPid = pid
        DispatchQueue.global(qos: .userInitiated).async {
            let ready = Self.waitForReady(fd: readEnd, timeout: 5)
            close(readEnd)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in self?.guardStarted(pid: pid, ready: ready) }
            }
        }
    }

    private func guardStarted(pid: pid_t, ready: Bool) {
        guard guardPid == pid, isActive, !stopping else { return }
        guard ready else {
            freedeskLog("macOS Dock: FreeDeskDockGuard (pid \(pid)) did not report ready; the macOS Dock stays visible (trying again in 30 seconds)")
            guardPid = nil
            kill(pid, SIGKILL)
            schedule(after: 30) { $0.startGuard() }
            return
        }
        guardReady = true
        freedeskLog("macOS Dock: FreeDeskDockGuard ready (pid \(pid))")
        hideNow()
    }

    private func guardExited(status: Int32) {
        let wasReady = guardReady
        guardPid = nil
        guardReady = false
        guard isActive, !stopping else { return }
        freedeskLog("macOS Dock: FreeDeskDockGuard exited (status \(status)); restoring the macOS Dock until a new guard is ready")
        if wasReady { restoreNow() }
        schedule(after: 1) { $0.startGuard() }
    }

    /// Reads "ready" from the guard's pipe, waiting at most `timeout` seconds.
    nonisolated static func waitForReady(fd: Int32, timeout: TimeInterval) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 16)
        var received = ""
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(max(1, end.timeIntervalSinceNow * 1000))
            guard poll(&p, 1, ms) > 0 else { continue }
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { return false }      // closed without "ready"
            received += String(decoding: buffer[0..<n], as: UTF8.self)
            if received.contains("ready") { return true }
        }
        return false
    }
}
