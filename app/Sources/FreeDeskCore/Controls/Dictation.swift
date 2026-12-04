import Foundation

/// The two dictation languages. The key that starts a recording sets the
/// language (`dictation.pt`, `dictation.en`); the value is the language code
/// that FreeDesk passes to `<command> stop <lang>`.
public enum DictationLanguage: String, CaseIterable, Sendable, Codable {
    case pt, en

    public var name: String {
        switch self {
        case .pt: return "Portuguese"
        case .en: return "English"
        }
    }
}

/// What the dictation does now. The notch (P6) and the controls widget draw
/// this value.
public enum DictationPhase: Equatable, Sendable {
    case idle
    /// `<command> start` was run (or is running); the microphone records.
    case recording(DictationLanguage, since: Date)
    /// `<command> stop <lang>` runs: the recorder stops and the audio is
    /// transcribed. Key presses are ignored until it ends.
    case transcribing(DictationLanguage, since: Date)

    public var language: DictationLanguage? {
        switch self {
        case .idle: return nil
        case .recording(let l, _), .transcribing(let l, _): return l
        }
    }

    public var isRecording: Bool { if case .recording = self { return true } else { return false } }
    public var isTranscribing: Bool { if case .transcribing = self { return true } else { return false } }
}

/// A short message about the last dictation (shown in the controls panel and
/// the tile's tool tip).
public struct DictationNotice: Equatable, Sendable {
    public var text: String
    public var isError: Bool
    public var at: Date

    public init(text: String, isError: Bool, at: Date) {
        self.text = text
        self.isError = isError
        self.at = at
    }

    /// How long a notice stays visible.
    public static let lifetime: TimeInterval = 10
}

/// The dictation rules of the earlier Hammerspoon setup, as a state machine
/// without side effects:
///
/// - A dictation key (or a pt / en button) starts a recording when none
///   runs. That key sets the language.
/// - Either key stops the recording; the language stays the one that
///   started it.
/// - While the recorder stops and the audio is transcribed, key presses are
///   ignored (a new `start` would delete the audio file that `stop` still
///   reads).
/// - A stop pressed while `<command> start` still runs is kept and sent
///   when `start` has ended, so the recorder's process id exists when `stop`
///   looks for it.
/// - The command is read once per recording, at its start: a change in
///   Settings during a recording does not change which program stops it.
/// - A dictation key does not start a recording while macOS Secure Input is
///   on (a password field has focus); the pt / en buttons still do. The
///   caller also checks Secure Input before pasting (`DictationDelivery`).
/// - The command's standard output is the text to paste. Empty output means
///   that no speech was found.
///
/// The caller runs the effects (`DictationEffect`) and reports their results
/// back with `startFinished` and `stopFinished`.
public struct DictationMachine: Equatable, Sendable {
    public private(set) var phase: DictationPhase = .idle
    public private(set) var notice: DictationNotice?
    /// Counts recordings, so a late result of an earlier run is ignored.
    public private(set) var run = 0
    /// The command of the current recording.
    public private(set) var command: [String] = []
    /// `<command> start` of the current recording still runs.
    public private(set) var startRunning = false
    /// A stop waits for `start` to end.
    public private(set) var stopPending = false
    /// The last transcript that was not pasted (Secure Input, no
    /// Accessibility); the panel offers to copy it.
    public private(set) var unpasted: String?

    public init() {}

    /// What pressed: a dictation key, or a button (panel, quick action).
    public enum Trigger: Sendable { case key, button }

    /// A dictation key or button for `language` was pressed. `command` is
    /// the configured `dictation.command`. `secureInput` is the Secure Input
    /// state now, with the name of the app that holds it.
    public mutating func press(_ language: DictationLanguage, trigger: Trigger, command: [String],
                               secureInput: SecureInputState = .off, now: Date) -> DictationEffect {
        switch phase {
        case .idle:
            guard let argv = DictationCommand.start(command) else {
                notice = DictationNotice(text: "Dictation is off: set the command in Settings › Dictation", isError: true, at: now)
                return .none
            }
            if trigger == .key, case .on(let holder) = secureInput {
                notice = DictationNotice(text: SecureInputText.refused(holder: holder), isError: true, at: now)
                return .none
            }
            run += 1
            self.command = command
            startRunning = true
            stopPending = false
            unpasted = nil
            phase = .recording(language, since: now)
            notice = nil
            return .runStart(run: run, argv: argv)
        case .recording(let started, _):
            phase = .transcribing(started, since: now)
            if startRunning {
                stopPending = true
                return .none
            }
            return stopEffect(started)
        case .transcribing:
            return .none
        }
    }

