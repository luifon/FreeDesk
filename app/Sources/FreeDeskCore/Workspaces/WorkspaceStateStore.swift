import Foundation

/// Reads and writes `windows.json` (`WorkspaceState`).
///
/// Only FreeDesk writes the file, with a temporary file and a rename, so a
/// crash leaves either the old or the new file. A file that cannot be read
/// is renamed to `windows.json.damaged-<time>` and FreeDesk starts with no
/// records: every open window then joins the active workspace, and nothing
/// is lost, because a switch only minimizes windows.
public enum WorkspaceStateStore {
    public static let fileName = "windows.json"

    public enum LoadResult: Equatable, Sendable {
        case loaded(WorkspaceState)
        case missing
        /// The file could not be read; it was moved to `movedTo`.
        case damaged(reason: String, movedTo: String?)
    }

    public static func load(_ url: URL, now: Date = Date()) -> LoadResult {
        guard let data = try? Data(contentsOf: url) else {
            return FileManager.default.fileExists(atPath: url.path)
                ? .damaged(reason: "cannot read the file", movedTo: moveAside(url, now: now)) : .missing
        }
        do {
            let state = try decode(data)
            return .loaded(state)
        } catch {
            return .damaged(reason: "\(error)", movedTo: moveAside(url, now: now))
        }
    }

    public static func save(_ state: WorkspaceState, to url: URL) throws {
        let data = try encode(state)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
        try data.write(to: temporary)
        if rename(temporary.path, url.path) != 0 {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw WorkspaceStateError.invalid("cannot replace \(url.path): \(message)")
        }
    }

    public static func encode(_ state: WorkspaceState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(state)
        data.append(0x0A)
        return data
    }

    public static func decode(_ data: Data) throws -> WorkspaceState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var state = try decoder.decode(WorkspaceState.self, from: data)
        guard state.schemaVersion == WorkspaceState.currentSchemaVersion else {
            throw WorkspaceStateError.invalid("schema version \(state.schemaVersion) is not \(WorkspaceState.currentSchemaVersion)")
        }
        state.migrateOwnership()
        return state
    }

    static func moveAside(_ url: URL, now: Date) -> String? {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let target = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).damaged-\(f.string(from: now))")
        guard rename(url.path, target.path) == 0 else { return nil }
        return target.lastPathComponent
    }
}

public enum WorkspaceStateError: Error, CustomStringConvertible, Equatable {
    case invalid(String)

    public var description: String {
        switch self {
        case .invalid(let message): return message
        }
    }
}
