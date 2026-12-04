import Foundation
import Testing
@testable import FreeDeskCore

private final class MemoryStore: PreferenceStore {
    var values: [String: PreferenceValue]
    var failSync = false
    var dropWrites = false
    init(_ values: [String: PreferenceValue] = [:]) { self.values = values }
    func value(forKey key: String) -> PreferenceValue? { values[key] }
    func setValue(_ value: PreferenceValue?, forKey key: String) { if !dropWrites { values[key] = value } }
    func synchronize() -> Bool { !failSync }
}

private func tempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-shots-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func file(_ name: String, inode: UInt64, created: TimeInterval = 0, size: Int64 = 100,
                  modified: TimeInterval? = nil) -> ScreenshotFile {
    ScreenshotFile(name: name, identity: ScreenshotIdentity(inode: inode, created: t0.timeIntervalSince1970 + created),
                   size: size, modified: Date(timeIntervalSince1970: t0.timeIntervalSince1970 + (modified ?? created)))
}

@Suite("Screenshots: macOS settings backup and restore")
struct ScreenCaptureSettingsTests {
    @Test("Apply saves the absent keys, sets the folder and preview off; restore deletes them again")
    func applyAndRestoreAbsent() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(["target-screenshot": .string("file")])
        let s = ScreenCaptureSettings(supportDirectory: dir, store: store)

        #expect(try s.apply(folder: "/tmp/example-home/Pictures/Screenshots", ownerPid: 7))
        #expect(store.values["location-screenshot"] == .string("/tmp/example-home/Pictures/Screenshots"))
        #expect(store.values["location"] == .string("/tmp/example-home/Pictures/Screenshots"))
        #expect(store.values["show-thumbnail"] == .bool(false))
        #expect(s.isApplied(folder: "/tmp/example-home/Pictures/Screenshots"))
        let backup = try #require(try s.readBackup())
        #expect(backup.entries.map(\.key) == ScreenCaptureSettings.savedKeys)
        #expect(backup.entries.allSatisfy { $0.value == nil })
        #expect(backup.ownerPid == 7)

        #expect(try s.restore())
        #expect(store.values == ["target-screenshot": .string("file")])
        #expect(!s.hasBackup)
        #expect(try s.restore() == false)
    }

    @Test("Earlier values are restored exactly, and a second apply keeps the first backup")
    func restoresEarlierValues() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let earlier: [String: PreferenceValue] = ["location": .string("/tmp/example-home/Desktop/Shots"), "show-thumbnail": .bool(true)]
        let store = MemoryStore(earlier)
        let s = ScreenCaptureSettings(supportDirectory: dir, store: store)
        try s.apply(folder: "/tmp/a", ownerPid: 1)
        // A folder change in Settings: the backup still holds the values
        // from before FreeDesk.
        #expect(try s.apply(folder: "/tmp/b", ownerPid: 1))
        #expect(store.values["location-screenshot"] == .string("/tmp/b"))
        #expect(try s.apply(folder: "/tmp/b", ownerPid: 1) == false)
        try s.restore()
        #expect(store.values == earlier)
    }

    @Test("A failed write keeps the backup and reports the key")
    func failedWrite() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore()
        let s = ScreenCaptureSettings(supportDirectory: dir, store: store)
        store.dropWrites = true
        #expect(throws: ScreenCaptureError.notVerified(key: "location-screenshot", expected: "\"/tmp/a\"", actual: "not set")) {
            try s.apply(folder: "/tmp/a", ownerPid: 1)
        }
        #expect(s.hasBackup)
        store.dropWrites = false
        store.failSync = true
        #expect(throws: ScreenCaptureError.syncFailed) { try s.apply(folder: "/tmp/a", ownerPid: 1) }
        #expect(s.hasBackup)
    }

    @Test("A damaged backup is kept and not used")
    func damagedBackup() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore()
        let s = ScreenCaptureSettings(supportDirectory: dir, store: store)
        try Data("{\"format\": 2, \"entries\": [{\"key\": \"location\", \"present\": false}]}".utf8).write(to: s.backupURL)
        #expect(throws: ScreenCaptureError.self) { try s.restore() }
        #expect(throws: ScreenCaptureError.self) { try s.apply(folder: "/tmp/a", ownerPid: 1) }
        #expect(s.hasBackup)
        #expect(store.values.isEmpty)
        try Data("not json".utf8).write(to: s.backupURL)
        #expect(throws: ScreenCaptureError.self) { try s.restore() }
    }

    @Test("The backup file is format 2, which freedesk-off reads with plutil")
    func backupFormat() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = ScreenCaptureSettings(supportDirectory: dir, store: MemoryStore(["show-thumbnail": .bool(true)]))
        try s.apply(folder: "/tmp/a", ownerPid: 1)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: s.backupURL)) as? [String: Any])
        #expect(object["format"] as? Int == 2)
        let entries = try #require(object["entries"] as? [[String: Any]])
        let thumb = try #require(entries.first { $0["key"] as? String == "show-thumbnail" })
        #expect(thumb["present"] as? Bool == true)
        #expect(thumb["type"] as? String == "bool")
        let location = try #require(entries.first { $0["key"] as? String == "location" })
        #expect(location["present"] as? Bool == false)
    }

    @Test("Folder paths: ~ is expanded, a missing folder is made, a file is refused")
    func folders() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ScreenCaptureSettings.expand("~/Pictures/Screenshots/", home: "/tmp/example-home") == "/tmp/example-home/Pictures/Screenshots")
        #expect(ScreenCaptureSettings.expand("~", home: "/tmp/example-home") == "/tmp/example-home")
        let made = try ScreenCaptureSettings.prepareFolder("~/Pictures/Screenshots", home: dir.path)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: made, isDirectory: &isDir) && isDir.boolValue)
        let filePath = dir.appendingPathComponent("plain").path
        FileManager.default.createFile(atPath: filePath, contents: Data())
        #expect(throws: ScreenCaptureError.self) { try ScreenCaptureSettings.prepareFolder(filePath) }
    }
}

