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
                  modified: TimeInterval? = nil, capture: Bool = true) -> ScreenshotFile {
    ScreenshotFile(name: name, identity: ScreenshotIdentity(inode: inode, created: t0.timeIntervalSince1970 + created),
                   size: size, modified: Date(timeIntervalSince1970: t0.timeIntervalSince1970 + (modified ?? created)),
                   isScreenCapture: capture)
}

/// Runs a tracker through listings at given times (seconds after `t0`) and
/// records what it decides.
private struct Run {
    var tracker: ScreenshotTracker
    var clips: [[String]] = []
    var lates: [[String]] = []
    var ready: [String] = []
    var gaveUp: [String] = []
    var waiting = false

    init(existing: [ScreenshotFile] = []) { tracker = ScreenshotTracker(existing: existing, startedAt: t0) }

    mutating func list(_ time: TimeInterval, _ listing: [ScreenshotFile]) { record(tracker.update(listing, now: t0 + time)) }
    mutating func recheck(_ time: TimeInterval, _ files: [ScreenshotFile]) { record(tracker.recheck(files, now: t0 + time)) }

    private mutating func record(_ u: ScreenshotTracker.Update) {
        if let c = u.clipboard { clips.append(c.map(\.name)) }
        if let l = u.late { lates.append(l.map(\.name)) }
        ready += u.ready.map(\.name)
        gaveUp += u.gaveUp.map(\.name)
        waiting = u.waiting
    }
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
        #expect(files[0].isScreenCapture == false)

