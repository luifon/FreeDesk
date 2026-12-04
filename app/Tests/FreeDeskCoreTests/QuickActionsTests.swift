import XCTest
@testable import FreeDeskCore

/// W7 quick actions: resolving a button to what runs, the workspace target,
/// the status of each button, the result line, and the configuration fields
/// `workspace` and `timeout`.
final class QuickActionsTests: XCTestCase {
    private let home = "/tmp/example-home"
    private let search = ["/tmp/example-home/.local/bin", "/usr/bin", "/bin"]
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func step(_ q: QuickAction, executables: Set<String> = ["/usr/bin/shortcuts", "/bin/sh"]) -> QuickActionStep {
        QuickActionResolver.step(for: q, searchPath: search, home: home, isExecutable: { executables.contains($0) })
    }

    private let backup = QuickAction(label: "Run backup", icon: "gearshape", action: .command(["example-backup", "--all"]))
    private let failing = QuickAction(label: "Fail", icon: "xmark", action: .shell("exit 3"))
    private let dictate = QuickAction(label: "Dictate pt", icon: "mic", action: .builtIn("dictate-pt"))

    // MARK: Resolving

    func testBuiltInResolvesToItsAction() {
        XCTAssertEqual(step(dictate), .builtIn(.dictatePt, workspace: nil))
        XCTAssertEqual(step(QuickAction(label: "F", icon: "timer", action: .builtIn("focus-start"))), .builtIn(.focusStart, workspace: nil))
        XCTAssertEqual(step(QuickAction(label: "W", icon: "rectangle", action: .builtIn("switch-workspace"), workspace: "personal")),
                       .builtIn(.switchWorkspace, workspace: "personal"))
        // A workspace on another built-in action is ignored.
        XCTAssertEqual(step(QuickAction(label: "M", icon: "mic.slash", action: .builtIn("mic-mute"), workspace: "personal")),
                       .builtIn(.micMute, workspace: nil))
        if case .unavailable(let why) = step(QuickAction(label: "X", icon: "x", action: .builtIn("teleport"))) {
            XCTAssertTrue(why.contains("teleport"))
        } else { XCTFail("an unknown built-in action must not run") }
    }

    func testProgramIsFoundOnTheSearchPathWithoutAShell() {
        XCTAssertEqual(step(backup, executables: ["/tmp/example-home/.local/bin/example-backup"]),
                       .process(program: "/tmp/example-home/.local/bin/example-backup", arguments: ["--all"],
                                timeout: QuickActionTiming.defaultTimeout))
        let tilde = QuickAction(label: "B", icon: "b", action: .command(["~/bin/tool", "a b"]), timeout: 90)
        XCTAssertEqual(step(tilde, executables: ["/tmp/example-home/bin/tool"]),
                       .process(program: "/tmp/example-home/bin/tool", arguments: ["a b"], timeout: 90))
        XCTAssertEqual(step(backup, executables: []), .unavailable("program example-backup not found"))
        XCTAssertEqual(step(QuickAction(label: "E", icon: "e", action: .command([]))), .unavailable("no program is set"))
    }

    func testShellLineRunsWithBinShDashC() {
        XCTAssertEqual(step(failing), .process(program: "/bin/sh", arguments: ["-c", "exit 3"], timeout: 30))
        XCTAssertEqual(step(QuickAction(label: "S", icon: "s", action: .shell("  "))), .unavailable("no command line is set"))
    }

    func testShortcutRunsThroughTheShortcutsTool() {
        let q = QuickAction(label: "Lights", icon: "lightbulb", action: .shortcut("Lights off"), timeout: 120)
        XCTAssertEqual(step(q), .process(program: "/usr/bin/shortcuts", arguments: ["run", "Lights off"], timeout: 120))
        XCTAssertEqual(step(q, executables: []), .unavailable("/usr/bin/shortcuts not found"))
    }

