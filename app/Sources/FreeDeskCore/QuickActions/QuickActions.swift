import Foundation

// The quick-actions widget (W7): the rules without side effects. The app
// runs the steps and draws the board.

/// What one quick-action button does when it is clicked, resolved from the
/// configuration.
public enum QuickActionStep: Equatable, Sendable {
    /// A built-in action. `workspace` is set only for `switch-workspace`.
    case builtIn(BuiltInQuickAction, workspace: String?)
    /// A program with its arguments and a time limit in seconds. Programs,
    /// shell command lines and shortcuts are all run this way, through
    /// `CommandRunner`.
    case process(program: String, arguments: [String], timeout: Int)
    /// The button cannot run; the text says why.
    case unavailable(String)
}

public enum QuickActionResolver {
    /// The program that runs a shell command line (`shell`).
    public static let shell = "/bin/sh"
    /// The Shortcuts command-line tool that runs a shortcut (`shortcut`).
    public static let shortcuts = "/usr/bin/shortcuts"

    /// The step of `action`. A program name is found with `CommandLocator`
    /// in `searchPath`; `~/` is expanded with `home`.
    public static func step(for action: QuickAction, searchPath: [String], home: String,
                            isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) })
    -> QuickActionStep {
        let timeout = action.timeout.map { min(max($0, QuickActionTiming.timeoutRange.lowerBound),
                                               QuickActionTiming.timeoutRange.upperBound) }
            ?? QuickActionTiming.defaultTimeout
        switch action.action {
        case .builtIn(let id):
            guard let builtIn = BuiltInQuickAction(rawValue: id) else {
                return .unavailable("unknown built-in action \"\(id)\"")
            }
            return .builtIn(builtIn, workspace: builtIn == .switchWorkspace ? action.workspace : nil)
        case .command(let argv):
            guard let first = argv.first, !first.trimmingCharacters(in: .whitespaces).isEmpty else {
                return .unavailable("no program is set")
            }
            guard let program = CommandLocator.locate(first, searchPath: searchPath, home: home,
                                                      isExecutable: isExecutable) else {
                return .unavailable("program \(first) not found")
            }
            return .process(program: program, arguments: Array(argv.dropFirst()), timeout: timeout)
        case .shell(let line):
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .unavailable("no command line is set")
            }
            return .process(program: shell, arguments: ["-c", line], timeout: timeout)
        case .shortcut(let name):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .unavailable("no shortcut name is set")
            }
            guard isExecutable(shortcuts) else { return .unavailable("\(shortcuts) not found") }
            return .process(program: shortcuts, arguments: ["run", name], timeout: timeout)
        }
    }

    /// The workspace that `switch-workspace` goes to: `target` when it is
    /// set, otherwise the workspace after `active` in the configured order
    /// (after the last one, the first). `nil` when there is nowhere to go:
    /// `target` does not exist, or there is only one workspace.
    public static func workspaceTarget(_ target: String?, active: String, workspaces: [String]) -> String? {
        if let target { return workspaces.contains(target) ? target : nil }
        guard workspaces.count > 1 else { return nil }
        guard let i = workspaces.firstIndex(of: active) else { return workspaces.first }
        return workspaces[(i + 1) % workspaces.count]
    }
}

/// The result of one click on a quick-action button.
public enum QuickActionOutcome: Equatable, Sendable {
    /// The action finished; the text is a short result ("done", the first
    /// line of a program's output, "recording pt").
    case done(String)
    case failed(String)

    public init(_ outcome: CommandRunner.Outcome) {
        switch outcome {
        case .success(let output): self = .done(QuickActionText.firstLine(output) ?? "done")
        case .failure(let message): self = .failed(message)
        }
    }
}

/// The state of one button.
public enum QuickActionStatus: Equatable, Sendable {
    case idle
    case running(since: Date)
    case done(String, at: Date)
    case failed(String, at: Date)

    public var isRunning: Bool { if case .running = self { return true } else { return false } }
}

/// One click on a button: a program or an action that has not ended yet.
public struct QuickActionRunID: Hashable, Sendable {
    public let value: Int
}

/// The status of every button of the widget.
///
/// A button is identified by its configuration (`QuickAction` value), not
/// by its position: a button that moves in Settings keeps its running state
/// and its result, and a running button cannot start a second time while
/// its first run has not ended, also after the configuration changed and
/// back. Each click gets a run id; a result is matched to its run by that
/// id. A result of a button that is no longer configured is dropped. Two
/// buttons with identical configuration share one status.
public struct QuickActionBoard: Equatable, Sendable {
    /// How long a result stays on its button and in the result line.
    public static let doneLifetime: TimeInterval = 10
    /// How long a failure stays. The tile also shows a failure that arrived
    /// while the panel was closed, until the panel opens.
    public static let failureLifetime: TimeInterval = 300

