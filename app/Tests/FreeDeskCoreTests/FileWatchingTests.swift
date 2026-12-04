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
        let issues = try h.sync { try $0.update(c) }
        #expect(issues.isEmpty)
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
        let issues = try h.sync { try $0.update(c) }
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
        let v1 = try exampleText().replacingOccurrences(of: #""workspaces":"#, with: #""spaces":"#)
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
        _ = try h.sync { try $0.update(.defaults) }
        #expect(FileManager.default.fileExists(atPath: file.path))
        h.sync { $0.stop() }
    }
}