    func testTimeoutIsKeptInsideItsRange() {
        let long = QuickAction(label: "L", icon: "l", action: .shell("sleep 1"), timeout: 100_000)
        XCTAssertEqual(step(long), .process(program: "/bin/sh", arguments: ["-c", "sleep 1"], timeout: 600))
        let zero = QuickAction(label: "Z", icon: "z", action: .shell("true"), timeout: 0)
        XCTAssertEqual(step(zero), .process(program: "/bin/sh", arguments: ["-c", "true"], timeout: 1))
    }

    // MARK: Workspace target

    func testWorkspaceTarget() {
        let ids = ["work", "personal", "study"]
        XCTAssertEqual(QuickActionResolver.workspaceTarget(nil, active: "work", workspaces: ids), "personal")
        XCTAssertEqual(QuickActionResolver.workspaceTarget(nil, active: "study", workspaces: ids), "work")
        XCTAssertEqual(QuickActionResolver.workspaceTarget(nil, active: "gone", workspaces: ids), "work")
        XCTAssertNil(QuickActionResolver.workspaceTarget(nil, active: "work", workspaces: ["work"]))
        XCTAssertEqual(QuickActionResolver.workspaceTarget("study", active: "work", workspaces: ids), "study")
        XCTAssertEqual(QuickActionResolver.workspaceTarget("work", active: "work", workspaces: ids), "work")
        XCTAssertNil(QuickActionResolver.workspaceTarget("missing", active: "work", workspaces: ids))
    }

    // MARK: Outcomes and text

    func testOutcomeFromCommandRunner() {
        XCTAssertEqual(QuickActionOutcome(.success(output: "\n  backup: 12 files\nsecond line\n")), .done("backup: 12 files"))
        XCTAssertEqual(QuickActionOutcome(.success(output: "")), .done("done"))
        XCTAssertEqual(QuickActionOutcome(.failure("exit status 3")), .failed("exit status 3"))
        let long = String(repeating: "x", count: 500)
        guard case .done(let text) = QuickActionOutcome(.success(output: long)) else { return XCTFail() }
        XCTAssertEqual(text.count, QuickActionText.maxResultLength)
        XCTAssertTrue(text.hasSuffix("…"))
    }

    func testShortcutsFailureLosesItsGenericPrefix() {
        XCTAssertEqual(QuickActionText.shortcutsFailure("Error: The operation couldn’t be completed. Couldn’t find shortcut"),
                       "Couldn’t find shortcut")
        XCTAssertEqual(QuickActionText.shortcutsFailure("exit status 1"), "exit status 1")
        XCTAssertEqual(QuickActionText.shortcutsFailure("Error:"), "Error:")
    }

