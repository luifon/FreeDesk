import Foundation

/// A JSON file format that FreeDesk reads, checks and writes: `config.json`
/// (`FreeDeskConfig`) and `layouts.json` (`SavedLayouts`).
public protocol ConfigDocument: Equatable, Sendable {
    /// The file name in FreeDesk's support folder.
    static var fileName: String { get }
    static var migrator: ConfigMigrator { get }
    /// The value used when the file does not exist yet.
    static var initial: Self { get }
    /// Reads the document; reports type errors and unknown keys to `sink`.
    static func read(_ value: JSONValue, sink: IssueSink) -> Self
    /// Rules about the values (ranges, references).
    static func validate(_ document: Self) -> [ConfigIssue]
    func json() -> JSONValue
}

extension ConfigDocument {
    /// The file text for this value.
    public func fileText() -> String { JSONPrinter.print(json()) }
}

extension FreeDeskConfig: ConfigDocument {
    public static let fileName = "config.json"
    public static var migrator: ConfigMigrator { .standard }
    public static var initial: FreeDeskConfig { .defaults }
    public static func validate(_ document: FreeDeskConfig) -> [ConfigIssue] { ConfigValidator.validate(document) }
}

/// The result of reading a document's text.
public enum LoadResult<Document: ConfigDocument>: Equatable, Sendable {
    /// The text is valid. `migratedFrom` is the schema version of the text
    /// when it was older than the current version.
    case valid(Document, migratedFrom: Int?)
    /// The text has problems; nothing from it may be applied.
    case invalid([ConfigIssue])

    public var document: Document? {
        if case .valid(let d, _) = self { return d }
        return nil
    }

    public var issues: [ConfigIssue] {
        if case .invalid(let i) = self { return i }
        return []
    }
}

public enum DocumentLoader {
    /// Parses, migrates, reads and validates `text`. Every issue carries the
    /// line where the problem is, except after a migration (the lines of the
    /// old text no longer match the migrated document).
    public static func load<D: ConfigDocument>(_ type: D.Type, text: String,
                                               migrator: ConfigMigrator = D.migrator) -> LoadResult<D> {
        let value: JSONValue, map: JSONSourceMap
        do {
            (value, map) = try JSONParser.parse(text)
        } catch {
            return .invalid([ConfigIssue(path: .root, message: "JSON syntax error: \(error.message)", line: error.line)])
        }
        let migration: ConfigMigrator.Result
        do {
            migration = try migrator.migrate(value)
        } catch {
            let path: JSONPath = error == .notAnObject ? .root : JSONPath("schemaVersion")
            return .invalid([ConfigIssue(path: path, message: error.description, line: map.line(for: path))])
        }
        let sink = IssueSink()
        let document = D.read(migration.document, sink: sink)
        var issues = sink.issues + D.validate(document)
        guard issues.isEmpty else {
            if !migration.migrated {
                for i in issues.indices { issues[i].line = map.line(for: issues[i].path) }
            }
            issues.sort { ($0.line ?? .max, $0.path.description) < ($1.line ?? .max, $1.path.description) }
            return .invalid(issues)
        }
        return .valid(document, migratedFrom: migration.migrated ? migration.fromVersion : nil)
    }
}
