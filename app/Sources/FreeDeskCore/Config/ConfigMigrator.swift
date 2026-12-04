import Foundation

/// One step that changes a configuration document from schema version `from`
/// to `from + 1`. Steps work on the JSON document before it is read, so a step
/// can rename, move or drop keys that the current model no longer has.
public struct ConfigMigration: Sendable {
    public let from: Int
    public let summary: String
    public let apply: @Sendable (inout JSONObject) throws -> Void

    public init(from: Int, summary: String, apply: @escaping @Sendable (inout JSONObject) throws -> Void) {
        self.from = from
        self.summary = summary
        self.apply = apply
    }
}

/// Brings a document of an older schema version to `targetVersion`, one step
/// at a time.
public struct ConfigMigrator: Sendable {
    public let targetVersion: Int
    public let steps: [ConfigMigration]

    public init(targetVersion: Int, steps: [ConfigMigration]) {
        self.targetVersion = targetVersion
        self.steps = steps
    }

    /// The migrator for this FreeDesk. Version 1 is the first version, so
    /// there are no steps yet. A change to the schema adds a step here and
    /// raises `FreeDeskConfig.currentSchemaVersion`.
    public static let standard = ConfigMigrator(targetVersion: FreeDeskConfig.currentSchemaVersion, steps: [])

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notAnObject
        case missingVersion
        case versionNotANumber
        case newerVersion(found: Int, supported: Int)
        case invalidVersion(Int)
        case missingStep(from: Int)
        case stepFailed(from: Int, message: String)

        public var description: String {
            switch self {
            case .notAnObject: return "the document must be an object { … }"
            case .missingVersion: return "missing; expected a whole number (the schema version)"
            case .versionNotANumber: return "expected a whole number"
            case .newerVersion(let found, let supported):
                return "version \(found) was written by a newer FreeDesk; this FreeDesk reads versions up to \(supported)"
            case .invalidVersion(let v): return "\(v) is not a schema version (versions start at 1)"
            case .missingStep(let from): return "no migration from version \(from) to \(from + 1)"
            case .stepFailed(let from, let message): return "migration from version \(from) failed: \(message)"
            }
        }
    }

    public struct Result: Equatable, Sendable {
        public var document: JSONValue
        /// The version of the document before migration.
        public var fromVersion: Int
        public var migrated: Bool { fromVersion != documentVersion }
        public var documentVersion: Int
    }

    /// Runs the steps from the document's `schemaVersion` up to
    /// `targetVersion` and sets `schemaVersion` to the target. A document
    /// already at the target is returned unchanged.
    public func migrate(_ document: JSONValue) throws(Failure) -> Result {
        guard case .object(var o) = document else { throw .notAnObject }
        guard let raw = o["schemaVersion"] else { throw .missingVersion }
        guard let version = ObjectReader.intValue(raw) else { throw .versionNotANumber }
        guard version >= 1 else { throw .invalidVersion(version) }
        guard version <= targetVersion else { throw .newerVersion(found: version, supported: targetVersion) }
        var current = version
        while current < targetVersion {
            guard let step = steps.first(where: { $0.from == current }) else { throw .missingStep(from: current) }
            do { try step.apply(&o) } catch { throw .stepFailed(from: current, message: "\(error)") }
            current += 1
            o["schemaVersion"] = .int(current)
        }
        return Result(document: .object(o), fromVersion: version, documentVersion: current)
    }
}
