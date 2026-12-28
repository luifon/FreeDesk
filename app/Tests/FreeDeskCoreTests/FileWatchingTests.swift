import Foundation
import Testing
@testable import FreeDeskCore

/// A temporary folder, removed afterwards.
final class TemporaryFolder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("freedesk-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// A counter that a watcher callback on another queue can change.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

/// Waits until `condition` is true, checking every 20 ms, for at most
/// `timeout` seconds. Returns whether it became true.
func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

/// Saves like an editor does: a temporary file renamed over the target.
func atomicWrite(_ text: String, to url: URL) throws {
    try Data(text.utf8).write(to: url, options: .atomic)
}

@Suite("File watching", .serialized)
struct FileWatcherTests {
    @Test("A write in place is reported")
    func inPlace() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        try Data("a".utf8).write(to: file)
        let counter = Counter()
        let watcher = FileWatcher(url: file, queue: DispatchQueue(label: "test")) { counter.increment() }
        watcher.start()
        await pause(0.1)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("b".utf8))
        try handle.close()
        #expect(await waitUntil { counter.count >= 1 })
        watcher.stop()
    }

    @Test("Atomic replaces are reported again and again (the watch re-arms)")
    func atomicReplace() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        try atomicWrite("1", to: file)
        let counter = Counter()
        let watcher = FileWatcher(url: file, queue: DispatchQueue(label: "test")) { counter.increment() }
        watcher.start()
        await pause(0.1)
        for n in 1...3 {
            try atomicWrite("v\(n)", to: file)
            #expect(await waitUntil { counter.count >= n }, "replace \(n) not reported")
            await pause(0.15)
        }
        // After the third replace, a write in place to the new file is seen too.
        let before = counter.count
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("x".utf8))
        try handle.close()
        #expect(await waitUntil { counter.count > before })
        watcher.stop()
    }

    @Test("Removal and creation are reported")
    func deleteAndCreate() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        try atomicWrite("1", to: file)
        let counter = Counter()
        let watcher = FileWatcher(url: file, queue: DispatchQueue(label: "test")) { counter.increment() }
        watcher.start()
        await pause(0.1)
        try FileManager.default.removeItem(at: file)
        #expect(await waitUntil { counter.count >= 1 })
        await pause(0.15)
        try Data("2".utf8).write(to: file)
        #expect(await waitUntil { counter.count >= 2 })
        watcher.stop()
    }

    @Test("Other files in the folder are not reported")
    func otherFiles() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        try atomicWrite("1", to: file)
        let counter = Counter()
        let watcher = FileWatcher(url: file, queue: DispatchQueue(label: "test")) { counter.increment() }
        watcher.start()
        await pause(0.1)
        try atomicWrite("x", to: dir.url.appendingPathComponent("layouts.json"))
        await pause(0.3)
        #expect(counter.count == 0)
        watcher.stop()
    }

    @Test("Nothing is reported after stop")
    func stop() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        try atomicWrite("1", to: file)
        let counter = Counter()
        let queue = DispatchQueue(label: "test")
        let watcher = FileWatcher(url: file, queue: queue) { counter.increment() }
        watcher.start()
        await pause(0.1)
        watcher.stop()
        queue.sync {}
        try atomicWrite("2", to: file)
        await pause(0.3)
        #expect(counter.count == 0)
    }
}

/// Runs a `DocumentStore` on its own queue and records each change.
final class StoreHarness: @unchecked Sendable {
    let queue = DispatchQueue(label: "store")
    let store: DocumentStore<FreeDeskConfig>
    private let lock = NSLock()
    private var _events: [(DocumentStore<FreeDeskConfig>.State, DocumentStore<FreeDeskConfig>.Origin)] = []

    init(directory: URL, migrator: ConfigMigrator = .standard) {
        store = DocumentStore(directory: directory, queue: queue, migrator: migrator)
        store.onChange = { [weak self] state, origin in
            guard let self else { return }
            self.lock.lock(); self._events.append((state, origin)); self.lock.unlock()
        }
    }

