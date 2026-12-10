import Foundation

/// One note in the quick-note queue: a line of `quick-notes.jsonl`.
public struct QuickNote: Equatable, Sendable {
    /// A lowercase UUID, unique in the queue.
    public var id: String
    /// The text as typed, without leading and trailing white space. It can
    /// have several lines.
    public var text: String
    public var createdAt: Date

    public init(id: String, text: String, createdAt: Date) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
    }
}

/// An entry of `quick-notes-done.json`: a consumer finished the note.
public struct QuickNoteDone: Equatable, Sendable {
    /// When the consumer finished the note; `nil` when the entry has no
    /// readable `at`. Such a note leaves the panel but is never pruned.
    public var at: Date?
    /// A short text from the consumer about what it did with the note.
    public var result: String?

    public init(at: Date?, result: String? = nil) {
        self.at = at
        self.result = result
    }
}

/// A line of `quick-notes.jsonl` that FreeDesk could not read. It stays in
/// the file (FreeDesk never drops a line it cannot read) and is skipped.
public struct QuickNoteLineIssue: Equatable, Sendable, CustomStringConvertible {
    /// 1-based line number.
    public var line: Int
    public var message: String

    public init(line: Int, message: String) {
        self.line = line
        self.message = message
    }

    public var description: String { "line \(line): \(message)" }
}

/// The file contract of the quick-note queue and the rules that act on it.
/// `docs/quick-note.md` documents the same contract for consumers.
///
/// - `quick-notes.jsonl`: FreeDesk is the only writer. One JSON object per
///   line, `{"id": "<uuid>", "text": "<text>", "createdAt": "<ISO 8601>"}`,
///   each line ends with a newline. FreeDesk appends a note with one
///   `write` to the end of the file, and replaces the whole file (temporary
///   file + rename) only to prune.
/// - `quick-notes-done.json`: a consumer is the only writer (temporary file
///   + rename); FreeDesk only reads it.
///   `{"done": {"<id>": {"at": "<ISO 8601>", "result": "<short text>"}}}`.
///
/// A note is pending (shown in the panel and counted on the tile) while its
/// id is not in the done file. FreeDesk removes a note from the queue file
/// when its done time is more than `retention` in the past.
public enum QuickNoteQueue {
    public static let queueFileName = "quick-notes.jsonl"
    public static let doneFileName = "quick-notes-done.json"
    /// How long a done note stays in the queue file after its done time.
    public static let retention: TimeInterval = 30 * 86_400
    /// The longest note FreeDesk accepts, in characters.
    public static let maxTextLength = 4_000

    // MARK: Dates

    /// Writes dates as `2026-12-04T13:05:00.000Z`.
    public static func formatDate(_ date: Date) -> String { writer().string(from: date) }

    /// Reads ISO 8601 dates with or without fractional seconds, with `Z` or
    /// an offset.
    public static func parseDate(_ s: String) -> Date? {
        if let d = writer().date(from: s) { return d }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    private static func writer() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    // MARK: Queue file

    /// The result of reading `quick-notes.jsonl`.
    public struct Contents: Equatable, Sendable {
        /// Every readable note, in file order (oldest first).
        public var notes: [QuickNote]
        /// Lines that were skipped. A last line without a newline is not
        /// listed while it can still be a write in progress
        /// (`incompleteTail`).
        public var issues: [QuickNoteLineIssue]
        /// The text after the last newline, when the file does not end with
        /// one. FreeDesk writes each note with one `write`, so such a text is
        /// either a write that has not ended or the rest of a write that
        /// stopped (a crash, a full disk).
        public var incompleteTail: String?

        public init(notes: [QuickNote] = [], issues: [QuickNoteLineIssue] = [], incompleteTail: String? = nil) {
            self.notes = notes
            self.issues = issues
            self.incompleteTail = incompleteTail
        }
    }

    /// Reads the queue file's bytes. Empty lines are ignored. A line that is
    /// not a JSON object with a non-empty string `id`, a string `text` and an
    /// ISO 8601 string `createdAt` is skipped and listed in `issues`; so is a
    /// line whose id an earlier line already has (the first one counts).
    /// Other fields are ignored, so a later format can add fields.
    public static func parse(_ data: Data) -> Contents {
        var contents = Contents()
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        // The element after the last newline: empty when the file ends with
        // a newline.
        let tail = lines.removeLast()
        if !tail.isEmpty { contents.incompleteTail = String(decoding: tail, as: UTF8.self) }
        var seen = Set<String>()
        for (index, raw) in lines.enumerated() {
            let number = index + 1
            let text = String(decoding: raw, as: UTF8.self)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            switch parseLine(Data(raw)) {
            case .success(let note):
                if seen.insert(note.id).inserted {
                    contents.notes.append(note)
                } else {
                    contents.issues.append(QuickNoteLineIssue(line: number, message: "the id \(note.id) is already on an earlier line"))
                }
            case .failure(let issue):
                contents.issues.append(QuickNoteLineIssue(line: number, message: issue.message))
            }
        }
        return contents
    }

    struct LineError: Error { let message: String }

    static func parseLine(_ data: Data) -> Result<QuickNote, LineError> {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(LineError(message: "not a JSON object"))
        }
        guard let id = object["id"] as? String, !id.isEmpty else {
            return .failure(LineError(message: "no \"id\" string"))
        }
        guard let text = object["text"] as? String else {
            return .failure(LineError(message: "no \"text\" string"))
        }
        guard let raw = object["createdAt"] as? String, let createdAt = parseDate(raw) else {
            return .failure(LineError(message: "no ISO 8601 \"createdAt\""))
        }
        return .success(QuickNote(id: id, text: text, createdAt: createdAt))
    }

