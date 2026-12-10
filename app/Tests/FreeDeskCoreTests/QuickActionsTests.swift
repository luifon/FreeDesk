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

    func testOneRunAtATimePerButton() throws {
        var board = QuickActionBoard(actions: [backup, failing])
        let r1 = try XCTUnwrap(board.begin(0, at: t0))
        XCTAssertNil(board.begin(0, at: t0.addingTimeInterval(1)), "a running program must not start twice")
        XCTAssertNotNil(board.begin(1, at: t0), "another button runs at the same time")
        XCTAssertNil(board.begin(5, at: t0))
        XCTAssertTrue(board.anyRunning)
        XCTAssertEqual(board.status(0, at: t0), .running(since: t0))
        board.finish(r1, outcome: .done("ok"), at: t0.addingTimeInterval(2), panelOpen: true)
        XCTAssertNotNil(board.begin(0, at: t0.addingTimeInterval(3)), "it runs again after it finished")
    }

    func testResultsExpire() throws {
        var board = QuickActionBoard(actions: [backup, failing])
        board.finish(try XCTUnwrap(board.begin(0, at: t0)), outcome: .done("12 files"), at: t0, panelOpen: true)
        XCTAssertEqual(board.status(0, at: t0.addingTimeInterval(5)), .done("12 files", at: t0))
        XCTAssertEqual(board.resultLine(at: t0.addingTimeInterval(5))?.text, "Run backup: 12 files")
        XCTAssertEqual(board.nextExpiry(after: t0), t0.addingTimeInterval(QuickActionBoard.doneLifetime))
        XCTAssertEqual(board.status(0, at: t0.addingTimeInterval(QuickActionBoard.doneLifetime)), .idle)
        XCTAssertNil(board.resultLine(at: t0.addingTimeInterval(QuickActionBoard.doneLifetime)))

        board.finish(try XCTUnwrap(board.begin(1, at: t0)), outcome: .failed("exit status 3"), at: t0, panelOpen: true)
        let line = board.resultLine(at: t0.addingTimeInterval(60))
        XCTAssertEqual(line?.text, "Fail failed: exit status 3")
        XCTAssertEqual(line?.failed, true)
        XCTAssertEqual(board.status(1, at: t0.addingTimeInterval(QuickActionBoard.failureLifetime)), .idle)
        XCTAssertNil(board.nextExpiry(after: t0.addingTimeInterval(QuickActionBoard.failureLifetime)))
    }

    func testFailureWhilePanelClosedMarksTheTileUntilSeen() throws {
        var board = QuickActionBoard(actions: [backup, failing])
        board.finish(try XCTUnwrap(board.begin(1, at: t0)), outcome: .failed("exit status 3"), at: t0, panelOpen: false)
        XCTAssertTrue(board.showsUnseenFailure(at: t0.addingTimeInterval(1)))
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(QuickActionBoard.failureLifetime)),
                       "an expired failure no longer marks the tile")
        board.markSeen()
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(1)))

        // A failure shown in the open panel does not mark the tile.
        board.finish(try XCTUnwrap(board.begin(1, at: t0)), outcome: .failed("again"), at: t0, panelOpen: true)
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(1)))
        // A result is not a failure.
        board.finish(try XCTUnwrap(board.begin(0, at: t0)), outcome: .done("ok"), at: t0, panelOpen: false)
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(1)))
    }

    /// Review finding: one failure was seen in the open panel, a later
    /// unseen failure of another button marks the tile; removing that
    /// button clears the mark although the seen failure is still shown.
    func testUnseenMarkBelongsToItsFailure() throws {
        let other = QuickAction(label: "Other", icon: "x", action: .shell("exit 4"))
        var board = QuickActionBoard(actions: [failing, other])
        board.finish(try XCTUnwrap(board.begin(0, at: t0)), outcome: .failed("seen"), at: t0, panelOpen: true)
        board.finish(try XCTUnwrap(board.begin(1, at: t0)), outcome: .failed("unseen"), at: t0, panelOpen: false)
        XCTAssertTrue(board.showsUnseenFailure(at: t0))
        board.configure([failing])
        XCTAssertFalse(board.showsUnseenFailure(at: t0))
        XCTAssertEqual(board.status(0, at: t0), .failed("seen", at: t0))
    }

    /// Review finding: a running button moved away and back in Settings
    /// keeps its run; it cannot start a second time, and the first result
    /// ends only its own run.
    func testMoveAwayAndBackKeepsTheRun() throws {
        var board = QuickActionBoard(actions: [backup, failing])
        let first = try XCTUnwrap(board.begin(0, at: t0))
        board.configure([failing, backup])
        XCTAssertEqual(board.status(1, at: t0), .running(since: t0), "the run follows its button")
        XCTAssertNil(board.begin(1, at: t0))
        board.configure([backup, failing])
        XCTAssertNil(board.begin(0, at: t0), "no second run after moving back")
        board.finish(first, outcome: .done("finished"), at: t0.addingTimeInterval(1), panelOpen: true)
        XCTAssertEqual(board.status(0, at: t0.addingTimeInterval(1)), .done("finished", at: t0.addingTimeInterval(1)))
        // An ended run id changes nothing.
        board.finish(first, outcome: .failed("late"), at: t0.addingTimeInterval(2), panelOpen: false)
        XCTAssertFalse(board.showsUnseenFailure(at: t0.addingTimeInterval(2)))
    }

    func testResultOfARemovedButtonIsDropped() throws {
        var board = QuickActionBoard(actions: [backup, failing])
        let run = try XCTUnwrap(board.begin(0, at: t0))
        board.configure([failing])
        XCTAssertFalse(board.anyRunning, "a removed button's run does not mark the tile")
        board.finish(run, outcome: .failed("late"), at: t0, panelOpen: false)
        XCTAssertNil(board.resultLine(at: t0))
        XCTAssertFalse(board.showsUnseenFailure(at: t0))
        board.configure([failing, backup])
        XCTAssertEqual(board.status(1, at: t0), .idle)
    }

    func testRecordWithoutARun() {
        var board = QuickActionBoard(actions: [dictate])
        board.record(dictate, outcome: .failed("Recording stopped: exit status 1"), at: t0, panelOpen: false)
        XCTAssertEqual(board.status(0, at: t0), .failed("Recording stopped: exit status 1", at: t0))
        XCTAssertTrue(board.showsUnseenFailure(at: t0))
        board.record(backup, outcome: .done("x"), at: t0, panelOpen: true)
        XCTAssertEqual(board.resultLine(at: t0)?.text, "Dictate pt failed: Recording stopped: exit status 1",
                       "a result of a button that is not configured is dropped")
    }

    // MARK: Environment, paths, logging

    func testEnvironmentPassesOnlyTheListedVariables() {
        let env = QuickActionEnvironment.make(from: ["HOME": "/tmp/example-home", "USER": "example", "LANG": "en_US.UTF-8",
                                                     "LC_CTYPE": "UTF-8", "SSH_AUTH_SOCK": "/tmp/agent",
                                                     "API_TOKEN": "secret", "DYLD_INSERT_LIBRARIES": "/x", "PATH": "/odd"],
                                              searchPath: ["/usr/bin", "/bin"], home: "/tmp/example-home")
        XCTAssertEqual(Set(env.keys), ["HOME", "USER", "LANG", "LC_CTYPE", "SSH_AUTH_SOCK", "PATH"])
        XCTAssertEqual(env["PATH"], "/usr/bin:/bin")
        XCTAssertEqual(QuickActionEnvironment.make(from: [:], searchPath: [], home: "/tmp/h")["HOME"], "/tmp/h")
    }

    func testRelativePathsAndSearchPath() {
        let search = CommandLocator.searchPath(environmentPath: "bin:/usr/bin::./tools", home: home)
        XCTAssertFalse(search.contains { !$0.hasPrefix("/") }, "\(search)")
        let exe: Set<String> = ["/tmp/example-home/bin/backup.sh", "/usr/bin/tool"]
        XCTAssertEqual(CommandLocator.locate("bin/backup.sh", searchPath: search, home: home, isExecutable: exe.contains),
                       "/tmp/example-home/bin/backup.sh", "a relative path is taken from the home folder")
        XCTAssertNil(CommandLocator.locate("./tool", searchPath: search, home: home, isExecutable: exe.contains))
        XCTAssertNil(CommandLocator.locate("tool", searchPath: ["relative"], home: home, isExecutable: { _ in true }))
    }

    func testLogLinesHoldNoArguments() {
        XCTAssertEqual(QuickActionText.describe(.process(program: "/usr/bin/curl", arguments: ["-H", "token: x"], timeout: 30)),
                       "/usr/bin/curl (2 arguments not logged), time limit 30 s")
        XCTAssertEqual(QuickActionText.describe(.process(program: "/bin/sh", arguments: ["-c", "echo secret"], timeout: 5)),
                       "/bin/sh -c (command line not logged), time limit 5 s")
        XCTAssertEqual(QuickActionText.describe(.process(program: "/usr/bin/shortcuts", arguments: ["run", "Name"], timeout: 30)),
                       "/usr/bin/shortcuts run (shortcut name not logged), time limit 30 s")
        XCTAssertEqual(QuickActionText.logOutput("short"), "short")
        let long = String(repeating: "y", count: 700)
        XCTAssertEqual(QuickActionText.logOutput(long), String(repeating: "y", count: 500) + " … (first 500 of 700 characters)")
    }

    // MARK: Workspace result

    func testWorkspaceResultTexts() {
        XCTAssertEqual(QuickActionWorkspaceText.outcome(.switched(minimized: 3, restored: 2, unreachable: 0), name: "Personal"),
                       .done("switched to Personal"))
        XCTAssertEqual(QuickActionWorkspaceText.outcome(.switched(minimized: 3, restored: 2, unreachable: 1), name: "Personal"),
                       .done("switched to Personal; 1 window not reachable now"))
        XCTAssertEqual(QuickActionWorkspaceText.outcome(.dockOnly, name: "Personal"),
                       .failed("only the Dock changed to Personal: FreeDesk needs Accessibility to move windows"))
        XCTAssertEqual(QuickActionWorkspaceText.outcome(.notStarted("windows.json could not be written"), name: "Personal"),
                       .failed("windows.json could not be written"))
        XCTAssertEqual(QuickActionWorkspaceText.outcome(.replaced(by: "Work"), name: "Personal"),
                       .failed("replaced by a switch to Work"))
        XCTAssertEqual(QuickActionWorkspaceText.outcome(.alreadyActive, name: "Work"), .done("already in Work"))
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

    /// A new install has no dictation command, so its buttons are the
    /// built-in actions that work without setup.
    func testDefaultConfigurationHasOnlyButtonsThatWorkWithoutSetup() {
        XCTAssertEqual(FreeDeskConfig.defaults.quickActions.map(\.action),
                       [.builtIn("focus-start"), .builtIn("mic-mute"), .builtIn("switch-workspace"), .builtIn("dock-settings")])
    }
}