    private func stopEffect(_ language: DictationLanguage) -> DictationEffect {
        // `command` was checked at the start, so it has a program.
        .runStop(language, run: run, argv: DictationCommand.stop(command, language: language) ?? command)
    }

    /// `<command> start` ended. A failure ends the recording; a stop that
    /// waited is sent now.
    public mutating func startFinished(run: Int, failure: String?, now: Date) -> DictationEffect {
        guard run == self.run, startRunning else { return .none }
        startRunning = false
        if let failure {
            phase = .idle
            stopPending = false
            notice = DictationNotice(text: "Recording did not start: \(failure)", isError: true, at: now)
            return .none
        }
        if stopPending, let language = phase.language {
            stopPending = false
            return stopEffect(language)
        }
        return .none
    }

    /// `<command> stop <lang>` ended with the transcribed text, or failed.
    /// Returns the text to deliver, if any.
    public mutating func stopFinished(run: Int, outcome: Result<String, DictationFailure>, now: Date) -> String? {
        guard run == self.run, case .transcribing(let language, _) = phase, !stopPending, !startRunning else { return nil }
        phase = .idle
        switch outcome {
        case .failure(let f):
            notice = DictationNotice(text: "Transcription failed: \(f.message)", isError: true, at: now)
            return nil
        case .success(let output):
            let text = DictationText.clean(output)
            if text.isEmpty {
                notice = DictationNotice(text: "No speech detected (\(language.rawValue))", isError: false, at: now)
                return nil
            }
            notice = DictationNotice(text: "Pasted \(text.count) characters (\(language.rawValue))", isError: false, at: now)
            return text
        }
    }

    /// The transcript was not pasted; `reason` says why. The panel keeps the
    /// text with a Copy button.
    public mutating func keepUnpasted(_ text: String, reason: String, now: Date) {
        unpasted = text
        notice = DictationNotice(text: "Not pasted: \(reason)", isError: true, at: now)
    }

    public mutating func clearUnpasted() { unpasted = nil }

    /// The command line that stops a recorder that still runs when FreeDesk
    /// quits: while recording (also while `start` runs or a stop waits).
    /// `nil` when nothing records or `stop` already runs.
    public var stopAtQuit: [String]? {
        guard let language = phase.language else { return nil }
        if phase.isRecording || stopPending { return DictationCommand.stop(command, language: language) }
        return nil
    }

    /// Replaces the notice (for example when the paste could not be sent).
    public mutating func setNotice(_ text: String, isError: Bool, now: Date) {
        notice = DictationNotice(text: text, isError: isError, at: now)
    }

    /// The notice while it is recent enough to show.
    public func visibleNotice(now: Date) -> DictationNotice? {
        guard let n = notice, now.timeIntervalSince(n.at) < DictationNotice.lifetime else { return nil }
        return n
    }
}

/// macOS Secure Input, with the app that holds it when macOS reports it.
public enum SecureInputState: Equatable, Sendable {
    case off
    case on(holder: String?)

    public var isOn: Bool { self != .off }
}

/// Where a transcript goes.
/// The app that receives a transcript: the app that had keyboard focus when
/// the dictation key or button was pressed.
public struct DictationPasteTarget: Equatable, Sendable {
    public var pid: Int32
    public var name: String
    public init(pid: Int32, name: String) { self.pid = pid; self.name = name }
}

public enum DictationDelivery: Equatable, Sendable {
    /// Clipboard, ⌘V, earlier clipboard back.
    case paste
    /// FreeDesk has focus (its panel was open): bring the target app to the
    /// front first, then paste.
    case activateThenPaste(DictationPasteTarget)
    /// Not pasted, and the clipboard is not changed; the reason is shown.
    case keep(reason: String)

    /// Never paste while Secure Input is on (a password prompt may have
    /// focus); without Accessibility ⌘V cannot be sent. With a `target`,
    /// paste only into that app: when another app has focus now (the person
    /// clicked into it on any display while the text was transcribed), the
    /// text is kept for an explicit paste.
    public static func decide(secureInput: SecureInputState, accessibility: Bool,
                              target: DictationPasteTarget? = nil, front: DictationPasteTarget? = nil,
                              ownPid: Int32 = -1) -> DictationDelivery {
        if case .on(let holder) = secureInput {
            return .keep(reason: "Secure Input is on\(holder.map { " (held by \($0))" } ?? ""); a password field may have focus")
        }
        if !accessibility { return .keep(reason: "FreeDesk needs Accessibility to paste") }
        guard let target else { return .paste }
        if front?.pid == target.pid { return .paste }
        if front == nil || front?.pid == ownPid { return .activateThenPaste(target) }
        return .keep(reason: "the focus moved from \(target.name) to \(front?.name ?? "another app")")
    }
}