    func testRealCommandsThroughCommandRunner() {
        let ok = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "echo first; echo second"],
                                       environment: [:], timeout: 5)
        XCTAssertEqual(QuickActionOutcome(ok), .done("first"))
        let bad = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "echo broken >&2; exit 3"],
                                        environment: [:], timeout: 5)
        XCTAssertEqual(QuickActionOutcome(bad), .failed("broken"))
        let slow = CommandRunner.runSync(program: "/bin/sh", arguments: ["-c", "sleep 5"], environment: [:], timeout: 1)
        XCTAssertEqual(QuickActionOutcome(slow), .failed("stopped after 1 s"))
    }

    // MARK: Board

    func testOneRunAtATimePerButton() {
        var board = QuickActionBoard(actions: [backup, failing])
        XCTAssertTrue(board.begin(0, at: t0))
        XCTAssertFalse(board.begin(0, at: t0.addingTimeInterval(1)), "a running program must not start twice")
        XCTAssertTrue(board.begin(1, at: t0), "another button runs at the same time")
        XCTAssertFalse(board.begin(5, at: t0))
        XCTAssertTrue(board.anyRunning)
        XCTAssertEqual(board.status(0, at: t0), .running(since: t0))
        board.finish(0, configured: backup, outcome: .done("ok"), at: t0.addingTimeInterval(2), panelOpen: true)
        XCTAssertTrue(board.begin(0, at: t0.addingTimeInterval(3)), "it runs again after it finished")
    }

    func testResultsExpire() {
        var board = QuickActionBoard(actions: [backup, failing])
        _ = board.begin(0, at: t0)
        board.finish(0, configured: backup, outcome: .done("12 files"), at: t0, panelOpen: true)
        XCTAssertEqual(board.status(0, at: t0.addingTimeInterval(5)), .done("12 files", at: t0))
        XCTAssertEqual(board.resultLine(at: t0.addingTimeInterval(5))?.text, "Run backup: 12 files")
        XCTAssertEqual(board.nextExpiry(after: t0), t0.addingTimeInterval(QuickActionBoard.doneLifetime))
        XCTAssertEqual(board.status(0, at: t0.addingTimeInterval(QuickActionBoard.doneLifetime)), .idle)
        XCTAssertNil(board.resultLine(at: t0.addingTimeInterval(QuickActionBoard.doneLifetime)))

        _ = board.begin(1, at: t0)
        board.finish(1, configured: failing, outcome: .failed("exit status 3"), at: t0, panelOpen: true)
        let line = board.resultLine(at: t0.addingTimeInterval(60))
        XCTAssertEqual(line?.text, "Fail failed: exit status 3")
        XCTAssertEqual(line?.failed, true)
        XCTAssertEqual(board.status(1, at: t0.addingTimeInterval(QuickActionBoard.failureLifetime)), .idle)
        XCTAssertNil(board.nextExpiry(after: t0.addingTimeInterval(QuickActionBoard.failureLifetime)))
    }

    func testFailureWhilePanelClosedMarksTheTileUntilSeen() {
        var board = QuickActionBoard(actions: [backup, failing])
        _ = board.begin(1, at: t0)
        board.finish(1, configured: failing, outcome: .failed("exit status 3"), at: t0, panelOpen: false)
        XCTAssertTrue(board.showsUnseenFailure(at: t0.addingTimeInterval(1)))
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(QuickActionBoard.failureLifetime)),
                       "an expired failure no longer marks the tile")
        board.markSeen()
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(1)))

        // A failure shown in the open panel does not mark the tile.
        _ = board.begin(1, at: t0)
        board.finish(1, configured: failing, outcome: .failed("again"), at: t0, panelOpen: true)
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(1)))
        // A result is not a failure.
        _ = board.begin(0, at: t0)
        board.finish(0, configured: backup, outcome: .done("ok"), at: t0, panelOpen: false)
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(1)))
    }

    func testConfigurationChangeKeepsOnlyUnchangedButtons() {
        var board = QuickActionBoard(actions: [backup, failing])
        _ = board.begin(0, at: t0)
        _ = board.begin(1, at: t0)
        board.finish(1, configured: failing, outcome: .failed("exit status 3"), at: t0, panelOpen: false)

        // Button 0 is replaced; button 1 stays the same.
        board.configure([dictate, failing])
        XCTAssertEqual(board.status(0, at: t0), .idle)
        XCTAssertEqual(board.status(1, at: t0), .failed("exit status 3", at: t0))
        XCTAssertTrue(board.showsUnseenFailure(at: t0))

        // The old program finishes: its result belongs to a button that is
        // gone and is dropped.
        board.finish(0, configured: backup, outcome: .done("late"), at: t0, panelOpen: true)
        XCTAssertEqual(board.status(0, at: t0), .idle)
        XCTAssertEqual(board.resultLine(at: t0)?.text, "Fail failed: exit status 3")

        // Removing the failed button removes its line and the tile mark.
        board.configure([dictate])
        XCTAssertNil(board.resultLine(at: t0))
        XCTAssertFalse(board.showsUnseenFailure(at: t0))
        XCTAssertFalse(board.begin(1, at: t0))
    }

    // MARK: Configuration

    private func read(_ text: String) -> (FreeDeskConfig?, [String]) {
        let result = DocumentLoader.load(FreeDeskConfig.self, text: text)
        return (result.document, result.issues.map { "\($0.path.description): \($0.message)" })
    }

    private let workspaces = """
    "workspaces": [
      { "id": "work", "name": "Work", "shortcut": "cmd+opt+1", "apps": [], "widgets": ["actions"] },
      { "id": "personal", "name": "Personal", "shortcut": "cmd+opt+2", "apps": [], "widgets": [] }
    ]
    """

    func testWorkspaceAndTimeoutRoundTrip() {
        let (c, issues) = read("""
        { "schemaVersion": 2, \(workspaces), "quickActions": [
          { "label": "To Personal", "icon": "rectangle.2.swap", "builtIn": "switch-workspace", "workspace": "personal" },
          { "label": "Next", "icon": "arrow.right", "builtIn": "switch-workspace" },
          { "label": "Backup", "icon": "gearshape", "command": ["example-backup"], "timeout": 120 },
          { "label": "Lights", "icon": "lightbulb", "shortcut": "Lights off" }
        ] }
        """)
        XCTAssertEqual(issues, [])
        guard let c else { return XCTFail("no configuration") }
        XCTAssertEqual(c.quickActions[0].workspace, "personal")
        XCTAssertNil(c.quickActions[1].workspace)
        XCTAssertEqual(c.quickActions[2].timeout, 120)
        XCTAssertNil(c.quickActions[3].timeout)
        let (again, _) = read(c.fileText())
        XCTAssertEqual(again?.quickActions, c.quickActions)
    }

    func testWorkspaceAndTimeoutAreValidated() {
        let (_, issues) = read("""
        { "schemaVersion": 2, \(workspaces), "quickActions": [
          { "label": "A", "icon": "a", "builtIn": "switch-workspace", "workspace": "nowhere" },
          { "label": "B", "icon": "b", "builtIn": "mic-mute", "workspace": "work" },
          { "label": "C", "icon": "c", "builtIn": "focus-start", "timeout": 10 },
          { "label": "D", "icon": "d", "shell": "true", "timeout": 0 },
          { "label": "E", "icon": "e", "shell": "true", "timeout": 601 }
        ] }
        """)
        XCTAssertTrue(issues.contains { $0.hasPrefix("quickActions[0].workspace: no workspace has the id \"nowhere\"") }, "\(issues)")
        XCTAssertTrue(issues.contains { $0.hasPrefix("quickActions[1].workspace: only the built-in action") }, "\(issues)")
        XCTAssertTrue(issues.contains { $0.hasPrefix("quickActions[2].timeout: a built-in action has no time limit") }, "\(issues)")
        XCTAssertTrue(issues.contains("quickActions[3].timeout: must be from 1 to 600 seconds"), "\(issues)")
        XCTAssertTrue(issues.contains("quickActions[4].timeout: must be from 1 to 600 seconds"), "\(issues)")
    }

    func testDefaultConfigurationHasOnlyDictationAndFocusButtons() {
        XCTAssertEqual(FreeDeskConfig.defaults.quickActions.map(\.action),
                       [.builtIn("dictate-pt"), .builtIn("dictate-en"), .builtIn("focus-start")])
    }
}