@Suite("Screenshots: folder listing and clipboard decisions")
struct ScreenshotTrackerTests {
    @Test("Only visible image files are listed; the hidden file macOS writes first is not")
    func names() {
        #expect(ScreenshotFolder.isImageName("Screenshot 2026-12-04 at 05.15.34.png"))
        #expect(ScreenshotFolder.isImageName("Shot.JPG"))
        #expect(ScreenshotFolder.isImageName("a.pdf"))
        #expect(!ScreenshotFolder.isImageName("..Screenshot 2026-12-04 at 05.15.34.png-YFDZhC"))
        #expect(!ScreenshotFolder.isImageName(".hidden.png"))
        #expect(!ScreenshotFolder.isImageName("Screen Recording 2026-12-04.mov"))
        #expect(!ScreenshotFolder.isImageName("notes.txt"))
        #expect(!ScreenshotFolder.isImageName("png"))
    }

    @Test("Scanning a real folder: images only, inode and creation time read")
    func scan() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("a.png").path, contents: Data([1, 2, 3]))
        FileManager.default.createFile(atPath: dir.appendingPathComponent(".b.png").path, contents: Data([1]))
        FileManager.default.createFile(atPath: dir.appendingPathComponent("c.txt").path, contents: Data([1]))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("d.png"), withIntermediateDirectories: false)
        let files = try ScreenshotFolder.scan(dir)
        #expect(files.map(\.name) == ["a.png"])
        #expect(files[0].size == 3)
        #expect(files[0].identity.inode > 0)
        #expect(abs(files[0].created.timeIntervalSinceNow) < 60)
    }

    @Test("A new file is copied once it is completely written, exactly once")
    func copiedOnceWhenStable() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        let growing = file("s.png", inode: 1, created: 10, size: 10, modified: 10)
        var u = t.update([growing], now: t0 + 10.0)
        #expect(u.ready.isEmpty && u.waiting)
        let grown = file("s.png", inode: 1, created: 10, size: 900, modified: 10.05)
        u = t.update([grown], now: t0 + 10.15)
        #expect(u.ready.isEmpty && u.waiting)
        u = t.update([grown], now: t0 + 10.3)
        #expect(u.ready == [grown])
        #expect(u.clipboard == [grown])
        #expect(!u.waiting)
        u = t.update([grown], now: t0 + 11)
        #expect(u.ready.isEmpty && u.clipboard == nil)
    }

    @Test("An empty file is not copied until it has content")
    func emptyFileWaits() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        let empty = file("s.png", inode: 1, created: 1, size: 0)
        _ = t.update([empty], now: t0 + 1)
        let u = t.update([empty], now: t0 + 2)
        #expect(u.ready.isEmpty && u.waiting)
    }

    @Test("Files present when watching starts, and old files moved in, are never copied")
    func existingNotCopied() {
        let old = file("old.png", inode: 1, created: -100)
        var t = ScreenshotTracker(existing: [old], startedAt: t0)
        let movedIn = file("moved.png", inode: 2, created: -3600)
        _ = t.update([old, movedIn], now: t0 + 5)
        let u = t.update([old, movedIn], now: t0 + 6)
        #expect(u.ready.isEmpty && u.clipboard == nil && !u.waiting)
    }

    @Test("A rename (the hidden temporary file becoming the screenshot, or a rename in Finder) does not copy again")
    func renameKeepsIdentity() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        // The hidden file is not listed; the final name appears.
        let shot = file("Screenshot 1.png", inode: 5, created: 1)
        _ = t.update([shot], now: t0 + 1)
        #expect(t.update([shot], now: t0 + 1.2).ready == [shot])
        let renamed = file("Renamed.png", inode: 5, created: 1)
        let u = t.update([renamed], now: t0 + 5)
        #expect(u.ready.isEmpty && u.clipboard == nil)
    }

    @Test("A deleted file and a new file that gets the same inode number are told apart")
    func inodeReuse() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        let a = file("a.png", inode: 9, created: 1)
        _ = t.update([a], now: t0 + 1)
        _ = t.update([a], now: t0 + 1.2)
        _ = t.update([], now: t0 + 2)
        let b = file("b.png", inode: 9, created: 3)
        _ = t.update([b], now: t0 + 3)
        #expect(t.update([b], now: t0 + 3.2).ready == [b])
    }

    @Test("⇧⌘3 on four displays: the clipboard holds all four, also when they finish in different updates")
    func multiDisplayGroup() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        let d1 = file("S.png", inode: 1, created: 1.00)
        let d2 = file("S (2).png", inode: 2, created: 1.05)
        let d3 = file("S (3).png", inode: 3, created: 1.06)
        let d4 = file("S (4).png", inode: 4, created: 1.07)
        _ = t.update([d1, d2], now: t0 + 1.1)
        var u = t.update([d1, d2, d3, d4], now: t0 + 1.25)
        #expect(u.ready == [d1, d2])
        #expect(u.clipboard == [d1, d2])
        u = t.update([d1, d2, d3, d4], now: t0 + 1.4)
        #expect(u.ready == [d3, d4])
        #expect(u.clipboard == [d1, d2, d3, d4])
    }

    @Test("Ten screenshots 0.3 s apart (the live test): each copied once, each alone on the clipboard")
    func tenFastInARow() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        var listing: [ScreenshotFile] = []
        var copied: [String] = []
        for i in 0..<10 {
            let created = Double(i) * 0.3 + 1
            let f = file("W10 test \(i).png", inode: UInt64(200 + i), created: created)
            listing.append(f)
            copied += t.update(listing, now: t0 + created + 0.02).ready.map(\.name)
            let u = t.update(listing, now: t0 + created + 0.17)
            copied += u.ready.map(\.name)
            #expect(u.clipboard == [f])
        }
        #expect(copied == (0..<10).map { "W10 test \($0).png" })
    }

    @Test("Two separate files becoming ready in one update: only the newer capture goes to the clipboard")
    func twoCapturesOneUpdate() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        let a = file("a.png", inode: 1, created: 1.0)
        let b = file("b.png", inode: 2, created: 1.1)
        _ = t.update([a, b], now: t0 + 2)
        let u = t.update([a, b], now: t0 + 2.2)
        #expect(u.ready == [a, b])
        #expect(u.clipboard == [b])
    }

    @Test("Ten screenshots in a row: each copied once, and each starts a new clipboard group")
    func tenInARow() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        var listing: [ScreenshotFile] = []
        var copied: [String] = []
        for i in 0..<10 {
            let created = Double(i) * 3 + 1
            let f = file("shot \(i).png", inode: UInt64(100 + i), created: created)
            listing.append(f)
            let first = t.update(listing, now: t0 + created + 0.05)
            copied += first.ready.map(\.name)
            let u = t.update(listing, now: t0 + created + 0.3)
            copied += u.ready.map(\.name)
            #expect(u.clipboard == [f])
        }
        #expect(copied == (0..<10).map { "shot \($0).png" })
    }

    @Test("Capture names: the ` (n)` suffix of one capture is removed, other parentheses stay")
    func captureNames() {
        #expect(ScreenshotTracker.captureName("Screenshot 2026-12-04 at 05.56.25 (3).png") == "Screenshot 2026-12-04 at 05.56.25")
        #expect(ScreenshotTracker.captureName("Screenshot 2026-12-04 at 05.56.25.png") == "Screenshot 2026-12-04 at 05.56.25")
        #expect(ScreenshotTracker.captureName("Plan (draft).png") == "Plan (draft)")
        #expect(ScreenshotTracker.captureName("W10 test 06.png") == "W10 test 06")
    }

    @Test("A file that never stops growing is given up after 30 seconds and only listed")
    func givesUp() {
        var t = ScreenshotTracker(existing: [], startedAt: t0)
        var u = ScreenshotTracker.Update()
        for step in 0...40 {
            let f = file("big.png", inode: 1, created: 1, size: Int64(step + 1), modified: 1 + Double(step))
            u = t.update([f], now: t0 + 1 + Double(step))
            if !u.gaveUp.isEmpty { break }
        }
        #expect(u.gaveUp.map(\.name) == ["big.png"])
        #expect(u.ready.isEmpty)
    }

    @Test("Recent list: newest first, ties by name descending, limited to keep; today's count")
    func recent() {
        let a = file("S.png", inode: 1, created: 100)
        let b = file("S (2).png", inode: 2, created: 100)
        let c = file("old.png", inode: 3, created: -200_000)
        let d = file("new.png", inode: 4, created: 300)
        #expect(ScreenshotFolder.recent([a, b, c, d], keep: 3).map(\.name) == ["new.png", "S (2).png", "S.png"])
        #expect(ScreenshotFolder.recent([a], keep: 0).isEmpty)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        #expect(ScreenshotFolder.countCreated(onDayOf: t0 + 400, [a, b, c, d], calendar: cal) == 3)
    }
}