public struct DictationFailure: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// What the caller must do after `DictationMachine.press` or
/// `startFinished`.
public enum DictationEffect: Equatable, Sendable {
    case none
    /// Run `argv` (`<command> start`).
    case runStart(run: Int, argv: [String])
    /// Run `argv` (`<command> stop <lang>`).
    case runStop(DictationLanguage, run: Int, argv: [String])
}

/// The command lines of a dictation run.
public enum DictationCommand {
    /// The program and arguments for `start`; `nil` when no command is set.
    public static func start(_ command: [String]) -> [String]? {
        guard let program = command.first, !program.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return command + ["start"]
    }

    /// The program and arguments for `stop <lang>`.
    public static func stop(_ command: [String], language: DictationLanguage) -> [String]? {
        guard let program = command.first, !program.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return command + ["stop", language.rawValue]
    }

    /// Time limits. `start` only starts the recorder; `stop` transcribes,
    /// which takes a few seconds per minute of speech on a CPU model.
    public static let startTimeout: TimeInterval = 15
    public static let stopTimeout: TimeInterval = 600
    /// The most transcript text FreeDesk accepts (about 600 000 words);
    /// more is an error, never a cut transcript.
    public static let outputLimit = 4 * 1024 * 1024
}

public enum DictationText {
    /// The text to paste from the command's standard output: trailing
    /// white space and line breaks removed, as in the Hammerspoon setup.
    /// Leading white space is kept.
    public static func clean(_ output: String) -> String {
        var s = Substring(output)
        while let last = s.last, last.isWhitespace || last.isNewline { s.removeLast() }
        return String(s)
    }
}

/// Text for the recording state.
public enum DictationDisplay {
    /// Elapsed time as `m:ss` (or `h:mm:ss` from one hour).
    public static func elapsed(since: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(since)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// One line for the panel: "Recording pt 0:12 · press a dictation key to stop".
    public static func status(_ phase: DictationPhase, now: Date) -> String {
        switch phase {
        case .idle: return "Ready"
        case .recording(let l, let since):
            return "Recording \(l.rawValue) \(elapsed(since: since, now: now)) · press either key to stop"
        case .transcribing(let l, let since):
            return "Transcribing \(l.rawValue) \(elapsed(since: since, now: now))…"
        }
    }
}

/// Restoring the clipboard after a paste: FreeDesk puts the text on the
/// clipboard, posts ⌘V, and puts the earlier contents back after `delay`.
///
/// - When something else changed the clipboard in that time (the user
///   copied something), the earlier contents are not put back, so the newer
///   copy is kept.
/// - A second paste before the first restore keeps the first snapshot (the
///   clipboard then holds FreeDesk's own text, which must not become the
///   "earlier contents").
/// - Quitting FreeDesk during the delay puts the snapshot back at once.
///
/// `Snapshot` is the saved clipboard (the app uses `NSPasteboardItem`s).
public struct ClipboardRestore<Snapshot> {
    public static var delay: TimeInterval { 0.4 }

    private var pending: (snapshot: Snapshot, changeCount: Int)?

    public init() {}

    public var hasPending: Bool { pending != nil }

    /// The snapshot to keep for a new paste: the pending one while the
    /// clipboard still holds FreeDesk's text, otherwise `take()`.
    public mutating func snapshotForPaste(currentChangeCount: Int, take: () -> Snapshot) -> Snapshot {
        if let p = pending, p.changeCount == currentChangeCount { return p.snapshot }
        pending = nil
        return take()
    }

    /// FreeDesk wrote its text; the clipboard's change count is now `changeCount`.
    public mutating func didWrite(_ snapshot: Snapshot, changeCount: Int) {
        pending = (snapshot, changeCount)
    }

    /// The delay after the write with `changeCount` ended. Returns the
    /// snapshot to put back, or nil (a newer paste or a newer copy).
    public mutating func restoreDue(changeCount: Int, current: Int) -> Snapshot? {
        guard let p = pending, p.changeCount == changeCount else { return nil }
        pending = nil
        return current == changeCount ? p.snapshot : nil
    }

    /// FreeDesk quits: the snapshot to put back now, if the clipboard still
    /// holds FreeDesk's text.
    public mutating func restoreAtQuit(current: Int) -> Snapshot? {
        guard let p = pending else { return nil }
        pending = nil
        return current == p.changeCount ? p.snapshot : nil
    }
}