    var events: [(DocumentStore<FreeDeskConfig>.State, DocumentStore<FreeDeskConfig>.Origin)] {
        lock.lock(); defer { lock.unlock() }; return _events
    }
    var last: DocumentStore<FreeDeskConfig>.State? { events.last?.0 }

    func sync<T>(_ body: (DocumentStore<FreeDeskConfig>) throws -> T) rethrows -> T {
        try queue.sync { try body(store) }
    }
}

@Suite("Configuration store", .serialized)
struct DocumentStoreTests {
    @Test("A missing file is created with the defaults")
    func createsDefaults() throws {
        let dir = try TemporaryFolder()
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        let text = try String(contentsOf: dir.url.appendingPathComponent("config.json"), encoding: .utf8)
        #expect(text == FreeDeskConfig.defaults.fileText())
        #expect(h.last?.active == .defaults)
        h.sync { $0.stop() }
    }

    @Test("A Settings change is in the file at once; the watcher does not report it back")
    func updateWrites() async throws {
        let dir = try TemporaryFolder()
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        var c = FreeDeskConfig.defaults
        c.workspaces[0].name = "Deep work"
        let result = try h.sync { try $0.update(c, base: .defaults) }
        #expect(result == .saved)
        let text = try String(contentsOf: dir.url.appendingPathComponent("config.json"), encoding: .utf8)
        #expect(text.contains(#""name": "Deep work""#))
        await pause(0.3)
        #expect(h.events.map(\.1) == [.start, .update])
        h.sync { $0.stop() }
    }

    @Test("An invalid Settings value is not written")
    func updateInvalid() throws {
        let dir = try TemporaryFolder()
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        var c = FreeDeskConfig.defaults
        c.workspaces[1].name = "WORK"
        let result = try h.sync { try $0.update(c, base: .defaults) }
        guard case .invalid(let issues) = result else { Issue.record("not invalid: \(result)"); return }
        #expect(issues.map(\.path.description) == ["workspaces[1].name"])
        let text = try String(contentsOf: dir.url.appendingPathComponent("config.json"), encoding: .utf8)
        #expect(text == FreeDeskConfig.defaults.fileText())
        h.sync { $0.stop() }
    }