@Suite("Screenshots: configuration")
struct ScreenshotConfigTests {
    @Test("The widget in a workspace or in place of an app turns the folder watch on; the setting gates macOS changes")
    func uses() {
        var c = FreeDeskConfig.defaults
        c.workspaces = [Workspace(id: "w", name: "W", shortcut: "", widgets: ["calendar"])]
        c.dock.appWidgets = []
        #expect(!c.usesScreenshots)
        c.workspaces[0].widgets.append("screenshots")
        #expect(c.usesScreenshots && c.managesMacOSScreenshots)
        c.widgets.screenshots.changeMacOSSettings = false
        #expect(c.usesScreenshots && !c.managesMacOSScreenshots)
        c.workspaces[0].widgets = []
        c.dock.appWidgets = [AppWidget(bundleId: "com.example.app", widget: "screenshots")]
        #expect(c.usesScreenshots)
    }

    @Test("changeMacOSSettings round-trips and a relative folder is refused")
    func coding() {
        var c = FreeDeskConfig.defaults
        c.widgets.screenshots.changeMacOSSettings = false
        let sink = IssueSink()
        let back = FreeDeskConfig.read(c.json(), sink: sink)
        #expect(sink.issues.isEmpty)
        #expect(back.widgets.screenshots.changeMacOSSettings == false)
        c.widgets.screenshots.folder = "Pictures/Screenshots"
        let issues = ConfigValidator.validate(c)
        #expect(issues.contains { $0.path.description == "widgets.screenshots.folder" })
    }
}
