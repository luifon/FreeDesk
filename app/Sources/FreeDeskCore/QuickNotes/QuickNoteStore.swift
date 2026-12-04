import Foundation

/// Reads and writes the quick-note files in one folder (FreeDesk's support
/// folder). The rules and the format are in `QuickNoteQueue`.
///
/// FreeDesk is the only writer of the queue file, and the app calls this
/// store from the main thread only, so an append and a prune never run at
/// the same time. Readers in other processes see either the file before a
/// change or after it:
///
/// - An append is one `write` call with `O_APPEND` of one complete line, so
///   the line goes to the end of the file in one piece. A reader that reads
///   during the write can see the start of the line without its newline;
///   readers ignore a last line without a newline (`incompleteTail`).
/// - A prune writes the new content to a temporary file in the same folder
///   and renames it over the queue file.
public struct QuickNoteStore: Sendable {
    public let queueURL: URL
    public let doneURL: URL

    public init(queueURL: URL, doneURL: URL) {
        self.queueURL = queueURL
        self.doneURL = doneURL
    }

    /// The standard file names in `folder`.
    public init(folder: URL) {
        self.init(queueURL: folder.appendingPathComponent(QuickNoteQueue.queueFileName),
                  doneURL: folder.appendingPathComponent(QuickNoteQueue.doneFileName))
    }

    public enum StoreError: Error, Equatable, CustomStringConvertible {
        /// The text cannot be a note (empty or too long).
        case text(QuickNoteQueue.TextError)
        case io(String)

        public var description: String {
            switch self {
            case .text(let error): return error.description
            case .io(let message): return message
            }
        }
    }

    // MARK: Reading

    /// The queue. A missing file is an empty queue.
    public func readQueue() throws -> QuickNoteQueue.Contents {
        let data: Data
        do {
            data = try Data(contentsOf: queueURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return QuickNoteQueue.Contents()
        } catch {
            throw StoreError.io("cannot read \(queueURL.lastPathComponent): \(error.localizedDescription)")
        }
        return QuickNoteQueue.parse(data)
    }

    public enum DoneState: Equatable, Sendable {
        /// No done file: no consumer has finished a note yet.
        case missing
        case valid([String: QuickNoteDone])
        /// The file exists and cannot be used.
        case invalid(String)
    }

    public func readDone() -> DoneState {
        let data: Data
        do {
            data = try Data(contentsOf: doneURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .invalid("cannot read \(doneURL.lastPathComponent): \(error.localizedDescription)")
        }
        switch QuickNoteQueue.parseDone(data) {
        case .success(let done): return .valid(done)
        case .failure(let error): return .invalid(error.description)
        }
    }

    // MARK: Writing

    /// Appends a new note with `text` (checked with
    /// `QuickNoteQueue.checkedText`) and returns it. Creates the folder and
    /// the file (mode 0600) when they do not exist. When the file does not
    /// end with a newline (an earlier write stopped part way), the line
    /// starts with a newline, so the new note is a line of its own and the
    /// broken text stays a separate, skipped line.
    @discardableResult
    public func append(text: String, now: Date = Date(), id: String = UUID().uuidString.lowercased()) throws -> QuickNote {
        let checked: String
        switch QuickNoteQueue.checkedText(text) {
        case .success(let t): checked = t
        case .failure(let error): throw StoreError.text(error)
        }
        let note = QuickNote(id: id, text: checked, createdAt: now)
        try FileManager.default.createDirectory(at: queueURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let fd = open(queueURL.path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.io("cannot open \(queueURL.lastPathComponent): \(String(cString: strerror(errno)))") }
        defer { close(fd) }

        var bytes = QuickNoteQueue.line(for: note)
        if try !endsWithNewline(fd) { bytes.insert(0x0A, at: 0) }
        let written = bytes.withUnsafeBytes { buffer in write(fd, buffer.baseAddress, buffer.count) }
        guard written == bytes.count else {
            let reason = written < 0 ? String(cString: strerror(errno)) : "only \(written) of \(bytes.count) bytes were written"
            throw StoreError.io("cannot append to \(queueURL.lastPathComponent): \(reason)")
        }
        if fsync(fd) != 0 {
            throw StoreError.io("cannot save \(queueURL.lastPathComponent) to disk: \(String(cString: strerror(errno)))")
        }
        return note
    }

    /// True when the file is empty or its last byte is a newline.
    private func endsWithNewline(_ fd: Int32) throws -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw StoreError.io("cannot read \(queueURL.lastPathComponent): \(String(cString: strerror(errno)))") }
        guard info.st_size > 0 else { return true }
        var last: UInt8 = 0
        guard pread(fd, &last, 1, info.st_size - 1) == 1 else {
            throw StoreError.io("cannot read \(queueURL.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        return last == 0x0A
    }

    /// Removes the notes whose done time is more than `retention` before
    /// `now` (`QuickNoteQueue.pruned`) and returns how many notes were
    /// removed. Nothing is written when nothing is removed.
    @discardableResult
    public func prune(done: [String: QuickNoteDone], now: Date = Date(),
                      retention: TimeInterval = QuickNoteQueue.retention) throws -> Int {
        guard let data = FileManager.default.contents(atPath: queueURL.path) else { return 0 }
        guard let pruned = QuickNoteQueue.pruned(data, done: done, now: now, retention: retention) else { return 0 }
        let before = QuickNoteQueue.parse(data).notes.count
        let after = QuickNoteQueue.parse(pruned).notes.count
        let dir = queueURL.deletingLastPathComponent()
        let temporary = dir.appendingPathComponent(".\(queueURL.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: pruned, attributes: [.posixPermissions: 0o600]) else {
            throw StoreError.io("cannot write \(temporary.lastPathComponent)")
        }
        if rename(temporary.path, queueURL.path) != 0 {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw StoreError.io("cannot replace \(queueURL.lastPathComponent): \(message)")
        }
        return before - after
    }
}
