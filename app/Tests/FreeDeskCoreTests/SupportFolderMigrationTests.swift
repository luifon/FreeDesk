import Foundation
import Testing
@testable import FreeDeskCore

/// Each test gets its own temporary home folder, removed afterwards.
private struct TemporaryHome: ~Copyable {
    let url: URL
    let paths: FreeDeskPaths

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("freedesk-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        paths = FreeDeskPaths(home: url)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func read(_ file: URL) throws -> String {
        String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }
}

@Suite("Support folder migration")
struct SupportFolderMigrationTests {
    @Test("Paths: FreeDesk folder and legacy folder under Application Support")
    func paths() {
        let p = FreeDeskPaths(home: URL(fileURLWithPath: "/var/empty/home", isDirectory: true))
        #expect(p.supportDirectory.path == "/var/empty/home/Library/Application Support/FreeDesk")
        #expect(p.legacyDirectory.path == "/var/empty/home/Library/Application Support/NotchWidget")
        #expect(p.weatherConfig.deletingLastPathComponent() == p.supportDirectory)
        #expect(p.widgetsDirectory.deletingLastPathComponent() == p.supportDirectory)
        #expect(p.widgetOutbox("news").lastPathComponent == "news.actions.jsonl")
    }

    @Test("No legacy folder (new machine): nothing copied, FreeDesk folder created")
    func noLegacyFolder() throws {
        let home = try TemporaryHome()
        let outcome = try SupportFolderMigration.run(paths: home.paths)
        #expect(outcome == .init(absent: ["weather-config.json"]))
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: home.paths.supportDirectory.path,
                                               isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        #expect(!FileManager.default.fileExists(atPath: home.paths.legacyDirectory.path))
    }

    @Test("Legacy file present: copied, and the legacy file stays for the fallback app")
    func copiesAndKeepsSource() throws {
        let home = try TemporaryHome()
        let legacy = home.paths.legacyDirectory.appendingPathComponent("weather-config.json")
        try home.write(#"{"latitude":1,"longitude":2,"place":"Example"}"#, to: legacy)

        let outcome = try SupportFolderMigration.run(paths: home.paths)

        #expect(outcome == .init(copied: ["weather-config.json"]))
        #expect(try home.read(home.paths.weatherConfig) == #"{"latitude":1,"longitude":2,"place":"Example"}"#)
        #expect(FileManager.default.fileExists(atPath: legacy.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: home.paths.supportDirectory.path)
        #expect(Set(leftovers) == ["weather-config.json", SupportFolderMigration.recordFileName])
    }

    @Test("FreeDesk file already present: never overwritten")
    func keepsExistingTarget() throws {
        let home = try TemporaryHome()
        try home.write("legacy", to: home.paths.legacyDirectory.appendingPathComponent("weather-config.json"))
        try home.write("current", to: home.paths.weatherConfig)

        let outcome = try SupportFolderMigration.run(paths: home.paths)

        #expect(outcome == .init(alreadyPresent: ["weather-config.json"]))
        #expect(try home.read(home.paths.weatherConfig) == "current")
    }

    @Test("Second run after a copy does nothing")
    func secondRunIsNoOp() throws {
        let home = try TemporaryHome()
        try home.write("legacy", to: home.paths.legacyDirectory.appendingPathComponent("weather-config.json"))
        try SupportFolderMigration.run(paths: home.paths)
        try home.write("edited in FreeDesk", to: home.paths.weatherConfig)

        let outcome = try SupportFolderMigration.run(paths: home.paths)

        #expect(outcome == .init(alreadyMigrated: ["weather-config.json"]))
        #expect(try home.read(home.paths.weatherConfig) == "edited in FreeDesk")
    }

    @Test("Migrated file deleted by the operator: not copied back")
    func deletedTargetStaysDeleted() throws {
        let home = try TemporaryHome()
        try home.write("legacy", to: home.paths.legacyDirectory.appendingPathComponent("weather-config.json"))
        try SupportFolderMigration.run(paths: home.paths)
        try FileManager.default.removeItem(at: home.paths.weatherConfig)

        let outcome = try SupportFolderMigration.run(paths: home.paths)

        #expect(outcome == .init(alreadyMigrated: ["weather-config.json"]))
        #expect(!FileManager.default.fileExists(atPath: home.paths.weatherConfig.path))
    }

    @Test("File present before the record existed: recorded, then not copied back after deletion")
    func presentFileIsRecorded() throws {
        let home = try TemporaryHome()
        try home.write("legacy", to: home.paths.legacyDirectory.appendingPathComponent("weather-config.json"))
        try home.write("current", to: home.paths.weatherConfig)
        #expect(try SupportFolderMigration.run(paths: home.paths) == .init(alreadyPresent: ["weather-config.json"]))
        try FileManager.default.removeItem(at: home.paths.weatherConfig)

        #expect(try SupportFolderMigration.run(paths: home.paths) == .init(alreadyMigrated: ["weather-config.json"]))
        #expect(!FileManager.default.fileExists(atPath: home.paths.weatherConfig.path))
    }

    @Test("Unreadable record: counts as empty, still never overwrites, and is rewritten")
    func unreadableRecord() throws {
        let home = try TemporaryHome()
        let record = home.paths.supportDirectory.appendingPathComponent(SupportFolderMigration.recordFileName)
        try home.write("legacy", to: home.paths.legacyDirectory.appendingPathComponent("weather-config.json"))
        try home.write("current", to: home.paths.weatherConfig)
        try home.write("not json", to: record)

        #expect(try SupportFolderMigration.run(paths: home.paths) == .init(alreadyPresent: ["weather-config.json"]))
        #expect(try home.read(home.paths.weatherConfig) == "current")
        #expect(SupportFolderMigration.readRecord(at: record).migrated == ["weather-config.json"])
    }

    @Test("Producer-owned legacy files are not copied")
    func leavesProducerFiles() throws {
        let home = try TemporaryHome()
        for name in ["news.json", "news-votes.json", "news-opens.json", "finance.json", "agents.json"] {
            try home.write("{}", to: home.paths.legacyDirectory.appendingPathComponent(name))
        }
        try SupportFolderMigration.run(paths: home.paths)
        let contents = try FileManager.default.contentsOfDirectory(atPath: home.paths.supportDirectory.path)
        #expect(contents.isEmpty)
    }
}
