import Foundation

/// The identity of a file in the screenshot folder: its inode and its
/// creation time. A rename keeps both, so a renamed screenshot is the same
/// screenshot; the creation time tells a new file apart from an old one
/// whose inode number the file system used again.
public struct ScreenshotIdentity: Hashable, Sendable {
    public var inode: UInt64
    public var created: TimeInterval
    public init(inode: UInt64, created: TimeInterval) { self.inode = inode; self.created = created }
}

/// One image file in the screenshot folder.
public struct ScreenshotFile: Equatable, Sendable {
    public var name: String
    public var identity: ScreenshotIdentity
    public var size: Int64
    public var modified: Date
    public var created: Date { Date(timeIntervalSince1970: identity.created) }

    public init(name: String, identity: ScreenshotIdentity, size: Int64, modified: Date) {
        self.name = name
        self.identity = identity
        self.size = size
        self.modified = modified
    }
}

/// Listing and sorting the screenshot folder.
public enum ScreenshotFolder {
    /// Extensions of the formats `screencapture` can write as an image
    /// (`com.apple.screencapture type`). Screen recordings (`.mov`) go to a
    /// separate location key and are not listed.
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "gif", "bmp", "pdf"]

    /// True for a visible file with an image extension. macOS first writes
    /// a screenshot to a hidden file (`..Screenshot ….png-XXXXXX`, seen on
    /// macOS 27) and then renames it; hidden files are never listed.
    public static func isImageName(_ name: String) -> Bool {
        guard !name.hasPrefix("."), let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return imageExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    /// The image files directly in `folder` (no subfolders, no links).
    /// Throws when the folder cannot be read.
    public static func scan(_ folder: URL) throws -> [ScreenshotFile] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var files: [ScreenshotFile] = []
        for name in names where isImageName(name) {
            var st = stat()
            guard lstat(folder.appendingPathComponent(name).path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            let created = TimeInterval(st.st_birthtimespec.tv_sec) + TimeInterval(st.st_birthtimespec.tv_nsec) / 1e9
            let modified = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
            files.append(ScreenshotFile(name: name, identity: ScreenshotIdentity(inode: UInt64(st.st_ino), created: created),
                                        size: Int64(st.st_size), modified: Date(timeIntervalSince1970: modified)))
        }
        return files
    }

    /// The newest `keep` files, newest first. Files created at the same
    /// moment are ordered by name, descending, so `Screenshot … (2).png`
    /// comes before `Screenshot ….png`.
    public static func recent(_ files: [ScreenshotFile], keep: Int) -> [ScreenshotFile] {
        Array(files.sorted { a, b in
            a.identity.created != b.identity.created ? a.identity.created > b.identity.created
                : baseName(a.name).localizedStandardCompare(baseName(b.name)) == .orderedDescending
        }.prefix(max(0, keep)))
    }

    private static func baseName(_ name: String) -> String { (name as NSString).deletingPathExtension }

    /// How many files were created on the day of `now` in `calendar`.
    public static func countCreated(onDayOf now: Date, _ files: [ScreenshotFile], calendar: Calendar = .current) -> Int {
        files.filter { calendar.isDate($0.created, inSameDayAs: now) }.count
    }
}

/// Decides which files in the screenshot folder are new screenshots that
/// FreeDesk copies to the clipboard, each exactly once.
///
/// The app lists the folder after each change event of the folder (and
/// again after `recheckAfter` while a file is still being written) and
/// passes the listing to `update`. A file is copied when:
///
/// - its identity was not in the folder when watching started, and it was
///   created after the watch started (less `createdSlack`), so a file moved
///   into the folder from elsewhere keeps its old creation time and is only
///   listed;
/// - two listings at least `stableFor` apart show the same size (more than
///   zero) and the same modification time, so the file is completely
///   written.
///
/// A file that does not become stable within `giveUpAfter` is only listed.
/// A rename keeps the identity, so it never copies a file again. Screenshots
/// taken to the clipboard (⌃⇧⌘3, ⌃⇧⌘4) write no file, so FreeDesk sees
/// nothing and the clipboard keeps macOS's own copy.
///
/// Several screenshots of one capture (⇧⌘3 writes one file per display)
/// can become ready in different updates. `Update.clipboard` is the whole
/// group. macOS names the files of one capture `X.png`, `X (2).png`,
/// `X (3).png`; a file joins the group when its name without ` (n)` and
/// the extension (`captureName`) is the group's and it was created within
/// `groupWindow` after the group's first file. One ⇧⌘3 on four displays
/// created its files within 0.19 s (macOS 27, 2026-12-04). Any other file
/// starts a new group, so separate screenshots each replace the clipboard,
/// also when they are 0.3 s apart.
public struct ScreenshotTracker: Sendable {
    public static let stableFor: TimeInterval = 0.12
    public static let recheckAfter: TimeInterval = 0.15
    public static let giveUpAfter: TimeInterval = 30
    public static let createdSlack: TimeInterval = 5
    public static let groupWindow: TimeInterval = 1

