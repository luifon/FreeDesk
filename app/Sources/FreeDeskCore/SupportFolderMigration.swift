import Foundation

/// Copies FreeDesk's own runtime files from the legacy folder
/// (`Application Support/NotchWidget/`) to the FreeDesk folder on start.
///
/// The step copies and does not move: the fallback copy of the earlier notch
/// app (started by "Turn off FreeDesk") still reads the legacy folder, so the
/// legacy file must stay where it is.
///
/// Rules, per file:
/// - The FreeDesk folder already has the file: do nothing. A file there is
///   newer than or equal to the legacy one, so it is never overwritten.
///   This also makes the step run only once per file.
/// - The legacy folder has no such file (for example on a new machine): do
///   nothing.
/// - Otherwise copy it to a temporary name in the FreeDesk folder, then rename
///   it into place, so an interrupted copy never leaves a partial file under
///   the final name.
public enum SupportFolderMigration {
    /// Files that belong to FreeDesk itself. The news and finance files are
    /// not in this list because external producers own them (see
    /// `FreeDeskPaths`). The agents files are removed in P7 and not copied.
    public static let ownedFiles = ["weather-config.json"]

    public struct Outcome: Equatable, Sendable {
        /// Files copied in this run.
        public var copied: [String] = []
        /// Files left alone because the FreeDesk folder already had them.
        public var alreadyPresent: [String] = []
        /// Files the legacy folder does not have.
        public var absent: [String] = []

        public init(copied: [String] = [], alreadyPresent: [String] = [], absent: [String] = []) {
            self.copied = copied
            self.alreadyPresent = alreadyPresent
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
        var outcome = Outcome()
        for name in files {
            let target = paths.supportDirectory.appendingPathComponent(name)
            let source = paths.legacyDirectory.appendingPathComponent(name)
            if fileManager.fileExists(atPath: target.path) {
                outcome.alreadyPresent.append(name)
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
        }
        return outcome
    }
}