    @Test("A file edit becomes active; a broken edit keeps the last valid value and reports the line")
    func fileEdits() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }

        let edited = FreeDeskConfig.defaults.fileText().replacingOccurrences(of: #""name": "Personal""#, with: #""name": "Home""#)
        try atomicWrite(edited, to: file)
        #expect(await waitUntil { h.last?.active.workspaces[1].name == "Home" })
        #expect(h.events.last?.1 == .file)

        let broken = edited.replacingOccurrences(of: #""name": "Home","#, with: #""name": "Home""#)
        try atomicWrite(broken, to: file)
        #expect(await waitUntil { h.last?.fileIssues.isEmpty == false })
        let state = try #require(h.last)
        #expect(state.active.workspaces[1].name == "Home")
        #expect(state.fileText == broken)
        let brokenLine = broken.components(separatedBy: "\n").firstIndex { $0.contains(#""name": "Home""#) }! + 2
        #expect(state.fileIssues.first?.line == brokenLine)

        // Fixing the file clears the issues.
        try atomicWrite(edited.replacingOccurrences(of: "Home", with: "Life"), to: file)
        #expect(await waitUntil { h.last?.active.workspaces[1].name == "Life" })
        #expect(h.last?.fileIssues.isEmpty == true)
        h.sync { $0.stop() }
    }

    @Test("Start with an invalid file: defaults are active, the file is kept, issues are shown")
    func startInvalid() throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        try atomicWrite("{ broken", to: file)
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        #expect(h.last?.active == .defaults)
        #expect(h.last?.fileIssues.isEmpty == false)
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ broken")
        h.sync { $0.stop() }
    }

    @Test("Start with an older version: migrated, written, old text kept as a backup")
    func startMigrates() throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        let v1 = try exampleV1Text().replacingOccurrences(of: #""workspaces":"#, with: #""spaces":"#)
        try atomicWrite(v1, to: file)
        let h = StoreHarness(directory: dir.url, migrator: ConfigMigrationTests.dummy)
        try h.sync { try $0.start() }
        #expect(h.last?.migratedFrom == 1)
        #expect(h.last?.active.schemaVersion == 2)
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written.contains(#""schemaVersion": 2"#))
        #expect(written.contains(#""workspaces":"#))
        let backup = try String(contentsOf: dir.url.appendingPathComponent("config.json.v1.bak"), encoding: .utf8)
        #expect(backup == v1)
        h.sync { $0.stop() }
    }

    @Test("Retiring dictation backs up the exact v3 config and rewrites it once")
    func startRetiresDictation() throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        let original = try exampleText()
        var (legacy, _) = try JSONParser.parse(original)
        legacy["schemaVersion"] = .int(3)
        legacy["dictation"] = .object(JSONObject([("pt", .string("invalid shortcut"))]))
        guard case .array(var actions)? = legacy["quickActions"] else {
            Issue.record("missing example quick actions")
            return
        }
        actions.insert(.object(JSONObject([("label", .string("Portuguese")), ("builtIn", .string("dictate-pt"))])), at: 0)
        actions.append(.object(JSONObject([("label", .string("English")), ("builtIn", .string("dictate-en"))])))
        legacy["quickActions"] = .array(actions)
        let v3 = JSONPrinter.print(legacy)
        try atomicWrite(v3, to: file)

        let h = StoreHarness(directory: dir.url)
        defer { h.sync { $0.stop() } }
        try h.sync { try $0.start() }
        #expect(h.last?.migratedFrom == 3)
        #expect(h.last?.fileIssues.isEmpty == true)
        let expected = try #require(load(original).document)
        #expect(h.last?.active == expected)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
        let backup = dir.url.appendingPathComponent("config.json.v3.bak")
        #expect(try String(contentsOf: backup, encoding: .utf8) == v3)
        h.sync { $0.stop() }

        let restarted = StoreHarness(directory: dir.url)
        defer { restarted.sync { $0.stop() } }
        // An already-current file should not take the migration write path.
        restarted.store.fileOperations.write = { _, _ in
            Issue.record("current config should not be rewritten on start")
        }
        try restarted.sync { try $0.start() }
        #expect(restarted.last?.migratedFrom == nil)
        #expect(restarted.last?.fileIssues.isEmpty == true)
        #expect(restarted.last?.active == expected)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
        #expect(try String(contentsOf: backup, encoding: .utf8) == v3)
    }

    @Test("Removing the file keeps the last valid value and reports it")
    func removed() async throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent("config.json")
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        try FileManager.default.removeItem(at: file)
        #expect(await waitUntil { h.last?.fileIssues.isEmpty == false })
        #expect(h.last?.active == .defaults)
        // The next save from Settings creates the file again.
        _ = try h.sync { try $0.update(.defaults, base: .defaults) }
        #expect(FileManager.default.fileExists(atPath: file.path))
        h.sync { $0.stop() }
    }
}

/// Review findings 1, 2 and 7: the store never writes over changes it has not
/// read, never writes over a file with problems, and reports a migration only
/// when it was saved.
@Suite("Configuration store: concurrent edits and failed writes", .serialized)
struct DocumentStoreSafetyTests {
    static let file = "config.json"

    /// Writes `text` to the file inside the store's queue, then runs `body`
    /// in the same queue block, so no watcher callback can run in between.
    static func writeThenRun<T>(_ h: StoreHarness, _ dir: TemporaryFolder, _ text: String,
                                _ body: (DocumentStore<FreeDeskConfig>) throws -> T) throws -> T {
        try h.sync { store in
            try atomicWrite(text, to: dir.url.appendingPathComponent(file))
            return try body(store)
        }
    }

