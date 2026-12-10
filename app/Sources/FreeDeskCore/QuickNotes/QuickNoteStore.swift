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
        /// The text cannot be a note (empty or too long). Nothing was written.
        case text(QuickNoteQueue.TextError)
        /// Nothing or only part of a line was written.
        case io(String)
        /// The whole line is in the file, but syncing it to disk failed.
        /// Retry with the note's id.
        case notOnDisk(QuickNote, String)

        public var description: String {
            switch self {
            case .text(let error): return error.description
            case .io(let message): return message
            case .notOnDisk(_, let message): return message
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

    /// File calls that tests replace to simulate a short write or a failed
    /// sync. The defaults are the POSIX calls.
    struct Operations: Sendable {
        var write: @Sendable (Int32, UnsafeRawPointer?, Int) -> Int = { fd, buffer, count in Foundation.write(fd, buffer, count) }
        var fsync: @Sendable (Int32) -> Int32 = { fd in Foundation.fsync(fd) }
    }

    var operations = Operations()

    /// Appends a note with `text` (checked with `QuickNoteQueue.checkedText`)
    /// and id `id`, and returns it once it is on disk.
    ///
    /// - Creates the folder and the file (mode 0600) when they do not exist;
    ///   a new file's directory entry is flushed to disk too.
    /// - When the file does not end with a newline (an earlier write stopped
    ///   part way), the line starts with a newline, so the new note is a line
    ///   of its own.
    /// - Retry with the same `id` after an error: when a complete line with
    ///   that id and the same text is already in the file (the write reached
    ///   the file but the sync failed), it is flushed to disk again and returned; no
    ///   second line is written. The same id with another text is refused.
    ///
    /// Errors: `.text` (nothing written), `.io` (nothing or only part of the
    /// line written; a part is completed and skipped as an unreadable line
    /// by `repairTail`), `.notOnDisk` (the whole line is in the file and
    /// readers can see it, but it may not survive a power loss; retry with
    /// the same id).
    @discardableResult
    public func append(text: String, now: Date = Date(), id: String = UUID().uuidString.lowercased()) throws -> QuickNote {
        let checked: String
        switch QuickNoteQueue.checkedText(text) {
        case .success(let t): checked = t
        case .failure(let error): throw StoreError.text(error)
        }
        let dir = queueURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if let existing = try readQueue().notes.first(where: { $0.id == id }) {
            guard existing.text == checked else {
                throw StoreError.io("the id \(id) is already used by another note in \(queueURL.lastPathComponent)")
            }
            try syncExisting(existing)
            return existing
        }

        let note = QuickNote(id: id, text: checked, createdAt: now)
        var created = true
        var fd = open(queueURL.path, O_RDWR | O_APPEND | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if fd < 0 && errno == EEXIST {
            created = false
            fd = open(queueURL.path, O_RDWR | O_APPEND | O_CLOEXEC)
        }
        guard fd >= 0 else { throw StoreError.io("cannot open \(queueURL.lastPathComponent): \(String(cString: strerror(errno)))") }
        defer { close(fd) }

        var bytes = QuickNoteQueue.line(for: note)
        if try !endsWithNewline(fd) { bytes.insert(0x0A, at: 0) }
        let written = bytes.withUnsafeBytes { buffer in operations.write(fd, buffer.baseAddress, buffer.count) }
        guard written == bytes.count else {
            let reason = written < 0 ? String(cString: strerror(errno)) : "only \(written) of \(bytes.count) bytes were written"
            throw StoreError.io("cannot append to \(queueURL.lastPathComponent): \(reason)")
        }
        if operations.fsync(fd) != 0 {
            throw StoreError.notOnDisk(note, "cannot save \(queueURL.lastPathComponent) to disk: \(String(cString: strerror(errno)))")
        }
        if created, let reason = syncDirectory(dir) {
            throw StoreError.notOnDisk(note, reason)
        }
        return note
    }

    /// Syncs the queue file and its folder again for a note already in it.
    private func syncExisting(_ note: QuickNote) throws {
        let fd = open(queueURL.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw StoreError.io("cannot open \(queueURL.lastPathComponent): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        if operations.fsync(fd) != 0 {
            throw StoreError.notOnDisk(note, "cannot save \(queueURL.lastPathComponent) to disk: \(String(cString: strerror(errno)))")
        }
        if let reason = syncDirectory(queueURL.deletingLastPathComponent()) { throw StoreError.notOnDisk(note, reason) }
    }

    /// `fsync` on a folder, so a new or renamed entry in it survives a power
    /// loss. Returns the problem, or `nil`.
    private func syncDirectory(_ dir: URL) -> String? {
        let fd = open(dir.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return "cannot open \(dir.path): \(String(cString: strerror(errno)))" }
        defer { close(fd) }
        return operations.fsync(fd) == 0 ? nil : "cannot save the folder entry of \(queueURL.lastPathComponent): \(String(cString: strerror(errno)))"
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

    /// Completes a last line without a newline by appending the newline,
    /// and returns that line's text (`nil` when there was none). FreeDesk
    /// is the only writer and writes each note in one call, so such a line
    /// is the rest of a write that stopped (a crash, a full disk). After the
    /// repair the line is read like every other line: a complete note
    /// counts, a broken one is listed as unreadable and kept.
    @discardableResult
    public func repairTail() throws -> String? {
        guard let data = FileManager.default.contents(atPath: queueURL.path),
              let tail = QuickNoteQueue.parse(data).incompleteTail else { return nil }
        let fd = open(queueURL.path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard fd >= 0 else { throw StoreError.io("cannot open \(queueURL.lastPathComponent): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var newline: UInt8 = 0x0A
        guard operations.write(fd, &newline, 1) == 1 else {
            throw StoreError.io("cannot complete the last line of \(queueURL.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        if operations.fsync(fd) != 0 {
            throw StoreError.io("cannot save \(queueURL.lastPathComponent) to disk: \(String(cString: strerror(errno)))")
        }
        return tail
    }

    /// Removes the notes whose done time is more than `retention` before
    /// `now` (`QuickNoteQueue.pruned`) and returns how many lines were
    /// removed. Nothing is written when nothing is removed.
    ///
    /// The new content goes to a new temporary file that is written
    /// completely and flushed to disk, then renamed over the queue file, and the
    /// folder is flushed to disk. A reader sees the old file or the new one; after a
    /// power loss the queue is the old file or the new one, never a file
    /// without a note that was not pruned.
    @discardableResult
    public func prune(done: [String: QuickNoteDone], now: Date = Date(),
                      retention: TimeInterval = QuickNoteQueue.retention) throws -> Int {
        guard let data = FileManager.default.contents(atPath: queueURL.path) else { return 0 }
        guard let result = QuickNoteQueue.pruned(data, done: done, now: now, retention: retention) else { return 0 }
        try replaceQueue(with: result.data)
        return result.removed
    }

    /// Removes the note `id` from the queue file (the panel's Remove), in
    /// the same way as a prune: a new file written and flushed, renamed over
    /// the queue, the folder flushed. Returns the number of lines removed (0
    /// when the file has no such note).
    @discardableResult
    public func remove(id: String) throws -> Int {
        // A missing queue has no note (0); a queue that exists and cannot be
        // read is an error, not "no such note".
        let data: Data
        do {
            data = try Data(contentsOf: queueURL)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            return 0
        } catch {
            throw StoreError.io("cannot read \(queueURL.lastPathComponent): \(error.localizedDescription)")
        }
        guard let result = QuickNoteQueue.removing(data, id: id) else { return 0 }
        try replaceQueue(with: result.data)
        return result.removed
    }

    /// Writes `data` to a new temporary file in the folder, flushes it,
    /// renames it over the queue file and flushes the folder.
    private func replaceQueue(with data: Data) throws {
        let dir = queueURL.deletingLastPathComponent()
        let temporary = dir.appendingPathComponent(".\(queueURL.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.io("cannot create \(temporary.lastPathComponent): \(String(cString: strerror(errno)))") }
        var problem: String?
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = operations.write(fd, buffer.baseAddress.map { $0 + offset }, buffer.count - offset)
                if n <= 0 {
                    problem = "cannot write \(temporary.lastPathComponent): \(n < 0 ? String(cString: strerror(errno)) : "no bytes written")"
                    return
                }
                offset += n
            }
        }
        if problem == nil, operations.fsync(fd) != 0 {
            problem = "cannot save \(temporary.lastPathComponent) to disk: \(String(cString: strerror(errno)))"
        }
        close(fd)
        if let problem {
            try? FileManager.default.removeItem(at: temporary)
            throw StoreError.io(problem)
        }
        if rename(temporary.path, queueURL.path) != 0 {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw StoreError.io("cannot replace \(queueURL.lastPathComponent): \(message)")
        }
        // The rename is done: the removed notes are gone for readers. A
        // failed folder sync means the old file can come back after a power
        // loss, which loses nothing; it is reported.
        if let reason = syncDirectory(dir) { throw StoreError.io(reason) }
    }
}
