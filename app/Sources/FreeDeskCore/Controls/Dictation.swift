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

    public init() {}

    /// A dictation key or button for `language` was pressed.
    /// `commandConfigured` is false when `dictation.command` is empty.
    public mutating func press(_ language: DictationLanguage, commandConfigured: Bool, now: Date) -> DictationEffect {
        switch phase {
        case .idle:
            guard commandConfigured else {
                notice = DictationNotice(text: "Dictation is off: set the command in Settings › Dictation", isError: true, at: now)
                return .none
            }
            run += 1
            phase = .recording(language, since: now)
            notice = nil
            return .runStart(run: run)
        case .recording(let started, _):
            phase = .transcribing(started, since: now)
            return .runStop(started, run: run)
        case .transcribing:
            return .none
        }
    }

    /// `<command> start` ended. A failure ends the recording.
    public mutating func startFinished(run: Int, failure: String?, now: Date) {
        guard run == self.run, let failure else { return }
        guard case .recording = phase else { return }
        phase = .idle
        notice = DictationNotice(text: "Recording did not start: \(failure)", isError: true, at: now)
    }

    /// `<command> stop <lang>` ended with the transcribed text, or failed.
    /// Returns the text to paste, if any.
    public mutating func stopFinished(run: Int, outcome: Result<String, DictationFailure>, now: Date) -> String? {
        guard run == self.run, case .transcribing(let language, _) = phase else { return nil }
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

public struct DictationFailure: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// What the caller must do after `DictationMachine.press`.
public enum DictationEffect: Equatable, Sendable {
    case none
    /// Run `<command> start`.
    case runStart(run: Int)
    /// Run `<command> stop <lang>`.
    case runStop(DictationLanguage, run: Int)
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
}

public enum DictationText {
    /// The text to paste from the command's standard output: trailing
    /// white space and line breaks removed, as in the Hammerspoon setup.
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
/// When something else changed the clipboard in that time (the user copied
/// something), the earlier contents are not put back, so the newer copy is
/// kept.
public enum ClipboardRestore {
    public static let delay: TimeInterval = 0.4

    /// `changeCountAfterSet` is the pasteboard's change count right after
    /// FreeDesk wrote the text; `current` is the count at restore time.
    public static func shouldRestore(changeCountAfterSet: Int, current: Int) -> Bool {
        current == changeCountAfterSet
    }
}