    @Test("Newer file bytes before a Settings save: different settings are merged, nothing is lost")
    func mergeDifferentSettings() throws {
        let dir = try TemporaryFolder()
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        let base = FreeDeskConfig.defaults

        // Another editor adds an instance rule…
        var theirs = base
        theirs.dock.instances = [InstanceRule(id: "research", label: "Research", bundleId: "com.google.Chrome",
                                              argumentContains: "--user-data-dir=/tmp/example")]
        // …while Settings renames a workspace, starting from `base`.
        var ours = base
        ours.workspaces[0].name = "Deep work"

        let result = try Self.writeThenRun(h, dir, theirs.fileText()) { try $0.update(ours, base: base) }
        var expected = theirs
        expected.workspaces[0].name = "Deep work"
        #expect(result == .merged(expected))
        let disk = DocumentLoader.load(FreeDeskConfig.self,
                                       text: try String(contentsOf: dir.url.appendingPathComponent(Self.file), encoding: .utf8))
        #expect(disk.document == expected)
        h.sync { $0.stop() }
    }

    @Test("Newer file bytes that change the same setting: conflict, the file's value is kept")
    func conflictSameSetting() throws {
        let dir = try TemporaryFolder()
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        let base = FreeDeskConfig.defaults
        var theirs = base
        theirs.workspaces[0].name = "From the editor"
        var ours = base
        ours.workspaces[0].name = "From Settings"

        let result = try Self.writeThenRun(h, dir, theirs.fileText()) { try $0.update(ours, base: base) }
        #expect(result == .conflict([JSONPath("workspaces[0].name")]))
        let text = try String(contentsOf: dir.url.appendingPathComponent(Self.file), encoding: .utf8)
        #expect(text == theirs.fileText())
        #expect(h.last?.active == theirs)
        // Forcing writes the Settings value (the operator chose it).
        #expect(try h.sync { try $0.update(ours, base: base, force: true) } == .saved)
        #expect(try String(contentsOf: dir.url.appendingPathComponent(Self.file), encoding: .utf8) == ours.fileText())
        h.sync { $0.stop() }
    }