    /// One line of the queue file for `note`, newline included. The keys are
    /// written in the order `id`, `text`, `createdAt`.
    public static func line(for note: QuickNote) -> Data {
        var s = "{\"id\":" + jsonString(note.id)
        s += ",\"text\":" + jsonString(note.text)
        s += ",\"createdAt\":" + jsonString(formatDate(note.createdAt)) + "}\n"
        return Data(s.utf8)
    }

    /// `s` as a JSON string literal. Line breaks and other control
    /// characters are escaped, so a note always takes one line.
    static func jsonString(_ s: String) -> String {
        // A top-level string is valid input for JSONSerialization with
        // `.fragmentsAllowed`; the result is always UTF-8.
        let data = (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: New notes

    public enum TextError: Error, Equatable, CustomStringConvertible {
        case empty
        case tooLong(count: Int)

        public var description: String {
            switch self {
            case .empty: return "The note is empty."
            case .tooLong(let count): return "The note has \(count) characters; the limit is \(QuickNoteQueue.maxTextLength)."
            }
        }
    }

    /// The text to store for typed `text`: white space removed at both ends.
    public static func checkedText(_ text: String) -> Result<String, TextError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard trimmed.count <= maxTextLength else { return .failure(.tooLong(count: trimmed.count)) }
        return .success(trimmed)
    }

    // MARK: Done file

    public enum DoneFileError: Error, Equatable, CustomStringConvertible {
        case notJSON
        case noDoneObject
        case badEntry(id: String)

        public var description: String {
            switch self {
            case .notJSON: return "\(QuickNoteQueue.doneFileName) is not valid JSON"
            case .noDoneObject: return "\(QuickNoteQueue.doneFileName) has no \"done\" object"
            case .badEntry(let id): return "the entry \"\(id)\" in \(QuickNoteQueue.doneFileName) is not an object"
            }
        }
    }

    /// Reads `quick-notes-done.json`. The whole file is refused when it is
    /// not a JSON object with a `done` object whose values are objects; a
    /// half-correct file is not applied, so a broken hand edit cannot hide
    /// notes by accident. In an entry, `at` (ISO 8601) and `result` (string)
    /// are optional; other fields are ignored.
    public static func parseDone(_ data: Data) -> Result<[String: QuickNoteDone], DoneFileError> {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.notJSON)
        }
        guard let done = object["done"] as? [String: Any] else { return .failure(.noDoneObject) }
        var result: [String: QuickNoteDone] = [:]
        for (id, value) in done {
            guard let entry = value as? [String: Any] else { return .failure(.badEntry(id: id)) }
            let at = (entry["at"] as? String).flatMap(parseDate)
            result[id] = QuickNoteDone(at: at, result: entry["result"] as? String)
        }
        return .success(result)
    }

    // MARK: Rules

    /// The notes to show: every note whose id is not done, newest first.
    public static func pending(_ notes: [QuickNote], done: [String: QuickNoteDone]) -> [QuickNote] {
        notes.filter { done[$0.id] == nil }
            .enumerated()
            .sorted { a, b in
                a.element.createdAt != b.element.createdAt ? a.element.createdAt > b.element.createdAt : a.offset > b.offset
            }
            .map(\.element)
    }

    /// Whether the note `id` is old enough to be removed from the queue file:
    /// it is done, and its done time is more than `retention` before `now`.
    public static func isExpired(_ id: String, done: [String: QuickNoteDone], now: Date,
                                 retention: TimeInterval = retention) -> Bool {
        guard let at = done[id]?.at else { return false }
        return now.timeIntervalSince(at) > retention
    }

    /// The queue file's new bytes after pruning and the number of lines
    /// removed, or `nil` when nothing is pruned. A note is removed when it
    /// is expired and its id is on no other readable line: when two lines
    /// have the same id (a restored or repaired file), both stay, so the
    /// skipped line's text is never lost. Every other line stays as it is,
    /// unreadable lines included; a missing newline at the end of the file
    /// is added.
    public static func pruned(_ data: Data, done: [String: QuickNoteDone], now: Date,
                              retention: TimeInterval = retention) -> (data: Data, removed: Int)? {
        let lines = fileLines(data)
        var count: [String: Int] = [:]
        for raw in lines {
            if case .success(let note) = parseLine(Data(raw)) { count[note.id, default: 0] += 1 }
        }
        return rewritten(lines) { note in
            count[note.id] == 1 && isExpired(note.id, done: done, now: now, retention: retention)
        }
    }

    /// The queue file's new bytes without the note `id` and the number of
    /// lines removed, or `nil` when no readable line has that id. Every line
    /// of the id goes (a copy on a second line is the same note); every other
    /// line stays as it is, unreadable lines included.
    public static func removing(_ data: Data, id: String) -> (data: Data, removed: Int)? {
        rewritten(fileLines(data)) { $0.id == id }
    }

    private static func fileLines(_ data: Data) -> [Data.SubSequence] {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// The lines without the readable notes for which `drop` is true, each
    /// ending with a newline; `nil` when nothing is dropped.
    private static func rewritten(_ lines: [Data.SubSequence], drop: (QuickNote) -> Bool) -> (data: Data, removed: Int)? {
        var out = Data()
        var removed = 0
        for raw in lines {
            if case .success(let note) = parseLine(Data(raw)), drop(note) {
                removed += 1
                continue
            }
            out.append(Data(raw))
            out.append(0x0A)
        }
        return removed > 0 ? (out, removed) : nil
    }
}
