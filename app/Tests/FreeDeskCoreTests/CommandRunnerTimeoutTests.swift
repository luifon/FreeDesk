import XCTest
@testable import FreeDeskCore

/// The time limit of `CommandRunner` ends the whole process group before
/// it reports, and the working directory option (W7 review).
final class CommandRunnerTimeoutTests: XCTestCase {
    private let env = ["PATH": "/usr/bin:/bin"]

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-runner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    /// A shell starts a child, which starts a grandchild that writes a file
    /// every 0.1 s. At the time limit the result comes only after both are
    /// gone, and the file does not grow after the result.
    func testTimeoutEndsChildAndGrandchildBeforeTheResult() throws {
        let dir = try scratch()
        let pids = dir.appendingPathComponent("pids").path
        let ticks = dir.appendingPathComponent("ticks").path
        // The child ignores SIGTERM, so the group needs the SIGKILL step.
        let script = """
        sh -c 'trap "" TERM; sh -c "while true; do echo x >> \(ticks); sleep 0.1; done" & echo $! >> \(pids); echo $$ >> \(pids); wait' &
        wait
        """
        let started = Date()
        let outcome = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", script], environment: env, timeout: 1)
        XCTAssertEqual(outcome, .failure("stopped after 1 s"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 1 + 1 + 2 + CommandRunner.groupGrace + 1)

        let recorded = try String(contentsOfFile: pids, encoding: .utf8)
            .split(separator: "\n").compactMap { pid_t($0) }
        XCTAssertEqual(recorded.count, 2, "child and grandchild pids")
        for p in recorded { XCTAssertFalse(alive(p), "process \(p) still runs after the result") }

        let size = (try? FileManager.default.attributesOfItem(atPath: ticks)[.size] as? Int) ?? 0
        usleep(400_000)
        let later = (try? FileManager.default.attributesOfItem(atPath: ticks)[.size] as? Int) ?? 0
        XCTAssertEqual(size, later, "nothing writes after the timeout result")
    }

    func testGroupWaitReportsAGroupThatIsGone() {
        // A process group id that does not exist.
        XCTAssertTrue(CommandRunner.waitForGroupEnd(99_999, within: 0.1))
    }

    func testWorkingDirectory() throws {
        let dir = try scratch()
        let outcome = CommandRunner.runSync(program: "/bin/pwd", arguments: ["-P"], environment: env, timeout: 5,
                                            options: .init(workingDirectory: dir.path))
        guard case .success(let out) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(out, realpath(dir.path, nil).map { p in defer { free(p) }; return String(cString: p) })
    }

    /// After a normal exit the group is left alone: a background process
    /// that the program started on purpose keeps running.
    func testNormalExitKeepsABackgroundProcess() throws {
        let dir = try scratch()
        let pidFile = dir.appendingPathComponent("bg").path
        let outcome = CommandRunner.runSync(program: "/bin/sh",
                                            arguments: ["-c", "sleep 30 </dev/null >/dev/null 2>&1 & echo $! > \(pidFile)"],
                                            environment: env, timeout: 5)
        XCTAssertEqual(outcome, .success(output: ""))
        let pid = try XCTUnwrap(pid_t(try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertTrue(alive(pid))
        kill(pid, SIGKILL)
    }
}
