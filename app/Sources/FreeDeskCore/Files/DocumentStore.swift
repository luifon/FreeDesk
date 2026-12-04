import Foundation

/// The single owner of one configuration file (`config.json` or
/// `layouts.json`).
///
/// - Start: reads the file. A missing file is created with
///   `Document.initial`. A file of an older schema version is migrated; the
///   old text is kept next to it as `<name>.v<N>.bak` and the migrated text is
///   written.
/// - The file changes on disk: the new text is read and checked. Valid text
///   becomes the active value. Invalid text is not applied: the last valid
///   value stays active and `fileIssues` lists the problems with their lines.
/// - `update(_:base:)` (Settings changed a value): the value is checked
///   against the file on disk first. When the file changed since the value
///   `base` that the edit started from, both changes are merged
///   (`JSONMerge`); when they touch the same setting, nothing is written and
///   the conflict is returned.
/// - Keys that this version does not know are not problems: the value is
///   valid, `warnings` lists each key with its line, and every write keeps
///   the keys with their values (`UnknownKeys`). While the file has problems, nothing is written
///   unless the caller forces it. A valid result is written at once
///   (temporary file + rename) and becomes active.
///
/// `onChange` is called on `queue` after each change of `active` or
/// `fileIssues`. Every method must be called on `queue`.
public final class DocumentStore<Document: ConfigDocument>: @unchecked Sendable {
    public enum Origin: Equatable, Sendable {
        /// The first read at start.
        case start
        /// Text written by another program (an editor, a script).
        case file
        /// A value given to `update(_:)`.
        case update
    }

    public struct State: Equatable, Sendable {
        /// The value in use: the last valid content of the file.
        public var active: Document
        /// Problems in the file's current text; empty when the file is valid.
        public var fileIssues: [ConfigIssue]
        /// The file's current text (valid or not), for display.
        public var fileText: String
        /// The schema version the file had before it was migrated at start.
        public var migratedFrom: Int?
        /// Keys of the active value that this version does not know, with
        /// their lines in `fileText` when it is the active value's text.
        public var warnings: [ConfigIssue] = []
    }

    /// The outcome of `update(_:base:force:)`.
    public enum UpdateResult: Equatable, Sendable {
        /// Written as given.
        case saved
        /// The file had changed since `base`; the two changes touched
        /// different settings and the merged value was written.
        case merged(Document)
        /// The value breaks a rule; nothing was written.
        case invalid([ConfigIssue])
        /// The file had changed since `base` and the same settings were
        /// changed on both sides. Nothing was written; the file's values are
        /// active.
        case conflict([JSONPath])
        /// The file on disk has problems (it does not parse or breaks a rule).
        /// Nothing was written, so the hand edit is not lost.
        case fileHasProblems([ConfigIssue])
    }

    /// File operations; tests replace them to simulate write failures.
    struct FileOperations {
        var write: (Data, URL) throws -> Void = { data, url in try data.write(to: url) }
        var rename: (URL, URL) throws -> Void = { from, to in
            if Foundation.rename(from.path, to.path) != 0 {
                throw StoreError.io("cannot replace \(to.path): \(String(cString: strerror(errno)))")
            }
        }
    }

    public let url: URL
    public private(set) var state: State
    var fileOperations = FileOperations()
    public var onChange: ((State, Origin) -> Void)?

    private let queue: DispatchQueue
    private let migrator: ConfigMigrator
    private var watcher: FileWatcher?
    /// The text FreeDesk last read or wrote. A watcher event that finds the
    /// same text (FreeDesk's own write, or a save without changes) is ignored.
    private var lastText: String?

    public init(directory: URL, queue: DispatchQueue = .main, migrator: ConfigMigrator = Document.migrator) {
        url = directory.appendingPathComponent(Document.fileName)
        self.queue = queue
        self.migrator = migrator
        state = State(active: Document.initial, fileIssues: [], fileText: "", migratedFrom: nil)
    }

    public enum StoreError: Error, CustomStringConvertible {
        case invalid([ConfigIssue])
        case io(String)

        public var description: String {
            switch self {
            case .invalid(let issues): return issues.map(\.description).joined(separator: "\n")
            case .io(let message): return message
            }
        }
    }