/// W7 review: a dictation started or stopped by a button follows the
/// controls widget until its real end.
final class QuickActionDictationWatchTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_800_000_000)
    private let button = QuickAction(label: "Dictate pt", icon: "mic", action: .builtIn("dictate-pt"))
    private let run = QuickActionRunID(value: 7)
    private func notice(_ text: String, error: Bool, at s: TimeInterval) -> DictationNotice {
        DictationNotice(text: text, isError: error, at: t.addingTimeInterval(s))
    }

    func testStartThenRecorderFailsLater() throws {
        var w = try XCTUnwrap(QuickActionDictationWatch(action: button, language: .pt, before: .idle, run: run, at: t))
        // Nothing yet: the button keeps running.
        XCTAssertEqual(w.step(phase: .idle, notice: nil, now: t), .init(outcome: nil, run: nil, keep: true))
        let started = w.step(phase: .recording(.pt, since: t), notice: nil, now: t.addingTimeInterval(0.2))
        XCTAssertEqual(started, .init(outcome: .done("recording pt"), run: run, keep: true))
        // The recorder exits with an error: a result without a click.
        let failed = w.step(phase: .idle, notice: notice("Recording stopped: exit status 1", error: true, at: 3), now: t.addingTimeInterval(3))
        XCTAssertEqual(failed, .init(outcome: .failed("Recording stopped: exit status 1"), run: nil, keep: false))
    }

    func testStartFailsAtOnceOrNeverStarts() throws {
        var w = try XCTUnwrap(QuickActionDictationWatch(action: button, language: .pt, before: .idle, run: run, at: t))
        let old = notice("Pasted 4 characters (pt)", error: false, at: -60)
        XCTAssertEqual(w.step(phase: .idle, notice: old, now: t.addingTimeInterval(1)).outcome, nil, "an older notice is ignored")
        XCTAssertEqual(w.step(phase: .idle, notice: nil, now: t.addingTimeInterval(6), permissionPending: true).outcome, nil,
                       "waits while macOS asks for the permission")
        XCTAssertEqual(w.step(phase: .idle, notice: nil, now: t.addingTimeInterval(6)),
                       .init(outcome: .failed("the recording did not start"), run: run, keep: false))

        var w2 = try XCTUnwrap(QuickActionDictationWatch(action: button, language: .pt, before: .idle, run: run, at: t))
        XCTAssertEqual(w2.step(phase: .idle, notice: notice("Recording did not start: exit status 2", error: true, at: 0.5),
                               now: t.addingTimeInterval(0.5)),
                       .init(outcome: .failed("Recording did not start: exit status 2"), run: run, keep: false))
    }

    func testStopEndsWithThePasteOrTheKeptText() throws {
        var w = try XCTUnwrap(QuickActionDictationWatch(action: button, language: .pt, before: .idle, run: run, at: t))
        _ = w.step(phase: .recording(.pt, since: t), notice: nil, now: t)
        let stop = QuickActionRunID(value: 8)
        w.stopClicked(run: stop, at: t.addingTimeInterval(5))
        XCTAssertEqual(w.step(phase: .transcribing(.pt, since: t), notice: nil, now: t.addingTimeInterval(5)).outcome, nil)
        let kept = notice("Not pasted: the focus moved from Notes to Mail", error: true, at: 8)
        XCTAssertEqual(w.step(phase: .idle, notice: kept, now: t.addingTimeInterval(8)),
                       .init(outcome: .failed("Not pasted: the focus moved from Notes to Mail"), run: stop, keep: false))

        var w2 = try XCTUnwrap(QuickActionDictationWatch(action: button, language: .pt, before: .recording(.pt, since: t), run: run, at: t))
        XCTAssertEqual(w2.step(phase: .idle, notice: notice("Pasted 12 characters (pt)", error: false, at: 2), now: t.addingTimeInterval(2)),
                       .init(outcome: .done("Pasted 12 characters (pt)"), run: run, keep: false))
    }

    func testClickWhileTranscribing() {
        XCTAssertNil(QuickActionDictationWatch(action: button, language: .pt, before: .transcribing(.en, since: t), run: run, at: t))
        XCTAssertEqual(QuickActionDictationWatch.busyOutcome(.transcribing(.en, since: t)),
                       .done("still transcribing en; wait for the paste"))
    }
}

