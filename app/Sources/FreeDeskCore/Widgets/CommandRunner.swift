import Foundation

/// Runs a configured command (a program and its arguments, never a shell)
/// with a time limit, off the calling thread.
///
/// - The program starts in its own process group (`POSIX_SPAWN_SETPGROUP`).
///   At the time limit the whole group gets SIGTERM, and SIGKILL one second
///   later, so children of the program (for example a transcriber started by
///   a script) end with it. The time-limit failure is reported only after
///   no process of the group exists any more (at most `groupGrace` after
///   SIGKILL; otherwise the failure says that some still run). After a
///   normal exit the group is left alone: a program may start a background
///   process on purpose (a recorder).
/// - Standard output and standard error are read at the same time, each into
///   a buffer of at most `Options.captureLimit` bytes; reading continues past
///   the limit and drops the rest, so the program never waits on a full pipe.
///   With `Overflow.fail` more output is a failure; with `.truncate` the kept
///   text ends at a whole UTF-8 character.
/// - A child process that keeps a pipe open does not delay the result: after
///   the program exits, the readers wait at most `pipeGrace`, then stop and
///   close their ends of the pipes.
/// - Only the two pipes and `/dev/null` (standard input) are passed to the
///   program; no other file descriptor of FreeDesk is inherited. Every
///   signal starts with its default action and unblocked (FreeDesk itself
///   ignores SIGINT, SIGTERM and SIGHUP).
public enum CommandRunner {
    public enum Outcome: Equatable, Sendable {
        case success(output: String)
        /// The first line of the error output, the exit status, the time
        /// limit, or output over the limit.
        case failure(String)
    }

    public enum Overflow: Sendable {
        /// Keep the first `captureLimit` bytes (cut at a whole character).
        case truncate
        /// Report a failure.
        case fail
    }

    public struct Options: Sendable {
        public var captureLimit: Int
        public var overflow: Overflow
        /// Remove white space and line breaks at both ends of the output.
        public var trim: Bool
        /// The program's working directory; `nil`: FreeDesk's own (`/` for
        /// the launchd job).
        public var workingDirectory: String?

        public init(captureLimit: Int = CommandRunner.captureLimit, overflow: Overflow = .truncate, trim: Bool = true,
                    workingDirectory: String? = nil) {
            self.captureLimit = captureLimit
            self.overflow = overflow
            self.trim = trim
            self.workingDirectory = workingDirectory
        }
    }

    public static let captureLimit = 64 * 1024
    public static let pipeGrace: TimeInterval = 1
    /// After the time limit: how long FreeDesk waits for every process of
    /// the group to end after SIGKILL before it reports that some did not.
    public static let groupGrace: TimeInterval = 3

    /// Calls `completion` once, on `queue`.
    public static func run(program: String, arguments: [String], environment: [String: String],
                           timeout: TimeInterval, options: Options = Options(), queue: DispatchQueue = .main,
                           completion: @escaping @Sendable (Outcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = runSync(program: program, arguments: arguments, environment: environment,
                                  timeout: timeout, options: options)
            queue.async { completion(outcome) }
        }
    }

    /// Runs the command and waits for its outcome on the calling thread.
    public static func runSync(program: String, arguments: [String], environment: [String: String],
                               timeout: TimeInterval, options: Options = Options()) -> Outcome {
        var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { return .failure("cannot start: no pipe (\(String(cString: strerror(errno))))") }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            return .failure("cannot start: no pipe (\(String(cString: strerror(errno))))")
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Every signal back to its default action and none blocked: FreeDesk
        // ignores SIGINT, SIGTERM and SIGHUP itself (it handles them with
        // dispatch sources), and posix_spawn would pass that on, so a
        // recorder would ignore the SIGINT that stops it.
        var defaults = sigset_t()
        sigfillset(&defaults)
        var noMask = sigset_t()
        sigemptyset(&noMask)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setsigmask(&attr, &noMask)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                              | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attr, 0)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        if let dir = options.workingDirectory {
            posix_spawn_file_actions_addchdir_np(&actions, dir)
        }

