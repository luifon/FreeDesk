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

/// The status of every button of the widget.
///
/// A status belongs to a button by its position and its configuration: when
/// the configuration of a position changes, its status is dropped, so a
/// result is never shown on a different button. A running program keeps
/// running; its result is then not shown.
public struct QuickActionBoard: Equatable, Sendable {
    /// How long a result stays on its button and in the result line.
    public static let doneLifetime: TimeInterval = 10
    /// How long a failure stays. The tile also shows a failure that arrived
    /// while the panel was closed, until the panel opens.
    public static let failureLifetime: TimeInterval = 300

    public private(set) var actions: [QuickAction]
    private var statuses: [Int: QuickActionStatus] = [:]
    /// The position of the last result, for the result line.
    public private(set) var lastResult: Int?
    /// A failure arrived while the panel was closed and was not seen yet.
    public private(set) var unseenFailure = false

    public init(actions: [QuickAction] = []) { self.actions = actions }

    /// Takes a new configuration. Statuses of positions whose button is the
    /// same are kept.
    public mutating func configure(_ new: [QuickAction]) {
        var kept: [Int: QuickActionStatus] = [:]
        for (i, status) in statuses where i < new.count && i < actions.count && new[i] == actions[i] {
            kept[i] = status
        }
        statuses = kept
        if let last = lastResult, kept[last] == nil { lastResult = nil }
        actions = new
        if !statuses.values.contains(where: { if case .failed = $0 { return true } else { return false } }) {
            unseenFailure = false
        }
    }

    /// The status of button `index` at `now` (results older than their
    /// lifetime are `idle`).
    public func status(_ index: Int, at now: Date) -> QuickActionStatus {
        guard let s = statuses[index] else { return .idle }
        switch s {
        case .done(_, let at) where now.timeIntervalSince(at) >= Self.doneLifetime: return .idle
        case .failed(_, let at) where now.timeIntervalSince(at) >= Self.failureLifetime: return .idle
        default: return s
        }
    }

    public func isRunning(_ index: Int) -> Bool { statuses[index]?.isRunning == true }
    public var anyRunning: Bool { statuses.values.contains { $0.isRunning } }

    /// Marks button `index` as running. Returns false (and changes nothing)
    /// when it already runs or does not exist: a second click on a running
    /// program does not start it twice.
    public mutating func begin(_ index: Int, at now: Date) -> Bool {
        guard actions.indices.contains(index), !isRunning(index) else { return false }
        statuses[index] = .running(since: now)
        return true
    }

    /// Records the result of button `index`. `configured` is the button as
    /// it was when the click started; when the position now holds another
    /// button, the result is dropped. `panelOpen` tells whether the person
    /// sees the result now.
    public mutating func finish(_ index: Int, configured: QuickAction, outcome: QuickActionOutcome,
                                at now: Date, panelOpen: Bool) {
        guard actions.indices.contains(index), actions[index] == configured else { return }
        switch outcome {
        case .done(let text): statuses[index] = .done(text, at: now)
        case .failed(let text):
            statuses[index] = .failed(text, at: now)
            if !panelOpen { unseenFailure = true }
        }
        lastResult = index
    }

    /// The panel opened: every failure has been seen.
    public mutating func markSeen() { unseenFailure = false }

    /// The tile shows the unseen failure until the panel opens or the
    /// failure expires.
    public func showsUnseenFailure(at now: Date) -> Bool {
        unseenFailure && statuses.contains { i, _ in
            if case .failed = status(i, at: now) { return true } else { return false }
        }
    }

    /// The result line under the buttons: the last result that is still
    /// shown. `nil` when there is none.
    public func resultLine(at now: Date) -> (text: String, failed: Bool)? {
        guard let i = lastResult, actions.indices.contains(i) else { return nil }
        switch status(i, at: now) {
        case .done(let text, _): return ("\(actions[i].label): \(text)", false)
        case .failed(let text, _): return ("\(actions[i].label) failed: \(text)", true)
        default: return nil
        }
    }

    /// The next moment at which a shown result expires, so the app can
    /// redraw then. `nil` when no result is shown.
    public func nextExpiry(after now: Date) -> Date? {
        statuses.values.compactMap { s -> Date? in
            switch s {
            case .done(_, let at): return at.addingTimeInterval(Self.doneLifetime)
            case .failed(_, let at): return at.addingTimeInterval(Self.failureLifetime)
            default: return nil
            }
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

    /// The log line that names what a button runs.
    public static func describe(_ step: QuickActionStep) -> String {
        switch step {
        case .builtIn(let b, let workspace): return "built-in \(b.rawValue)" + (workspace.map { " \($0)" } ?? "")
        case .process(let program, let arguments, let timeout):
            return CommandText.join([program] + arguments) + " (time limit \(timeout) s)"
        case .unavailable(let why): return "nothing (\(why))"
        }
    }
}

/// The result of a click on a dictation button, from the dictation state
/// before and after the click.
public enum QuickActionDictationText {
    public static func outcome(before: DictationPhase, after: DictationPhase, notice: DictationNotice?) -> QuickActionOutcome {
        switch (before, after) {
        case (_, .recording(let language, _)) where !before.isRecording:
            return .done("recording \(language.rawValue); click again to stop")
        case (.recording, .transcribing(let language, _)):
            return .done("stopped; transcribing \(language.rawValue)")
        case (.transcribing, .transcribing):
            return .done("still transcribing; wait for the paste")
        default:
            if let notice, notice.isError { return .failed(notice.text) }
            if let notice { return .done(notice.text) }
            return .done("no change")
        }
    }
}