        // The mark macOS writes on screenshots.
        let marked = dir.appendingPathComponent("a.png").path
        let plist = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        let rc = plist.withUnsafeBytes { setxattr(marked, ScreenshotFolder.screenCaptureAttribute, $0.baseAddress, plist.count, 0, 0) }
        #expect(rc == 0)
        #expect(ScreenshotFolder.file(named: "a.png", in: dir)?.isScreenCapture == true)
        #expect(ScreenshotFolder.files(named: ["a.png", "missing.png", "c.txt"], in: dir).map(\.name) == ["a.png"])
        #expect(ScreenshotFolder.sameListing(files, try ScreenshotFolder.scan(dir)))
        FileManager.default.createFile(atPath: dir.appendingPathComponent("e.png").path, contents: Data([1]))
        #expect(!ScreenshotFolder.sameListing(files, try ScreenshotFolder.scan(dir)))
    }

    @Test("A new screenshot goes to the clipboard once, when written and settled")
    func copiedOnceWhenStable() {
        var r = Run()
        let growing = file("s.png", inode: 1, created: 10, size: 10, modified: 10)
        let grown = file("s.png", inode: 1, created: 10, size: 900, modified: 10.05)
        r.list(10.0, [growing])
        r.list(10.15, [grown])
        #expect(r.clips.isEmpty && r.waiting)
        r.list(10.32, [grown])
        #expect(r.clips == [["s.png"]])
        #expect(!r.waiting)
        r.list(11, [grown])
        r.list(20, [grown])
        #expect(r.clips == [["s.png"]] && r.ready == ["s.png"])
    }

    @Test("An empty file is not copied until it has content")
    func emptyFileWaits() {
        var r = Run()
        let empty = file("s.png", inode: 1, created: 1, size: 0)
        r.list(1, [empty])
        r.list(2, [empty])
        #expect(r.clips.isEmpty && r.waiting)
    }

    @Test("Files present at start, and old screenshots moved in, are never copied")
    func existingNotCopied() {
        let old = file("old.png", inode: 1, created: -100)
        var r = Run(existing: [old])
        let movedIn = file("moved.png", inode: 2, created: -3600)
        r.list(5, [old, movedIn])
        r.list(6, [old, movedIn])
        #expect(r.clips.isEmpty && !r.waiting)
    }

    @Test("An image without the macOS screen-capture mark (exported or saved by an app) is listed, never copied")
    func manualFileNotCopied() {
        var r = Run()
        let exported = file("Screenshot 2026-12-04 at 05.56.25.png", inode: 3, created: 1, capture: false)
        r.list(1, [exported])
        r.list(2, [exported])
        r.list(3, [exported])
        #expect(r.clips.isEmpty && r.ready.isEmpty && !r.waiting)
    }

    @Test("A copy of a screenshot (same size and content as a file in the folder) is listed, not copied")
    func duplicateNotCopied() {
        var r = Run()
        let original = file("Screenshot A.png", inode: 1, created: 1, size: 4321)
        r.list(1, [original])
        r.list(1.4, [original])
        let copy = file("Screenshot A copy.png", inode: 2, created: 5, size: 4321)
        let other = file("Screenshot B.png", inode: 3, created: 5.1, size: 4321)
        var t = r.tracker
        // Same size: the content decides (the copy has the original's bytes).
        let same: (ScreenshotFile, ScreenshotFile) -> Bool = { a, b in
            Set([a.identity.inode, b.identity.inode]) == [1, 2]
        }
        _ = t.update([original, copy, other], now: t0 + 5.2, sameContent: same)
        let u = t.update([original, copy, other], now: t0 + 5.6, sameContent: same)
        #expect(u.duplicates.map(\.name) == ["Screenshot A copy.png"])
        #expect(u.clipboard?.map(\.name) == ["Screenshot B.png"])
    }

    @Test("A screenshot moved out of the folder and back is not copied again")
    func movedOutAndBack() {
        var r = Run()
        let s = file("s.png", inode: 4, created: 1)
        r.list(1, [s])
        r.list(1.4, [s])
        #expect(r.clips == [["s.png"]])
        r.list(2, [])
        r.list(3, [s])
        r.list(4, [s])
        #expect(r.clips == [["s.png"]])
    }

    @Test("A rename (the hidden temporary file becoming the screenshot, or a rename in Finder) does not copy again")
    func renameKeepsIdentity() {
        var r = Run()
        let shot = file("Screenshot 1.png", inode: 5, created: 1)
        r.list(1, [shot])
        r.list(1.4, [shot])
        let renamed = file("Renamed.png", inode: 5, created: 1)
        r.list(5, [renamed])
        r.list(6, [renamed])
        #expect(r.clips == [["Screenshot 1.png"]])
    }

    @Test("A deleted file and a new file that gets the same inode number are told apart")
    func inodeReuse() {
        var r = Run()
        let a = file("a.png", inode: 9, created: 1)
        r.list(1, [a])
        r.list(1.4, [a])
        r.list(2, [])
        let b = file("b.png", inode: 9, created: 3)
        r.list(3, [b])
        r.list(3.4, [b])
        #expect(r.clips == [["a.png"], ["b.png"]])
    }

    private static let d1 = file("S.png", inode: 1, created: 1.00)
    private static let d2 = file("S (2).png", inode: 2, created: 1.05)
    private static let d3 = file("S (3).png", inode: 3, created: 1.10)
    private static let d4 = file("S (4).png", inode: 4, created: 1.19)

    @Test("⇧⌘3 on four displays, members finishing in different updates: one clipboard write with all four")
    func multiDisplayOneWrite() {
        var r = Run()
        let (d1, d2, d3, d4) = (Self.d1, Self.d2, Self.d3, Self.d4)
        r.list(1.10, [d1, d2])
        r.list(1.25, [d1, d2, d3, d4])
        #expect(r.clips.isEmpty)
        r.list(1.40, [d1, d2, d3, d4])
        r.recheck(1.55, [d1, d2, d3, d4])
        #expect(r.clips == [["S.png", "S (2).png", "S (3).png", "S (4).png"]])
        r.list(3, [d1, d2, d3, d4])
        #expect(r.clips.count == 1 && r.lates.isEmpty)
    }

    @Test("A member still being written holds the capture back; then one write with every member")
    func delayedMember() {
        var r = Run()
        let (d1, d2, d3) = (Self.d1, Self.d2, Self.d3)
        let d4a = file("S (4).png", inode: 4, created: 1.19, size: 10, modified: 1.2)
        let d4m = file("S (4).png", inode: 4, created: 1.19, size: 200, modified: 1.35)
        let d4b = file("S (4).png", inode: 4, created: 1.19, size: 500, modified: 1.6)
        r.list(1.2, [d1, d2, d3, d4a])
        r.list(1.4, [d1, d2, d3, d4m])
        r.recheck(1.6, [d4b])
        #expect(r.clips.isEmpty && r.waiting)
        r.recheck(1.8, [d4b])
        #expect(r.clips == [["S.png", "S (2).png", "S (3).png", "S (4).png"]])
        #expect(r.lates.isEmpty)
    }

    @Test("The earliest member finishing last still joins its capture")
    func earliestFinishesLast() {
        var r = Run()
        let (d2, d3, d4) = (Self.d2, Self.d3, Self.d4)
        let d1a = file("S.png", inode: 1, created: 1.00, size: 10, modified: 1.0)
        let d1b = file("S.png", inode: 1, created: 1.00, size: 800, modified: 1.5)
        r.list(1.2, [d1a, d2, d3, d4])
        r.list(1.5, [d1b, d2, d3, d4])
        #expect(r.clips.isEmpty)
        r.recheck(1.7, [d1b])
        #expect(r.clips == [["S.png", "S (2).png", "S (3).png", "S (4).png"]])
    }

    @Test("A member that appears after the capture went to the clipboard is reported as late, with the whole group")
    func lateMember() {
        var r = Run()
        let (d1, d2, d3, d4) = (Self.d1, Self.d2, Self.d3, Self.d4)
        r.list(1.2, [d1, d2, d3])
        r.list(1.5, [d1, d2, d3])
        #expect(r.clips == [["S.png", "S (2).png", "S (3).png"]])
        r.list(1.6, [d1, d2, d3, d4])
        r.recheck(1.8, [d4])
        #expect(r.clips.count == 1)
        #expect(r.lates == [["S.png", "S (2).png", "S (3).png", "S (4).png"]])
    }

    @Test("Clipboard ownership: a late member may rewrite only while FreeDesk's write of that capture is on the clipboard")
    func ownership() {
        var o = ClipboardOwnership()
        let group = [Self.d1, Self.d2, Self.d3]
        #expect(!o.mayExtend(group, currentChangeCount: 5))
        o.wrote(Set(group.map(\.identity)), changeCount: 7)
        #expect(o.mayExtend(group + [Self.d4], currentChangeCount: 7))
        #expect(o.holds(Self.d1.identity, currentChangeCount: 7))
        // He copied text, or took a clipboard-only screenshot.
        #expect(!o.mayExtend(group + [Self.d4], currentChangeCount: 8))
        #expect(!o.holds(Self.d1.identity, currentChangeCount: 8))
        // FreeDesk's last write was another screenshot.
        o.wrote([file("x.png", inode: 77, created: 9).identity], changeCount: 9)
        #expect(!o.mayExtend(group + [Self.d4], currentChangeCount: 9))
    }

    @Test("Ten screenshots 0.3 s apart (the live test): each goes to the clipboard alone, once")
    func tenFastInARow() {
        var r = Run()
        var listing: [ScreenshotFile] = []
        for i in 0..<10 {
            let created = Double(i) * 0.3 + 1
            listing.append(file("W10 test \(i).png", inode: UInt64(200 + i), created: created))
            r.list(created + 0.02, listing)
            r.recheck(created + 0.16, listing)
        }
        r.recheck(5, listing)
        #expect(r.clips == (0..<10).map { ["W10 test \($0).png"] })
    }

    @Test("Two captures ready together: only the newer one goes to the clipboard")
    func twoCapturesOneUpdate() {
        var r = Run()
        let a = file("a.png", inode: 1, created: 1.0)
        let b = file("b.png", inode: 2, created: 1.1)
        r.list(2, [a, b])
        r.list(2.2, [a, b])
        #expect(r.clips == [["b.png"]])
        #expect(r.ready == ["a.png", "b.png"])
    }

    @Test("Separate captures in the same second (X.png, then X (2).png 0.6 s later) are separate writes")
    func sameSecondSeparateCaptures() {
        var r = Run()
        let a = file("Screenshot 2026-12-04 at 05.56.25.png", inode: 1, created: 1.0)
        let b = file("Screenshot 2026-12-04 at 05.56.25 (2).png", inode: 2, created: 1.6)
        r.list(1.05, [a])
        r.list(1.35, [a])
        r.list(1.65, [a, b])
        r.list(1.95, [a, b])
        #expect(r.clips == [["Screenshot 2026-12-04 at 05.56.25.png"], ["Screenshot 2026-12-04 at 05.56.25 (2).png"]])
    }

    @Test("Localized names group the same way")
    func localizedCapture() {
        var r = Run()
        let a = file("Captura de pantalla 2026-12-04 a las 05.56.25.png", inode: 1, created: 1.0)
        let b = file("Captura de pantalla 2026-12-04 a las 05.56.25 (2).png", inode: 2, created: 1.05)
        r.list(1.1, [a, b])
        r.list(1.4, [a, b])
        #expect(r.clips == [[a.name, b.name]])
    }

    @Test("Capture names: only an ASCII ` (2)` to ` (999)` suffix is removed")
    func captureNames() {
        #expect(ScreenshotTracker.captureName("Screenshot 2026-12-04 at 05.56.25 (3).png") == "Screenshot 2026-12-04 at 05.56.25")
        #expect(ScreenshotTracker.captureName("Screenshot 2026-12-04 at 05.56.25.png") == "Screenshot 2026-12-04 at 05.56.25")
        #expect(ScreenshotTracker.captureName("Plan (draft).png") == "Plan (draft)")
        #expect(ScreenshotTracker.captureName("Shot (1).png") == "Shot (1)")
        #expect(ScreenshotTracker.captureName("Shot (1000).png") == "Shot (1000)")
        #expect(ScreenshotTracker.captureName("Shot (٢).png") == "Shot (٢)")
        #expect(ScreenshotTracker.captureName("W10 test 06.png") == "W10 test 06")
    }

    @Test("While a file is written, rechecks read only that file; other entries stay as they are")
    func partialRecheck() {
        var r = Run(existing: (0..<500).map { file("old \($0).png", inode: UInt64(1000 + $0), created: -1000) })
        let a = file("new.png", inode: 1, created: 1, size: 10, modified: 1)
        let done = file("new.png", inode: 1, created: 1, size: 99, modified: 1.1)
        r.list(1.05, [a])
        #expect(r.tracker.pendingNames == ["new.png"])
        r.recheck(1.2, [done])
        r.recheck(1.35, [done])
        #expect(r.clips == [["new.png"]])
        #expect(r.tracker.pendingNames.isEmpty && !r.waiting)
    }

    @Test("A file that never stops growing is given up after 30 seconds and only listed")
    func givesUp() {
        var r = Run()
        for step in 0...40 {
            r.list(1 + Double(step), [file("big.png", inode: 1, created: 1, size: Int64(step + 1), modified: 1 + Double(step))])
            if !r.gaveUp.isEmpty { break }
        }
        #expect(r.gaveUp == ["big.png"])
        #expect(r.clips.isEmpty)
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
        c.workspaces[0].items.append(.widget("screenshots"))
        #expect(c.usesScreenshots && !c.managesMacOSScreenshots)   // a new install leaves macOS alone
        c.widgets.screenshots.changeMacOSSettings = true
        #expect(c.usesScreenshots && c.managesMacOSScreenshots)
        c.widgets.screenshots.changeMacOSSettings = false
        #expect(c.usesScreenshots && !c.managesMacOSScreenshots)
        c.workspaces[0].items.removeAll { $0.widgetId != nil }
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