    struct Run: Equatable, Sendable {
        var action: QuickAction
        var since: Date
    }

    struct Result: Equatable, Sendable {
        var outcome: QuickActionOutcome
        var at: Date
        /// A failure that arrived while the panel was closed.
        var unseen: Bool
    }

    public private(set) var actions: [QuickAction]
    private var runs: [QuickActionRunID: Run] = [:]
    private var results: [QuickAction: Result] = [:]
    private var nextRun = 1
    /// The button of the last result, for the result line.
    private var lastResult: QuickAction?

    public init(actions: [QuickAction] = []) { self.actions = actions }

    /// Takes a new configuration. Results of buttons that are still
    /// configured stay; running programs keep running, and their result is
    /// dropped when their button is gone.
    public mutating func configure(_ new: [QuickAction]) {
        actions = new
        let present = Set(new)
        results = results.filter { present.contains($0.key) }
        if let last = lastResult, !present.contains(last) { lastResult = nil }
    }

    private func run(for action: QuickAction) -> Run? {
        runs.values.filter { $0.action == action }.min { $0.since < $1.since }
    }

    /// The status of button `index` at `now` (results older than their
    /// lifetime are `idle`).
    public func status(_ index: Int, at now: Date) -> QuickActionStatus {
        guard actions.indices.contains(index) else { return .idle }
        let action = actions[index]
        if let r = run(for: action) { return .running(since: r.since) }
        guard let result = results[action], !Self.expired(result, at: now) else { return .idle }
        switch result.outcome {
        case .done(let text): return .done(text, at: result.at)
        case .failed(let text): return .failed(text, at: result.at)
        }
    }

    private static func expired(_ r: Result, at now: Date) -> Bool {
        let life: TimeInterval
        if case .failed = r.outcome { life = failureLifetime } else { life = doneLifetime }
        return now.timeIntervalSince(r.at) >= life
    }

    public func isRunning(_ index: Int) -> Bool {
        actions.indices.contains(index) && run(for: actions[index]) != nil
    }

    /// True while a configured button runs.
    public var anyRunning: Bool {
        let present = Set(actions)
        return runs.values.contains { present.contains($0.action) }
    }

    /// Starts a run of button `index`. `nil` (and nothing changes) when the
    /// button already runs or does not exist: a second click on a running
    /// program does not start it twice.
    public mutating func begin(_ index: Int, at now: Date) -> QuickActionRunID? {
        guard actions.indices.contains(index), !isRunning(index) else { return nil }
        let id = QuickActionRunID(value: nextRun)
        nextRun += 1
        runs[id] = Run(action: actions[index], since: now)
        return id
    }

    /// Ends run `id` with its outcome. The result goes to the button with
    /// the run's configuration, wherever it is now; it is dropped when no
    /// such button is configured. An unknown or ended run changes nothing.
    /// `panelOpen` tells whether the person sees the result now.
    public mutating func finish(_ id: QuickActionRunID, outcome: QuickActionOutcome, at now: Date, panelOpen: Bool) {
        guard let run = runs.removeValue(forKey: id) else { return }
        record(run.action, outcome: outcome, at: now, panelOpen: panelOpen)
    }

    /// Records a result that belongs to no click, for example a recording
    /// that failed after it started.
    public mutating func record(_ action: QuickAction, outcome: QuickActionOutcome, at now: Date, panelOpen: Bool) {
        guard actions.contains(action) else { return }
        var unseen = false
        if case .failed = outcome { unseen = !panelOpen }
        results[action] = Result(outcome: outcome, at: now, unseen: unseen)
        lastResult = action
    }

    /// The panel opened: every failure has been seen.
    public mutating func markSeen() {
        for key in results.keys { results[key]?.unseen = false }
    }

    /// The tile shows a failure that arrived while the panel was closed,
    /// until the panel opens, the failure expires, or its button is removed.
    public func showsUnseenFailure(at now: Date) -> Bool {
        results.values.contains { $0.unseen && !Self.expired($0, at: now) }
    }

    /// The result line under the buttons: the last result that is still
    /// shown. `nil` when there is none.
    public func resultLine(at now: Date) -> (text: String, failed: Bool)? {
        guard let action = lastResult, let r = results[action], !Self.expired(r, at: now) else { return nil }
        switch r.outcome {
        case .done(let text): return ("\(action.label): \(text)", false)
        case .failed(let text): return ("\(action.label) failed: \(text)", true)
        }
    }

