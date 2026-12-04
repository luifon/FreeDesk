import AppKit
import FreeDeskCore

/// Keeps the macOS Dock hidden while FreeDesk runs and restores it when
/// FreeDesk quits.
///
/// - At start it takes the lock `macos-dock.lock`. Only the lock holder
///   changes the macOS Dock settings; a second FreeDesk process leaves them
///   alone.
/// - A backup left by a run that ended without restoring (both FreeDesk and
///   its guard stopped, for example at logout) is restored first.
/// - Then it saves the current values and hides the macOS Dock
///   (`MacDockSettings`), and starts `FreeDeskDockGuard`, which restores the
///   backup if FreeDesk exits without doing it.
/// - Every 5 seconds it checks the values and sets them again when ⌥⌘D or
///   System Settings changed them.
/// - On quit (menu, `freedesk-off`, SIGTERM from launchd) it restores the
///   values and restarts the macOS Dock.
@MainActor
final class MacDockManager {
    private let paths: FreeDeskPaths
    private let settings: MacDockSettings
    private let lock: FileLock
    private var timer: Timer?
    private var guardPid: pid_t?
    private var stopping = false
    private(set) var isActive = false

    init(paths: FreeDeskPaths = .standard) {
        self.paths = paths
        settings = MacDockSettings(supportDirectory: paths.supportDirectory, store: CFPreferenceStore(),
                                   restarter: KillallDockRestarter(), log: freedeskLog)
        lock = FileLock(url: paths.macDockLock)
    }

    func start() {
        guard lock.tryLock() else {
            freedeskLog("macOS Dock: another FreeDesk process manages the macOS Dock settings; this one leaves them alone")
            return
        }
        isActive = true
        do {
            if settings.hasBackup {
                freedeskLog("macOS Dock: a backup from a run that did not restore it is present; restoring it first")
                try settings.restore()
            }
            try settings.hide(ownerPid: getpid())
        } catch {
            freedeskLog("macOS Dock: cannot hide the macOS Dock: \(error)")
        }
        startGuard()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        guard isActive, !stopping else { return }
        do { try settings.reapplyIfChanged(ownerPid: getpid()) } catch {
            freedeskLog("macOS Dock: check failed: \(error)")
        }
    }

    /// Restores the macOS Dock settings. Called once when FreeDesk quits.
    func stop() {
        guard isActive, !stopping else { return }
        stopping = true
        timer?.invalidate()
        do { try settings.restore() } catch { freedeskLog("macOS Dock: restore failed: \(error)") }
        lock.unlock()
        isActive = false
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
        guard let url = guardURL else {
            freedeskLog("macOS Dock: FreeDeskDockGuard is missing next to the executable; a crash will leave the macOS Dock hidden until FreeDesk starts again")
            return
        }
        let argv = [url.path, "watch", String(getpid()), "--support", paths.supportDirectory.path]
        guardPid = DetachedProcess.spawn(argv) { [weak self] status in
            MainActor.assumeIsolated {
                guard let self, !self.stopping, self.isActive else { return }
                // The guard must run as long as FreeDesk runs.
                freedeskLog("macOS Dock: FreeDeskDockGuard exited (status \(status)); starting it again")
                self.guardPid = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    MainActor.assumeIsolated { self?.startGuard() }
                }
            }
        }
        if let guardPid { freedeskLog("macOS Dock: FreeDeskDockGuard watching (pid \(guardPid))") }
    }
}