        let argv = [program] + arguments
        var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        defer { for p in cArgs { free(p) } }
        var cEnv: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for p in cEnv { free(p) } }

        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, program, &actions, &attr, &cArgs, &cEnv)
        close(outPipe[1]); close(errPipe[1])
        guard spawned == 0 else {
            close(outPipe[0]); close(errPipe[0])
            return .failure("cannot start: \(String(cString: strerror(spawned)))")
        }

        let stdout = PipeReader(fd: outPipe[0], limit: options.captureLimit)
        let stderr = PipeReader(fd: errPipe[0], limit: options.captureLimit)

        let exited = DispatchSemaphore(value: 0)
        let statusBox = StatusBox()
        let child = pid
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(child, &status, 0) < 0 && errno == EINTR {}
            statusBox.set(status)
            exited.signal()
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            kill(-pid, SIGTERM)
            if exited.wait(timeout: .now() + 1) == .timedOut {
                kill(-pid, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
            // Children that ignored SIGTERM end with the group.
            kill(-pid, SIGKILL)
        }
        // The timeout is reported only when no process of the group runs
        // any more, so nothing it started keeps writing after the result.
        let groupGone = timedOut ? waitForGroupEnd(pid, within: groupGrace) : true
        // The program has exited; a child that keeps a pipe open must not
        // hold the result or the reader threads.
        stdout.finish(within: pipeGrace)
        stderr.finish(within: pipeGrace)

        if timedOut {
            let limit = timeout.rounded() == timeout ? String(Int(timeout)) : String(format: "%.1f", timeout)
            return .failure(groupGone ? "stopped after \(limit) s"
                            : "stopped after \(limit) s; processes of group \(pid) still run")
        }
        let status = statusBox.value
        let signal = status & 0x7f
        if signal != 0 {
            return .failure("ended by signal \(signal)")
        }
        let code = (status >> 8) & 0xff
        if code != 0 {
            let first = stderr.text.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return .failure(first.isEmpty ? "exit status \(code)" : first)
        }
        if stdout.overflowed, options.overflow == .fail {
            return .failure("the output is longer than \(options.captureLimit) bytes")
        }
        let text = stdout.text
        return .success(output: options.trim ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text)
    }

    /// Waits until no process of process group `group` exists (sending
    /// SIGKILL again on each step, for a process that was starting), at most
    /// `seconds`. True when the group is gone. A process that left the group
    /// with `setsid` is not in it and is not stopped.
    static func waitForGroupEnd(_ group: pid_t, within seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            if kill(-group, 0) != 0 && errno == ESRCH { return true }
            if Date() >= deadline { return false }
            kill(-group, SIGKILL)
            usleep(20_000)
        }
    }

    /// The longest prefix of `bytes` of at most `limit` bytes that does not
    /// end inside a UTF-8 character.
    public static func utf8Prefix(_ bytes: [UInt8], limit: Int) -> [UInt8] {
        guard bytes.count > limit else { return bytes }
        var end = max(0, limit)
        // Step back over continuation bytes (10xxxxxx) to the start of the
        // character that the limit cuts.
        var back = 0
        while end > 0, back < 4, bytes[end] & 0xC0 == 0x80 {
            end -= 1
            back += 1
        }
        return Array(bytes[0..<end])
    }
}

private final class StatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32 = 0
    func set(_ s: Int32) { lock.lock(); status = s; lock.unlock() }
    var value: Int32 { lock.lock(); defer { lock.unlock() }; return status }
}

/// Reads a pipe on a background thread, keeping at most `limit` bytes. The
/// thread waits with `poll` in short steps, so `finish(within:)` can stop it
/// while another process still holds the write end; the thread then closes
/// the read end.
private final class PipeReader: @unchecked Sendable {
    private let lock = NSLock()
    private var data: [UInt8] = []
    private var dropped = false
    private var cancelled = false
    private let done = DispatchSemaphore(value: 0)
    private let limit: Int

    init(fd: Int32, limit: Int) {
        self.limit = limit
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            while true {
                lock.lock(); let stop = cancelled; lock.unlock()
                if stop { break }
                let ready = poll(&pfd, 1, 100)
                if ready < 0 && errno == EINTR { continue }
                if ready < 0 { break }
                if ready == 0 { continue }
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                lock.lock()
                let room = self.limit + 4 - data.count   // 4 extra bytes to cut at a whole character
                if room > 0 { data.append(contentsOf: buffer[0..<min(n, room)]) }
                if n > room { dropped = true }
                lock.unlock()
            }
            close(fd)
            done.signal()
        }
    }

    /// Waits for the end of the output up to `seconds`, then stops reading.
    func finish(within seconds: TimeInterval) {
        if done.wait(timeout: .now() + seconds) == .timedOut {
            lock.lock(); cancelled = true; lock.unlock()
            done.wait()
        }
    }

    var overflowed: Bool {
        lock.lock(); defer { lock.unlock() }
        return dropped || data.count > limit
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: CommandRunner.utf8Prefix(data, limit: limit), as: UTF8.self)
    }
}