    /// The next moment at which a shown result expires, so the app can
    /// redraw then. `nil` when no result is shown.
    public func nextExpiry(after now: Date) -> Date? {
        results.values.map { r -> Date in
            if case .failed = r.outcome { return r.at.addingTimeInterval(Self.failureLifetime) }
            return r.at.addingTimeInterval(Self.doneLifetime)
        }.filter { $0 > now }.min()
    }
}

public enum QuickActionText {
    /// The longest result text a button shows; the rest goes to the log.
    public static let maxResultLength = 120

    /// The first line of `output` that is not empty, shortened to
    /// `maxResultLength` characters. `nil` for empty output.
    public static func firstLine(_ output: String) -> String? {
        guard let line = output.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty }) else { return nil }
        return shortened(line)
    }

    public static func shortened(_ text: String) -> String {
        text.count > maxResultLength ? String(text.prefix(maxResultLength - 1)) + "…" : text
    }

    /// A failure message of `/usr/bin/shortcuts` without its generic
    /// prefix: "Error: The operation couldn’t be completed. Couldn’t find
    /// shortcut" becomes "Couldn’t find shortcut".
    public static func shortcutsFailure(_ message: String) -> String {
        var m = message.trimmingCharacters(in: .whitespaces)
        for prefix in ["Error:", "The operation couldn’t be completed.", "The operation couldn't be completed."] {
            if m.hasPrefix(prefix) { m = String(m.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) }
        }
        return m.isEmpty ? message : m
    }

    /// The log line that names what a button runs. Arguments, shell
    /// command lines and shortcut names are not logged: they can hold
    /// private values.
    public static func describe(_ step: QuickActionStep) -> String {
        switch step {
        case .builtIn(let b, let workspace): return "built-in \(b.rawValue)" + (workspace.map { " \($0)" } ?? "")
        case .process(let program, let arguments, let timeout):
            let rest: String
            if program == QuickActionResolver.shell { rest = " -c (command line not logged)" }
            else if program == QuickActionResolver.shortcuts { rest = " run (shortcut name not logged)" }
            else { rest = arguments.isEmpty ? "" : " (\(arguments.count) argument\(arguments.count == 1 ? "" : "s") not logged)" }
            return program + rest + ", time limit \(timeout) s"
        case .unavailable(let why): return "nothing (\(why))"
        }
    }

    /// The most characters of a program's output that go to the log.
    public static let logOutputLimit = 500

    /// The log text of a program's output: at most `logOutputLimit`
    /// characters, with a note when the output was longer.
    public static func logOutput(_ output: String) -> String {
        guard output.count > logOutputLimit else { return output }
        return String(output.prefix(logOutputLimit)) + " … (first \(logOutputLimit) of \(output.count) characters)"
    }
}