/// W7 review: the transcript goes only to the app that had focus at the
/// press.
final class DictationPasteTargetTests: XCTestCase {
    private let notes = DictationPasteTarget(pid: 100, name: "Notes")
    private let mail = DictationPasteTarget(pid: 200, name: "Mail")
    private let own = DictationPasteTarget(pid: 300, name: "FreeDesk")

    func testPasteOnlyIntoTheTarget() {
        XCTAssertEqual(DictationDelivery.decide(secureInput: .off, accessibility: true, target: notes, front: notes, ownPid: 300), .paste)
        XCTAssertEqual(DictationDelivery.decide(secureInput: .off, accessibility: true, target: notes, front: own, ownPid: 300),
                       .activateThenPaste(notes), "FreeDesk's panel had focus: bring the target back first")
        XCTAssertEqual(DictationDelivery.decide(secureInput: .off, accessibility: true, target: notes, front: mail, ownPid: 300),
                       .keep(reason: "the focus moved from Notes to Mail"))
        XCTAssertEqual(DictationDelivery.decide(secureInput: .off, accessibility: true, target: nil, front: mail, ownPid: 300), .paste)
        XCTAssertEqual(DictationDelivery.decide(secureInput: .off, accessibility: false, target: notes, front: notes, ownPid: 300),
                       .keep(reason: "FreeDesk needs Accessibility to paste"))
    }
}
