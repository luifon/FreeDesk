import Foundation

/// Runs a configured command (a program and its arguments, never a shell)
/// with a time limit, off the calling thread.
///
/// - Standard output and standard error are read at the same time, each into
///   a buffer of at most `captureLimit` bytes; reading continues past the
///   limit and drops the rest, so the program never waits on a full pipe.
/// - The result is reported when the program exits, or at `timeout`: then the
///   program gets SIGTERM, and SIGKILL one second later if it is still
///   running. A child process that keeps a pipe open does not delay the
///   result: after the program exits, the reader waits at most `pipeGrace`.
public enum CommandRunner {
    public enum Outcome: Equatable, Sendable {
        case success(output: String)
        /// The first line of the error output, the exit status, or the time
        /// limit.
        case failure(String)
    }

    public static let captureLimit = 64 * 1024
    public static let pipeGrace: TimeInterval = 1

    /// Calls `completion` once, on `queue`.
    public static func run(program: String, arguments: [String], environment: [String: String],
                           timeout: TimeInterval, queue: DispatchQueue = .main,
                           completion: @escaping @Sendable (Outcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = runSync(program: program, arguments: arguments, environment: environment, timeout: timeout)
            queue.async { completion(outcome) }
        }
    }

    /// Runs the command and waits for its outcome on the calling thread.
    public static func runSync(program: String, arguments: [String], environment: [String: String],
                               timeout: TimeInterval) -> Outcome {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = arguments
        p.environment = environment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do {
            try p.run()
        } catch {
            return .failure("cannot start: \(error.localizedDescription)")
        }
        let stdout = BoundedReader(out.fileHandleForReading)
        let stderr = BoundedReader(err.fileHandleForReading)

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                kill(p.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 1)
            }
        }
        // The program has exited; a child that keeps a pipe open must not
        // hold the result back.
        stdout.wait(upTo: pipeGrace)
        stderr.wait(upTo: pipeGrace)

        if timedOut {
            let limit = timeout.rounded() == timeout ? String(Int(timeout)) : String(format: "%.1f", timeout)
            return .failure("stopped after \(limit) s")
        }
        let outText = stdout.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.terminationReason == .uncaughtSignal {
            return .failure("ended by signal \(p.terminationStatus)")
        }
        if p.terminationStatus != 0 {
            let first = stderr.text.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return .failure(first.isEmpty ? "exit status \(p.terminationStatus)" : first)
        }
        return .success(output: outText)
    }
}

/// Reads a pipe to its end on a background thread, keeping at most
/// `CommandRunner.captureLimit` bytes.
private final class BoundedReader: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let done = DispatchSemaphore(value: 0)
    /// Kept until the reading thread ends, so the descriptor is not closed
    /// (and reused) while it reads.
    private let handle: FileHandle

    init(_ handle: FileHandle) {
        self.handle = handle
        let fd = handle.fileDescriptor
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                lock.lock()
                let room = CommandRunner.captureLimit - data.count
                if room > 0 { data.append(contentsOf: buffer[0..<min(n, room)]) }
                lock.unlock()
            }
            done.signal()
        }
    }

    func wait(upTo seconds: TimeInterval) { _ = done.wait(timeout: .now() + seconds) }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
