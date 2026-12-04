import Foundation

/// Copies FreeDesk's own runtime files from the legacy folder
/// (`Application Support/NotchWidget/`) to the FreeDesk folder on start.
///
/// The step copies and does not move: the fallback copy of the earlier notch
/// app (started by "Turn off FreeDesk") still reads the legacy folder, so the
/// legacy file must stay where it is.
///
/// The FreeDesk folder holds a record of the files already migrated
/// (`recordFileName`). The record, not the presence of the file, decides
/// whether a file is migrated: when the operator deletes a migrated file to
/// reset it, the next start does not copy the legacy file back.
///
/// Rules, per file:
/// - The record lists the file: do nothing, also when the file is gone.
/// - The FreeDesk folder already has the file: never overwrite it; add it to
///   the record.
/// - The legacy folder has no such file (for example on a new machine): do
///   nothing and do not record it.
/// - Otherwise copy it to a temporary name in the FreeDesk folder, rename it
///   into place (an interrupted copy never leaves a partial file under the
///   final name), and add it to the record.
///
/// An unreadable record counts as empty. The existence check above still
/// prevents an overwrite, and the next write replaces the record.
public enum SupportFolderMigration {
    /// Files that belong to FreeDesk itself. The news and finance files are
    /// not in this list because external producers own them (see
    /// `FreeDeskPaths`). The agents files are removed in P7 and not copied.
    public static let ownedFiles = ["weather-config.json"]

    /// Name of the record in the FreeDesk folder.
    public static let recordFileName = ".legacy-migration.json"

    struct Record: Codable, Equatable {
        var migrated: [String]
    }

    public struct Outcome: Equatable, Sendable {
        /// Files copied in this run.
        public var copied: [String] = []
        /// Files left alone because the FreeDesk folder already had them.
        public var alreadyPresent: [String] = []
        /// Files the record lists from an earlier run.
        public var alreadyMigrated: [String] = []
        /// Files the legacy folder does not have.
        public var absent: [String] = []

        public init(copied: [String] = [], alreadyPresent: [String] = [],
                    alreadyMigrated: [String] = [], absent: [String] = []) {
            self.copied = copied
            self.alreadyPresent = alreadyPresent
            self.alreadyMigrated = alreadyMigrated
            self.absent = absent
        }
    }

    /// Creates the FreeDesk folder when it is missing, then applies the rules
    /// above to each name in `files`.
    @discardableResult
    public static func run(paths: FreeDeskPaths,
                           files: [String] = ownedFiles,
                           fileManager: FileManager = .default) throws -> Outcome {
        try fileManager.createDirectory(at: paths.supportDirectory, withIntermediateDirectories: true)
        let recordURL = paths.supportDirectory.appendingPathComponent(recordFileName)
        var record = readRecord(at: recordURL)
        let recordedBefore = record
        var outcome = Outcome()
        for name in files {
            if record.migrated.contains(name) {
                outcome.alreadyMigrated.append(name)
                continue
            }
            let target = paths.supportDirectory.appendingPathComponent(name)
            let source = paths.legacyDirectory.appendingPathComponent(name)
            if fileManager.fileExists(atPath: target.path) {
                outcome.alreadyPresent.append(name)
                record.migrated.append(name)
                continue
            }
            guard fileManager.fileExists(atPath: source.path) else {
                outcome.absent.append(name)
                continue
            }
            let temporary = paths.supportDirectory
                .appendingPathComponent(".\(name).migrating-\(UUID().uuidString)")
            do {
                try fileManager.copyItem(at: source, to: temporary)
                try fileManager.moveItem(at: temporary, to: target)
            } catch {
                try? fileManager.removeItem(at: temporary)
                throw error
            }
            outcome.copied.append(name)
            record.migrated.append(name)
        }
        if record != recordedBefore {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(record).write(to: recordURL, options: .atomic)
        }
        return outcome
    }

    static func readRecord(at url: URL) -> Record {
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(Record.self, from: data) else {
            return Record(migrated: [])
        }
        return record
    }
}