    private enum State: Sendable {
        /// In the folder before the watch started, or moved in from
        /// elsewhere, or given up: listed, never copied.
        case listed
        case writing(size: Int64, modified: Date, since: Date, firstSeen: Date)
        case copied
    }

    public let startedAt: Date
    private var states: [ScreenshotIdentity: State] = [:]
    /// The files of the current clipboard group, oldest first.
    private var group: [ScreenshotFile] = []

    public struct Update: Equatable, Sendable {
        /// Files that are completely written now, oldest first.
        public var ready: [ScreenshotFile] = []
        /// What the clipboard should hold now; `nil` when it does not change.
        public var clipboard: [ScreenshotFile]?
        /// Files given up in this update (not copied).
        public var gaveUp: [ScreenshotFile] = []
        /// True while a new file is still being written: list again after
        /// `recheckAfter`.
        public var waiting = false
    }

    /// `existing` is the listing when the watch starts; those files are
    /// never copied.
    public init(existing: [ScreenshotFile], startedAt: Date) {
        self.startedAt = startedAt
        for f in existing { states[f.identity] = .listed }
    }

    /// The name shared by the files of one capture: the file name without
    /// the extension and without a ` (n)` suffix.
    public static func captureName(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        guard base.hasSuffix(")"), let open = base.range(of: " (", options: .backwards) else { return base }
        let digits = base[open.upperBound..<base.index(before: base.endIndex)]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return base }
        return String(base[..<open.lowerBound])
    }

    static func sameCapture(_ first: ScreenshotFile, _ f: ScreenshotFile) -> Bool {
        let dt = f.identity.created - first.identity.created
        return dt >= 0 && dt <= groupWindow && captureName(f.name) == captureName(first.name)
    }

    public mutating func update(_ listing: [ScreenshotFile], now: Date) -> Update {
        var result = Update()
        let present = Set(listing.map(\.identity))
        states = states.filter { present.contains($0.key) }
        group.removeAll { !present.contains($0.identity) }

        for f in listing.sorted(by: { $0.identity.created < $1.identity.created }) {
            switch states[f.identity] {
            case nil:
                if f.identity.created < startedAt.timeIntervalSince1970 - Self.createdSlack {
                    states[f.identity] = .listed
                } else {
                    states[f.identity] = .writing(size: f.size, modified: f.modified, since: now, firstSeen: now)
                    result.waiting = true
                }
            case .writing(let size, let modified, let since, let firstSeen)?:
                if now.timeIntervalSince(firstSeen) >= Self.giveUpAfter {
                    states[f.identity] = .listed
                    result.gaveUp.append(f)
                } else if f.size != size || f.modified != modified {
                    states[f.identity] = .writing(size: f.size, modified: f.modified, since: now, firstSeen: firstSeen)
                    result.waiting = true
                } else if f.size > 0 && now.timeIntervalSince(since) >= Self.stableFor {
                    states[f.identity] = .copied
                    result.ready.append(f)
                } else {
                    result.waiting = true
                }
            case .listed?, .copied?:
                break
            }
        }

        if !result.ready.isEmpty {
            // Keep the names current (a rename between updates).
            let byId = Dictionary(listing.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a })
            group = group.compactMap { byId[$0.identity] }
            for f in result.ready.sorted(by: { $0.identity.created < $1.identity.created }) {
                if let first = group.first, Self.sameCapture(first, f) {
                    group.append(f)
                } else {
                    group = [f]
                }
            }
            group.sort { $0.identity.created < $1.identity.created }
            result.clipboard = group
        }
        return result
    }
}