    /// Reads the file (creating or migrating it as described above) and starts
    /// watching it. Throws only when the folder or the file cannot be created.
    public func start() throws {
        dispatchPrecondition(condition: .onQueue(queue))
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw StoreError.io("cannot create \(dir.path): \(error.localizedDescription)")
        }
        if FileManager.default.fileExists(atPath: url.path) {
            reload(origin: .start)
        } else {
            let text = Document.initial.fileText()
            try writeText(text)
            state = State(active: Document.initial, fileIssues: [], fileText: text, migratedFrom: nil)
            onChange?(state, .start)
        }
        let w = FileWatcher(url: url, queue: queue) { [weak self] in self?.fileDidChange() }
        watcher = w
        w.start()
        // A change between the read above and the start of the watch.
        reload(origin: .file)
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
    }

    /// Checks `document` and writes it when the result is valid.
    ///
    /// `base` is the value the edit started from (the active value when the
    /// editor last loaded it). Before writing, the file is read: when its text
    /// is not the text this store last read or wrote, another program changed
    /// it, and that text is loaded first. Then, when `base` is not the active
    /// value, the edit is merged into the active value. `force` writes
    /// `document` as given, also over a file with problems or newer changes
    /// (for "replace the file with these settings").
    public func update(_ document: Document, base: Document, force: Bool = false) throws -> UpdateResult {
        dispatchPrecondition(condition: .onQueue(queue))
        let issues = Document.validate(document)
        guard issues.isEmpty else { return .invalid(issues) }
        var result = document
        var merged = false
        if !force {
            let diskText = FileManager.default.contents(atPath: url.path).map { String(decoding: $0, as: UTF8.self) }
            if let diskText, diskText != lastText { reload(origin: .file) }
            if diskText != nil, !state.fileIssues.isEmpty { return .fileHasProblems(state.fileIssues) }
            if base != state.active {
                let m = JSONMerge.threeWay(base: base.json(), ours: document.json(), theirs: state.active.json())
                guard m.conflicts.isEmpty else { return .conflict(m.conflicts) }
                let sink = IssueSink()
                let candidate = Document.read(m.value, sink: sink)
                let problems = sink.issues + Document.validate(candidate)
                guard problems.isEmpty else { return .invalid(problems) }
                result = candidate
                merged = true
            }
        }
        let text = result.fileText()
        if text != lastText || !FileManager.default.fileExists(atPath: url.path) { try writeText(text) }
        state = State(active: result, fileIssues: [], fileText: text, migratedFrom: state.migratedFrom,
                      warnings: DocumentLoader.warnings(result, text: text))
        onChange?(state, .update)
        return merged ? .merged(result) : .saved
    }

    /// Reads the file again now (also done automatically by the watcher).
    public func fileDidChange() {
        dispatchPrecondition(condition: .onQueue(queue))
        reload(origin: .file)
    }

    private func reload(origin: Origin) {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            // Removed (or unreadable). Keep the active value; the next save
            // from Settings creates the file again.
            guard lastText != nil else { return }
            lastText = nil
            state.fileText = ""
            state.fileIssues = [ConfigIssue(path: .root, message: "\(Document.fileName) was removed; the last valid settings stay active")]
            onChange?(state, origin)
            return
        }
        let text = String(decoding: data, as: UTF8.self)
        if origin == .file, text == lastText { return }
        lastText = text
        switch DocumentLoader.load(Document.self, text: text, migrator: migrator) {
        case .valid(let document, let migratedFrom):
            var shown = text
            if let old = migratedFrom {
                // Keep the old text, then write the migrated document. The
                // migration counts as saved only when both writes succeed;
                // otherwise the file on disk is the old text, the migrated
                // values are in use, and the problem is shown (writes from
                // Settings stay blocked until the operator decides).
                do {
                    try fileOperations.write(Data(text.utf8), backupURL(version: old))
                } catch {
                    failMigration(document, text: text, origin: origin,
                                  message: "cannot keep a copy of the version \(old) file (\(error)); the file was not migrated")
                    return
                }
                shown = document.fileText()
                do {
                    try writeText(shown)
                } catch {
                    lastText = text
                    failMigration(document, text: text, origin: origin,
                                  message: "cannot write the migrated file (\(error)); the file on disk is still version \(old)")
                    return
                }
            }
            state = State(active: document, fileIssues: [], fileText: shown,
                          migratedFrom: migratedFrom ?? state.migratedFrom,
                          warnings: DocumentLoader.warnings(document, text: shown))
        case .invalid(let issues):
            state.fileIssues = issues
            state.fileText = text
        }
        onChange?(state, origin)
    }

    /// `<name>.v<N>.bak`, or `<name>.v<N>.<n>.bak` when that name is taken,
    /// so an earlier backup is never replaced.
    func backupURL(version: Int) -> URL {
        let dir = url.deletingLastPathComponent()
        var candidate = dir.appendingPathComponent("\(Document.fileName).v\(version).bak")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(Document.fileName).v\(version).\(n).bak")
            n += 1
        }
        return candidate
    }

    private func failMigration(_ document: Document, text: String, origin: Origin, message: String) {
        state = State(active: document,
                      fileIssues: [ConfigIssue(path: JSONPath("schemaVersion"), message: message, line: nil)],
                      fileText: text, migratedFrom: nil,
                      warnings: document.unknownKeys.warnings(in: document.json()))
        onChange?(state, origin)
    }

    /// Writes `text` to a temporary file in the same folder and renames it over
    /// the file, so a reader never sees half a file.
    private func writeText(_ text: String) throws {
        let dir = url.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(Document.fileName).\(UUID().uuidString).tmp")
        do {
            try fileOperations.write(Data(text.utf8), temp)
            try fileOperations.rename(temp, url)
        } catch let e as StoreError {
            try? FileManager.default.removeItem(at: temp)
            throw e
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw StoreError.io("cannot write \(url.path): \(error.localizedDescription)")
        }
        lastText = text
    }
}