    @Test("A file with problems is not overwritten by a normal save")
    func blockedWhileFileHasProblems() throws {
        let dir = try TemporaryFolder()
        let h = StoreHarness(directory: dir.url)
        try h.sync { try $0.start() }
        let broken = FreeDeskConfig.defaults.fileText().replacingOccurrences(of: #""name": "Work","#, with: #""name": "Work""#)
        var ours = FreeDeskConfig.defaults
        ours.widgets.focus.focus = 50

        // Unread broken bytes, then a save: refused.
        let first = try Self.writeThenRun(h, dir, broken) { try $0.update(ours, base: .defaults) }
        guard case .fileHasProblems(let issues) = first else { Issue.record("not refused: \(first)"); return }
        #expect(issues.first?.line != nil)
        // The broken file already read: still refused.
        guard case .fileHasProblems = try h.sync({ try $0.update(ours, base: .defaults) }) else {
            Issue.record("second save not refused"); return
        }
        #expect(try String(contentsOf: dir.url.appendingPathComponent(Self.file), encoding: .utf8) == broken)
        h.sync { $0.stop() }
    }

    @Test("Layouts: deleting a layout does not replace a broken layouts.json")
    func layoutsBlocked() throws {
        let dir = try TemporaryFolder()
        let queue = DispatchQueue(label: "layouts")
        let store = DocumentStore<SavedLayouts>(directory: dir.url, queue: queue)
        var saved = SavedLayouts()
        saved.set(WorkspaceLayout(workspace: "work", savedAt: "2026-12-04T09:00:00Z", windows: []))
        saved.set(WorkspaceLayout(workspace: "personal", savedAt: "2026-12-04T09:00:00Z", windows: []))
        try queue.sync {
            try store.start()
            #expect(try store.update(saved, base: SavedLayouts()) == .saved)
        }
        let url = dir.url.appendingPathComponent("layouts.json")
        let broken = saved.fileText().replacingOccurrences(of: #""savedAt": "2026-12-04T09:00:00Z""#, with: #""savedAt": 2026"#)
        let result = try queue.sync { () throws -> DocumentStore<SavedLayouts>.UpdateResult in
            try atomicWrite(broken, to: url)
            var fewer = saved
            fewer.remove(workspace: "personal")
            return try store.update(fewer, base: saved)
        }
        guard case .fileHasProblems = result else { Issue.record("not refused: \(result)"); return }
        #expect(try String(contentsOf: url, encoding: .utf8) == broken)
        queue.sync { store.stop() }
    }

    struct WriteFailure: Error, CustomStringConvertible {
        var description: String { "simulated write failure" }
    }

    @Test("Migration: a failed backup leaves the original file and reports it")
    func migrationBackupFails() throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent(Self.file)
        let v1 = try exampleV1Text().replacingOccurrences(of: #""workspaces":"#, with: #""spaces":"#)
        try atomicWrite(v1, to: file)
        let h = StoreHarness(directory: dir.url, migrator: ConfigMigrationTests.dummy)
        h.store.fileOperations.write = { data, url in
            if url.lastPathComponent.hasSuffix(".bak") { throw WriteFailure() }
            try data.write(to: url)
        }
        try h.sync { try $0.start() }
        #expect(try String(contentsOf: file, encoding: .utf8) == v1)
        #expect(h.last?.migratedFrom == nil)
        #expect(h.last?.fileIssues.first?.message.contains("cannot keep a copy of the version 1 file") == true)
        // The migrated values are in use; a normal save is refused.
        #expect(h.last?.active.schemaVersion == 2)
        guard case .fileHasProblems = try h.sync({ try $0.update(h.last!.active, base: h.last!.active) }) else {
            Issue.record("save not refused"); return
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == v1)
        h.sync { $0.stop() }
    }

    @Test("Migration: a failed replacement keeps the backup and the original, and reports it")
    func migrationReplaceFails() throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent(Self.file)
        let v1 = try exampleV1Text().replacingOccurrences(of: #""workspaces":"#, with: #""spaces":"#)
        try atomicWrite(v1, to: file)
        let h = StoreHarness(directory: dir.url, migrator: ConfigMigrationTests.dummy)
        h.store.fileOperations.rename = { _, _ in throw WriteFailure() }
        try h.sync { try $0.start() }
        #expect(try String(contentsOf: file, encoding: .utf8) == v1)
        #expect(try String(contentsOf: dir.url.appendingPathComponent("config.json.v1.bak"), encoding: .utf8) == v1)
        #expect(h.last?.migratedFrom == nil)
        #expect(h.last?.fileText == v1)
        #expect(h.last?.fileIssues.first?.message.contains("cannot write the migrated file") == true)
        h.sync { $0.stop() }
    }

    @Test("Migration: an existing backup is never replaced")
    func backupNotReplaced() throws {
        let dir = try TemporaryFolder()
        let file = dir.url.appendingPathComponent(Self.file)
        try FileManager.default.createDirectory(at: dir.url.appendingPathComponent("config.json.v1.bak"),
                                                withIntermediateDirectories: true)
        let v1 = try exampleV1Text().replacingOccurrences(of: #""workspaces":"#, with: #""spaces":"#)
        try atomicWrite(v1, to: file)
        let h = StoreHarness(directory: dir.url, migrator: ConfigMigrationTests.dummy)
        try h.sync { try $0.start() }
        #expect(h.last?.migratedFrom == 1)
        #expect(try String(contentsOf: dir.url.appendingPathComponent("config.json.v1.2.bak"), encoding: .utf8) == v1)
        h.sync { $0.stop() }
    }
}
