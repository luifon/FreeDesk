import Foundation

/// Starts programs in their own session (`POSIX_SPAWN_SETSID`).
///
/// launchd stops the processes of FreeDesk's process group together with
/// FreeDesk. Programs that must outlive FreeDesk use their own session: the
/// Dock guard (it acts after FreeDesk exits), `freedesk-off` (it stops
/// FreeDesk's launchd job) and apps or instances that the Dock starts.
/// Standard output and standard error go to FreeDesk's log; standard input
/// is `/dev/null`; no other file descriptor is inherited.
enum DetachedProcess {
    private static var sources: [Int32: DispatchSourceProcess] = [:]
    private static let lock = NSLock()

    /// Starts `argv[0]` (an absolute path, or a name looked up in `PATH`) and
    /// returns its process id. `onExit` gets the exit status when the program
    /// ends; FreeDesk collects it so no finished process remains as a zombie.
    /// `fd3`: a file descriptor the program gets as its descriptor 3 (for
    /// example the write end of a pipe it reports readiness on).
    @discardableResult
    static func spawn(_ argv: [String], fd3: Int32? = nil, onExit: ((Int32) -> Void)? = nil) -> pid_t? {
        guard let program = argv.first, !program.isEmpty else { return nil }
        let path = resolve(program)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addinherit_np(&actions, 2)
        posix_spawn_file_actions_adddup2(&actions, 2, 1)
        if let fd3 { posix_spawn_file_actions_adddup2(&actions, fd3, 3) }

        var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        defer { for p in cArgs { free(p) } }
        let env = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        var cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup($0) } + [nil]
        defer { for p in cEnv { free(p) } }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, path, &actions, &attr, &cArgs, &cEnv)
        guard status == 0 else {
            freedeskLog("spawn: cannot start \(path): \(String(cString: strerror(status)))")
            return nil
        }
        reap(pid, onExit: onExit)
        return pid
    }

    private static func reap(_ pid: pid_t, onExit: ((Int32) -> Void)?) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler {
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            lock.lock(); sources[pid]?.cancel(); sources[pid] = nil; lock.unlock()
            onExit?(status)
        }
        lock.lock(); sources[pid] = source; lock.unlock()
        source.resume()
        // The process may have ended before the source started.
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid {
            lock.lock(); sources[pid]?.cancel(); sources[pid] = nil; lock.unlock()
            DispatchQueue.main.async { onExit?(status) }
        }
    }

    /// `~` expands to the home folder; a bare name is looked up in `PATH`
    /// and the usual tool folders.
    static func resolve(_ program: String) -> String {
        let expanded = (program as NSString).expandingTildeInPath
        if expanded.contains("/") { return expanded }
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        for dir in path.split(separator: ":") {
            let candidate = "\(dir)/\(expanded)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return expanded
    }
}