/// W7: the result text of a dictation button.
final class QuickActionDictationTextTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_800_000_000)

    func testStartStopAndBusy() {
        XCTAssertEqual(QuickActionDictationText.outcome(before: .idle, after: .recording(.pt, since: t), notice: nil),
                       .done("recording pt; click again to stop"))
        XCTAssertEqual(QuickActionDictationText.outcome(before: .recording(.en, since: t), after: .transcribing(.en, since: t), notice: nil),
                       .done("stopped; transcribing en"))
        XCTAssertEqual(QuickActionDictationText.outcome(before: .transcribing(.pt, since: t), after: .transcribing(.pt, since: t), notice: nil),
                       .done("still transcribing; wait for the paste"))
    }

    func testFailureNoticeIsAFailure() {
        let n = DictationNotice(text: "Recording did not start: exit status 1", isError: true, at: t)
        XCTAssertEqual(QuickActionDictationText.outcome(before: .idle, after: .idle, notice: n),
                       .failed("Recording did not start: exit status 1"))
        let ok = DictationNotice(text: "Pasted 12 characters (pt)", isError: false, at: t)
        XCTAssertEqual(QuickActionDictationText.outcome(before: .idle, after: .idle, notice: ok), .done("Pasted 12 characters (pt)"))
        XCTAssertEqual(QuickActionDictationText.outcome(before: .idle, after: .idle, notice: nil), .done("no change"))
    }
}