/// Follows one dictation that a quick-action button started or stopped, so
/// the button shows what really happened: the recording started, the
/// recorder failed (also after it started), the transcript was pasted or
/// kept, or the stop failed. The controls widget (W8) runs the dictation;
/// this type only reads its phase and its notice after each change.
public struct QuickActionDictationWatch: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        /// The click asked for a recording; it has not started yet (the
        /// recorder starts, or macOS asks for the Microphone permission).
        case starting
        /// The recording runs.
        case recording
        /// The recording stopped; the transcription runs.
        case stopping
    }

    public let action: QuickAction
    public let language: DictationLanguage
    public private(set) var stage: Stage
    /// Notices older than this belong to an earlier dictation.
    public private(set) var since: Date
    /// The click that waits for its result; `nil` after the result.
    public private(set) var run: QuickActionRunID?

    /// A watch for a click. `before` is the dictation phase just before the
    /// click: idle means the click starts a recording, recording means it
    /// stops one. A click while a transcription runs changes nothing; its
    /// outcome comes from `busyOutcome`.
    public init?(action: QuickAction, language: DictationLanguage, before: DictationPhase, run: QuickActionRunID, at now: Date) {
        self.action = action
        self.language = language
        self.since = now
        self.run = run
        switch before {
        case .idle: stage = .starting
        case .recording: stage = .stopping
        case .transcribing: return nil
        }
    }

    public static func busyOutcome(_ phase: DictationPhase) -> QuickActionOutcome {
        .done("still transcribing \(phase.language?.rawValue ?? ""); wait for the paste")
    }

    /// One result to show, and whether the watch goes on.
    public struct Step: Equatable, Sendable {
        /// `run` set: the result ends that click; `nil`: a result without a
        /// click (a later failure).
        public var outcome: QuickActionOutcome?
        public var run: QuickActionRunID?
        public var keep: Bool
    }

    /// Reads the dictation state after a change. `notice` is the controls
    /// widget's last notice (any age). A start that shows no recording and
    /// no notice after `startLimit` failed, unless macOS still asks for the
    /// Microphone permission (`permissionPending`).
    public mutating func step(phase: DictationPhase, notice: DictationNotice?, now: Date,
                              startLimit: TimeInterval = 5, permissionPending: Bool = false) -> Step {
        let fresh = notice.flatMap { $0.at >= since ? $0 : nil }
        func end(_ o: QuickActionOutcome?) -> Step {
            let r = run
            run = nil
            return Step(outcome: o, run: r, keep: false)
        }
        func fromNotice(default d: QuickActionOutcome?) -> QuickActionOutcome? {
            guard let fresh else { return d }
            return fresh.isError ? .failed(fresh.text) : .done(fresh.text)
        }
        switch (stage, phase) {
        case (.starting, .recording(let l, _)):
            stage = .recording
            let r = run
            run = nil
            return Step(outcome: .done("recording \(l.rawValue)"), run: r, keep: true)
        case (.starting, .transcribing), (.recording, .transcribing):
            stage = .stopping
            return Step(outcome: nil, run: nil, keep: true)
        case (.starting, .idle):
            // Nothing yet (macOS may still ask for the permission), or the
            // start failed with a notice.
            if fresh != nil { return end(fromNotice(default: nil)) }
            if permissionPending { return Step(outcome: nil, run: nil, keep: true) }
            if now.timeIntervalSince(since) >= startLimit { return end(.failed("the recording did not start")) }
            return Step(outcome: nil, run: nil, keep: true)
        case (.recording, .idle):
            // The recording ended without a stop click here: a failure of
            // the recorder, or a stop that ended at once.
            return end(fromNotice(default: nil))
        case (.stopping, .idle):
            return end(fromNotice(default: .done("stopped")))
        case (.recording, .recording), (.stopping, .transcribing):
            return Step(outcome: nil, run: nil, keep: true)
        case (.stopping, .recording):
            // A new recording started (a key) before this watch saw the end.
            return end(fromNotice(default: .done("stopped")))
        }
    }

    /// A second click on the button of a running recording: the watch
    /// follows the stop.
    public mutating func stopClicked(run: QuickActionRunID, at now: Date) {
        stage = .stopping
        since = now
        self.run = run
    }
}

/// The result of a workspace switch, reported by the workspace manager
/// when the switch has ended.
public enum WorkspaceSwitchResult: Equatable, Sendable {
    /// The windows were minimized and restored. `unreachable` windows (on
    /// another Space, or of an app that does not list them) keep their goal.
    case switched(minimized: Int, restored: Int, unreachable: Int)
    /// Only the Dock changed: FreeDesk has no Accessibility permission.
    case dockOnly
    /// The workspace was already active.
    case alreadyActive
    /// The switch did not start; the text says why.
    case notStarted(String)
    /// A later switch request replaced this one while another switch ran.
    case replaced(by: String)
}

public enum QuickActionWorkspaceText {
    public static func outcome(_ r: WorkspaceSwitchResult, name: String) -> QuickActionOutcome {
        switch r {
        case .switched(_, _, let unreachable):
            return .done("switched to \(name)" + (unreachable > 0
                ? "; \(unreachable) window\(unreachable == 1 ? "" : "s") not reachable now" : ""))
        case .dockOnly:
            return .failed("only the Dock changed to \(name): FreeDesk needs Accessibility to move windows")
        case .alreadyActive: return .done("already in \(name)")
        case .notStarted(let why): return .failed(why)
        case .replaced(let other): return .failed("replaced by a switch to \(other)")
        }
    }
}

/// The environment, working directory and search path of a quick action's
/// program.
///
/// A program gets only these variables from FreeDesk's own environment:
/// `HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, `LANG`, every `LC_*`,
/// `__CF_USER_TEXT_ENCODING` and `SSH_AUTH_SOCK`; `PATH` is the search path
/// below. Other values that reach FreeDesk (from launchd or a shell that
/// started it) are not passed on. The working directory is the home folder.
public enum QuickActionEnvironment {
    public static let passed: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG",
                                             "__CF_USER_TEXT_ENCODING", "SSH_AUTH_SOCK"]

    public static func make(from env: [String: String], searchPath: [String], home: String) -> [String: String] {
        var out = env.filter { passed.contains($0.key) || $0.key.hasPrefix("LC_") }
        out["HOME"] = out["HOME"] ?? home
        out["PATH"] = searchPath.joined(separator: ":")
        return out
    }
}
