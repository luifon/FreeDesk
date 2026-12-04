import Foundation
import Testing
@testable import FreeDeskCore

private final class MemoryStore: PreferenceStore {
    var values: [String: PreferenceValue]
    init(_ values: [String: PreferenceValue] = [:]) { self.values = values }
    func value(forKey key: String) -> PreferenceValue? { values[key] }
    func setValue(_ value: PreferenceValue?, forKey key: String) { values[key] = value }
    func synchronize() {}
}

private final class CountingRestarter: DockRestarter {
    var count = 0
    func restartDock() { count += 1 }
}

private func tempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-macdock-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("macOS Dock backup and restore")
struct MacDockSettingsTests {
    @Test("Absent keys are recorded as absent and deleted again on restore")
    func absentKeys() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore()
        let restarter = CountingRestarter()
        let s = MacDockSettings(supportDirectory: dir, store: store, restarter: restarter)

        try s.hide(ownerPid: 42)
        #expect(store.values["autohide"] == .bool(true))
        #expect(store.values["autohide-delay"] == .double(1000))
        #expect(store.values["autohide-time-modifier"] == nil)
        #expect(restarter.count == 1)
        let backup = try #require(try s.readBackup())
        #expect(backup.ownerPid == 42)
        #expect(backup.entries.map(\.key) == MacDockSettings.savedKeys)
        #expect(backup.entries.allSatisfy { $0.value == nil })

        #expect(try s.restore())
        #expect(store.values.isEmpty)
        #expect(!s.hasBackup)
        #expect(restarter.count == 2)
    }

    @Test("Present values are restored with their types")
    func presentKeys() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let original: [String: PreferenceValue] = ["autohide": .bool(false), "autohide-delay": .double(0.2),
                                                   "autohide-time-modifier": .double(0.5), "orientation": .string("left")]
        let store = MemoryStore(original)
        let s = MacDockSettings(supportDirectory: dir, store: store, restarter: CountingRestarter())
        try s.hide(ownerPid: 1)
        #expect(store.values["orientation"] == .string("left"))
        try s.restore()
        #expect(store.values == original)
    }

    @Test("A second hide keeps the first backup and does not restart the Dock again")
    func hideTwice() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(["autohide": .bool(false)])
        let restarter = CountingRestarter()
        let s = MacDockSettings(supportDirectory: dir, store: store, restarter: restarter)
        try s.hide(ownerPid: 1)
        try s.hide(ownerPid: 2)
        #expect(restarter.count == 1)
        #expect(try s.readBackup()?.ownerPid == 1)
        #expect(try s.readBackup()?.value(forKey: "autohide") == .bool(false))
    }

    @Test("A change made outside FreeDesk is undone; the backup keeps the earlier values")
    func reapply() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore()
        let s = MacDockSettings(supportDirectory: dir, store: store, restarter: CountingRestarter())
        try s.hide(ownerPid: 1)
        #expect(try s.reapplyIfChanged(ownerPid: 1) == false)
        store.values["autohide"] = .bool(false)          // ⌥⌘D
        #expect(!s.isHidden())
        #expect(try s.reapplyIfChanged(ownerPid: 1) == true)
        #expect(s.isHidden())
        try s.restore()
        #expect(store.values.isEmpty)
    }

    @Test("An integer delay of 1000 counts as FreeDesk's value")
    func integerDelay() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(["autohide": .bool(true), "autohide-delay": .int(1000)])
        let s = MacDockSettings(supportDirectory: dir, store: store, restarter: CountingRestarter())
        #expect(s.isHidden())
    }

    @Test("FreeDesk's values without a backup are recorded as the macOS defaults")
    func lostBackup() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(["autohide": .bool(true), "autohide-delay": .double(1000),
                                 "autohide-time-modifier": .double(0.3)])
        let restarter = CountingRestarter()
        let s = MacDockSettings(supportDirectory: dir, store: store, restarter: restarter)
        try s.hide(ownerPid: 1)
        #expect(restarter.count == 0)
        try s.restore()
        #expect(store.values == ["autohide-time-modifier": .double(0.3)])
    }

    @Test("Restore without a backup does nothing")
    func restoreWithoutBackup() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(["autohide": .bool(true)])
        let restarter = CountingRestarter()
        let s = MacDockSettings(supportDirectory: dir, store: store, restarter: restarter)
        #expect(try s.restore() == false)
        #expect(store.values == ["autohide": .bool(true)])
        #expect(restarter.count == 0)
    }

    @Test("A leftover backup from a run that ended without restoring is restored before the next hide")
    func leftover() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(["autohide-delay": .double(0.1)])
        let first = MacDockSettings(supportDirectory: dir, store: store, restarter: CountingRestarter())
        try first.hide(ownerPid: 1)
        // Both processes killed: nothing restored. The next start:
        let next = MacDockSettings(supportDirectory: dir, store: store, restarter: CountingRestarter())
        #expect(next.hasBackup)
        try next.restore()
        #expect(store.values == ["autohide-delay": .double(0.1)])
        try next.hide(ownerPid: 2)
        #expect(try next.readBackup()?.value(forKey: "autohide-delay") == .double(0.1))
    }

    @Test("Values from CFPreferences keep their types")
    func propertyListConversion() {
        #expect(PreferenceValue(propertyList: kCFBooleanTrue as Any) == .bool(true))
        #expect(PreferenceValue(propertyList: NSNumber(value: 1000)) == .int(1000))
        #expect(PreferenceValue(propertyList: NSNumber(value: 0.5)) == .double(0.5))
        #expect(PreferenceValue(propertyList: "x") == .string("x"))
    }

    @Test("Only one holder of the lock at a time")
    func lock() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(MacDockSettings.lockFileName)
        let a = FileLock(url: url)
        let b = FileLock(url: url)
        #expect(a.tryLock())
        #expect(!b.tryLock())
        a.unlock()
        #expect(b.tryLock())
        b.unlock()
    }
}
