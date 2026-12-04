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
/// - `update(_:)` (Settings changed a value): the value is checked; a valid
///   value is written at once (temporary file + rename) and becomes active.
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
    }

    public let url: URL
    public private(set) var state: State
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

    /// Checks `document` and, when it is valid, writes it and makes it active.
    /// Returns the issues found; nothing is written when there are any.
    @discardableResult
    public func update(_ document: Document) throws -> [ConfigIssue] {
        dispatchPrecondition(condition: .onQueue(queue))
        let issues = Document.validate(document)
        guard issues.isEmpty else { return issues }
        let text = document.fileText()
        if text != lastText || !FileManager.default.fileExists(atPath: url.path) { try writeText(text) }
        state = State(active: document, fileIssues: [], fileText: text, migratedFrom: state.migratedFrom)
        onChange?(state, .update)
        return []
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
                // Keep the old text, then write the migrated document.
                let backup = url.deletingLastPathComponent().appendingPathComponent("\(Document.fileName).v\(old).bak")
                try? Data(text.utf8).write(to: backup, options: .atomic)
                shown = document.fileText()
                try? writeText(shown)
            }
            state = State(active: document, fileIssues: [], fileText: shown,
                          migratedFrom: migratedFrom ?? state.migratedFrom)
        case .invalid(let issues):
            state.fileIssues = issues
            state.fileText = text
        }
        onChange?(state, origin)
    }

    /// Writes `text` to a temporary file in the same folder and renames it over
    /// the file, so a reader never sees half a file.
    private func writeText(_ text: String) throws {
        let dir = url.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(Document.fileName).\(UUID().uuidString).tmp")
        do {
            try Data(text.utf8).write(to: temp)
            if rename(temp.path, url.path) != 0 {
                let message = String(cString: strerror(errno))
                try? FileManager.default.removeItem(at: temp)
                throw StoreError.io("cannot replace \(url.path): \(message)")
            }
        } catch let e as StoreError {
            throw e
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw StoreError.io("cannot write \(url.path): \(error.localizedDescription)")
        }
        lastText = text
    }
}
