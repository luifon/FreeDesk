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

    /// The migrator for this FreeDesk. A change to the schema adds a step here
    /// and raises `FreeDeskConfig.currentSchemaVersion`.
    public static let standard = ConfigMigrator(targetVersion: FreeDeskConfig.currentSchemaVersion,
                                                steps: [.notchPagesBecomeWidgets])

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

extension ConfigMigration {
    /// Version 1 → 2. In version 1 the notch pages `news`, `weather` and
    /// `finance` were fixed pages that read their own files. From version 2
    /// they are file-fed widgets: each page that version 1 listed gets a
    /// `widgets.custom` entry `{ "id": "<page>", "file": "<page>.widget.json",
    /// "surfaces": ["notch"] }`, unless an entry with that id exists (then
    /// `notch` is added to its surfaces). `notch.pages` is written out,
    /// because the default list changed (version 1: all four pages; version
    /// 2: `meetings` only).
    public static let notchPagesBecomeWidgets = ConfigMigration(
        from: 1, summary: "notch pages news, weather and finance become file-fed widgets"
    ) { doc in
        let movedPages = ["news", "weather", "finance"]
        var notch: JSONObject
        switch doc["notch"] {
        case .object(let o)?: notch = o
        case nil: notch = JSONObject()
        default: return   // a wrong type is reported when the document is read
        }
        let pages: [String]
        switch notch["pages"] {
        case .array(let items)?:
            pages = items.compactMap { if case .string(let s) = $0 { s } else { nil } }
        case nil:
            pages = ["meetings"] + movedPages
            notch["pages"] = .array(pages.map { .string($0) })
            doc["notch"] = .object(notch)
        default: return
        }

        var widgets: JSONObject
        switch doc["widgets"] {
        case .object(let o)?: widgets = o
        case nil: widgets = JSONObject()
        default: return
        }
        var custom: [JSONValue]
        switch widgets["custom"] {
        case .array(let items)?: custom = items
        case nil: custom = []
        default: return
        }
        for page in movedPages where pages.contains(page) {
            if let i = custom.firstIndex(where: { $0["id"] == .string(page) }) {
                guard case .object(var entry) = custom[i] else { continue }
                var surfaces: [JSONValue]
                if case .array(let s)? = entry["surfaces"] { surfaces = s } else { surfaces = [.string("dock")] }
                if !surfaces.contains(.string("notch")) { surfaces.append(.string("notch")) }
                entry["surfaces"] = .array(surfaces)
                custom[i] = .object(entry)
            } else {
                custom.append(.object(JSONObject([
                    ("id", .string(page)), ("file", .string("\(page).widget.json")),
                    ("surfaces", .array([.string("notch")])),
                ])))
            }
        }
        widgets["custom"] = .array(custom)
        doc["widgets"] = .object(widgets)
    }
}
