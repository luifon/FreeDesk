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
    /// macOS marked the file as a screen capture
    /// (`ScreenshotFolder.screenCaptureAttribute`). Images exported or saved
    /// into the folder by other apps do not have the mark.
    public var isScreenCapture: Bool
    public var created: Date { Date(timeIntervalSince1970: identity.created) }

    public init(name: String, identity: ScreenshotIdentity, size: Int64, modified: Date, isScreenCapture: Bool = true) {
        self.name = name
        self.identity = identity
        self.size = size
        self.modified = modified
        self.isScreenCapture = isScreenCapture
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

    /// The extended attribute macOS writes on each screenshot file
    /// (`kMDItemIsScreenCapture`). Its presence marks the file as a screen
    /// capture; images exported or saved by other apps do not have it.
    public static let screenCaptureAttribute = "com.apple.metadata:kMDItemIsScreenCapture"

    /// The image files directly in `folder` (no subfolders, no links).
    /// Throws when the folder cannot be read.
    public static func scan(_ folder: URL) throws -> [ScreenshotFile] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        return names.filter(isImageName).compactMap { file(named: $0, in: folder) }
    }

    /// The files with these names that exist and are regular image files.
    public static func files(named names: [String], in folder: URL) -> [ScreenshotFile] {
        names.filter(isImageName).compactMap { file(named: $0, in: folder) }
    }

    /// One file, or `nil` when it does not exist or is not a regular file.
    public static func file(named name: String, in folder: URL) -> ScreenshotFile? {
        let path = folder.appendingPathComponent(name).path
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let created = TimeInterval(st.st_birthtimespec.tv_sec) + TimeInterval(st.st_birthtimespec.tv_nsec) / 1e9
        let modified = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
        let marked = getxattr(path, screenCaptureAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
        return ScreenshotFile(name: name, identity: ScreenshotIdentity(inode: UInt64(st.st_ino), created: created),
                              size: Int64(st.st_size), modified: Date(timeIntervalSince1970: modified),
                              isScreenCapture: marked)
    }

    /// True when the two files in `folder` have the same bytes.
    public static func sameContent(_ a: ScreenshotFile, _ b: ScreenshotFile, in folder: URL) -> Bool {
        guard a.size == b.size,
              let x = try? Data(contentsOf: folder.appendingPathComponent(a.name), options: .mappedIfSafe),
              let y = try? Data(contentsOf: folder.appendingPathComponent(b.name), options: .mappedIfSafe) else { return false }
        return x == y
    }

    /// True when two listings hold the same files with the same names,
    /// sizes and modification times (in any order).
    public static func sameListing(_ a: [ScreenshotFile], _ b: [ScreenshotFile]) -> Bool {
        guard a.count == b.count else { return false }
        let key = { (f: ScreenshotFile) in "\(f.identity.inode)|\(f.identity.created)|\(f.name)|\(f.size)|\(f.modified.timeIntervalSince1970)" }
        return Set(a.map(key)) == Set(b.map(key))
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
/// FreeDesk copies to the clipboard, and when.
///
/// The app passes a complete listing of the folder after each change event
/// (`update(_:now:)`), and, while a file is still being written, a listing
/// of only the files named in `pendingNames` (`recheck(_:now:)`), so an
/// incomplete file does not cause scans of the whole folder.
///
/// A file is copied when all of these are true:
///
/// - macOS marked it as a screen capture (`ScreenshotFile.isScreenCapture`),
///   so an image exported or saved into the folder by another app is only
///   listed;
/// - it was created after the watch started (less `createdSlack`), so a
///   screenshot moved in from elsewhere keeps its old creation time and is
///   only listed;
/// - it was not copied before in this watch: copied identities are kept,
///   also while the file is out of the folder, so a file moved out and back
///   is not copied again;
/// - two listings at least `stableFor` apart show the same size (more than
///   zero) and modification time, so the file is completely written;
/// - no other file in the folder has the same size and content
///   (`sameContent`): `cp` makes a copy with a new creation time and keeps
///   the screen-capture mark, and a copy of a screenshot taken in this
///   session has a recent creation time.
///
/// A file that does not become stable within `giveUpAfter` is only listed.
/// Screenshots taken to the clipboard (⌃⇧⌘3, ⌃⇧⌘4) write no file, so
/// FreeDesk sees nothing and the clipboard keeps macOS's own copy.
///
/// One capture can write several files: ⇧⌘3 writes one per display, named
/// `X.png`, `X (2).png`, `X (3).png` (macOS 27 created four within 0.19 s on
/// 2026-12-04). Files belong to one capture when their `captureName` is
/// equal and they were created within `groupWindow` of each other. Ready
/// files wait in a pending group; the group goes to the clipboard once
/// (`Update.clipboard`), when `settle` seconds have passed since its newest
/// member was created and no member of the capture is still being written.
/// A member that becomes ready after that is reported in `Update.late` with
/// the whole group; the app writes it only while the clipboard still holds
/// FreeDesk's write of that group (`ClipboardOwnership`), so it never
/// replaces something copied in the meantime. When files of two captures
/// are ready together, only the newer capture goes to the clipboard; both
/// are listed.
public struct ScreenshotTracker: Sendable {
    public static let stableFor: TimeInterval = 0.12
    public static let recheckAfter: TimeInterval = 0.15
    public static let giveUpAfter: TimeInterval = 30
    public static let createdSlack: TimeInterval = 5
    public static let groupWindow: TimeInterval = 0.5
    public static let settle: TimeInterval = 0.3
    /// How many copied identities the tracker keeps; the oldest go first.
    public static let copiedMemory = 10_000

    private enum State: Sendable {
        /// Never copied: in the folder before the watch started, moved in
        /// from elsewhere, not a screen capture, or given up.
        case listed
        case writing(file: ScreenshotFile, since: Date, firstSeen: Date)
        case ready
    }

    public let startedAt: Date
    private var states: [ScreenshotIdentity: State] = [:]
    private var copied: Set<ScreenshotIdentity> = []
    private var copiedOrder: [ScreenshotIdentity] = []
    /// Ready files of the newest capture, not yet on the clipboard.
    private var pending: [ScreenshotFile] = []
    /// The capture that went to the clipboard last.
    private var lastGroup: [ScreenshotFile] = []
    /// The files of the last complete listing, for the content check.
    private var known: [ScreenshotIdentity: ScreenshotFile] = [:]

    public struct Update: Equatable, Sendable {
        /// Files that became completely written in this update, oldest first.
        public var ready: [ScreenshotFile] = []
        /// A capture to put on the clipboard now; `nil` when nothing goes.
        public var clipboard: [ScreenshotFile]?
        /// The last capture with members that became ready after it went to
        /// the clipboard; write it only while the clipboard still holds
        /// FreeDesk's earlier write of it.
        public var late: [ScreenshotFile]?
        /// Files given up in this update (not copied).
        public var gaveUp: [ScreenshotFile] = []
        /// Completed files with the same content as another file in the
        /// folder: listed, not copied.
        public var duplicates: [ScreenshotFile] = []
        /// True while a file is being written or a capture waits: call
        /// `recheck` with `pendingNames` after `recheckAfter`.
        public var waiting = false
    }

    /// `existing` is the listing when the watch starts; those files are
    /// never copied.
    public init(existing: [ScreenshotFile], startedAt: Date) {
        self.startedAt = startedAt
        for f in existing {
            states[f.identity] = .listed
            known[f.identity] = f
        }
    }

    /// The names of the files still being written; the app lists only these
    /// for `recheck`.
    public var pendingNames: [String] {
        states.values.compactMap { if case .writing(let f, _, _) = $0 { return f.name } else { return nil } }
    }

    /// The name shared by the files of one capture: the file name without
    /// the extension and without a ` (n)` suffix (n from 2 to 999, ASCII
    /// digits).
    public static func captureName(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        guard base.hasSuffix(")"), let open = base.range(of: " (", options: .backwards) else { return base }
        let digits = base[open.upperBound..<base.index(before: base.endIndex)]
        guard (1...3).contains(digits.count), digits.allSatisfy({ ("0"..."9").contains($0) }),
              let n = Int(digits), (2...999).contains(n) else { return base }
        return String(base[..<open.lowerBound])
    }

    /// True when `f` belongs to the capture of `group`.
    static func sameCapture(_ group: [ScreenshotFile], _ f: ScreenshotFile) -> Bool {
        guard let first = group.first else { return false }
        let name = captureName(first.name)
        guard captureName(f.name) == name else { return false }
        let times = group.map(\.identity.created)
        return f.identity.created - times.min()! <= groupWindow && times.max()! - f.identity.created <= groupWindow
    }

    /// A complete listing of the folder. `sameContent` compares two files'
    /// bytes; it is called only for files of equal size.
    public mutating func update(_ listing: [ScreenshotFile], now: Date,
                                sameContent: (ScreenshotFile, ScreenshotFile) -> Bool = { _, _ in false }) -> Update {
        known = Dictionary(listing.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a })
        let present = Set(listing.map(\.identity))
        states = states.filter { present.contains($0.key) }
        pending.removeAll { !present.contains($0.identity) }
        // Keep names current (a rename between updates).
        let byId = Dictionary(listing.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a })
        pending = pending.compactMap { byId[$0.identity] }
        lastGroup = lastGroup.map { byId[$0.identity] ?? $0 }
        return process(listing, now: now, sameContent: sameContent)
    }

    /// A listing of only the files in `pendingNames` (those that could be
    /// read); files not in it are left as they are.
    public mutating func recheck(_ files: [ScreenshotFile], now: Date,
                                 sameContent: (ScreenshotFile, ScreenshotFile) -> Bool = { _, _ in false }) -> Update {
        for f in files { known[f.identity] = f }
        return process(files, now: now, sameContent: sameContent)
    }

    private mutating func process(_ files: [ScreenshotFile], now: Date,
                                  sameContent: (ScreenshotFile, ScreenshotFile) -> Bool) -> Update {
        var result = Update()
        for f in files.sorted(by: { $0.identity.created < $1.identity.created }) {
            switch states[f.identity] {
            case nil:
                if copied.contains(f.identity) || !f.isScreenCapture
                    || f.identity.created < startedAt.timeIntervalSince1970 - Self.createdSlack {
                    states[f.identity] = copied.contains(f.identity) ? .ready : .listed
                } else {
                    states[f.identity] = .writing(file: f, since: now, firstSeen: now)
                }
            case .writing(let old, let since, let firstSeen)?:
                if now.timeIntervalSince(firstSeen) >= Self.giveUpAfter {
                    states[f.identity] = .listed
                    result.gaveUp.append(f)
                } else if f.size != old.size || f.modified != old.modified {
                    states[f.identity] = .writing(file: f, since: now, firstSeen: firstSeen)
                } else if f.size > 0 && now.timeIntervalSince(since) >= Self.stableFor {
                    if known.values.contains(where: { $0.identity != f.identity && $0.size == f.size && sameContent(f, $0) }) {
                        states[f.identity] = .listed
                        result.duplicates.append(f)
                        continue
                    }
                    states[f.identity] = .ready
                    remember(f.identity)
                    result.ready.append(f)
                } else {
                    states[f.identity] = .writing(file: f, since: since, firstSeen: firstSeen)
                }
            case .listed?, .ready?:
                break
            }
        }

        var lateChanged = false
        for f in result.ready {
            if Self.sameCapture(lastGroup, f) {
                lastGroup.append(f)
                lateChanged = true
            } else if pending.isEmpty || Self.sameCapture(pending, f) {
                pending.append(f)
            } else if f.identity.created > pending.map(\.identity.created).max()! {
                // A newer capture: it replaces the one that waits.
                pending = [f]
            }
            // An older capture than the one that waits is only listed.
        }
        if lateChanged {
            lastGroup.sort { $0.identity.created < $1.identity.created }
            result.late = lastGroup
        }

        if !pending.isEmpty {
            let newest = pending.map(\.identity.created).max()!
            let memberWriting = states.values.contains {
                if case .writing(let w, _, _) = $0 { return Self.sameCapture(pending, w) }
                return false
            }
            if now.timeIntervalSince1970 - newest >= Self.settle && !memberWriting {
                pending.sort { $0.identity.created < $1.identity.created }
                result.clipboard = pending
                lastGroup = pending
                pending = []
            }
        }
        result.waiting = !pending.isEmpty || states.values.contains { if case .writing = $0 { return true } else { return false } }
        return result
    }

    private mutating func remember(_ id: ScreenshotIdentity) {
        guard copied.insert(id).inserted else { return }
        copiedOrder.append(id)
        if copiedOrder.count > Self.copiedMemory {
            copied.remove(copiedOrder.removeFirst())
        }
    }
}

/// Whether the clipboard still holds what FreeDesk wrote: the pasteboard's
/// change count right after the write, compared with the current one.
public struct ClipboardOwnership: Equatable, Sendable {
    public private(set) var changeCount: Int?
    public private(set) var ids: Set<ScreenshotIdentity> = []
    public init() {}

    public mutating func wrote(_ ids: Set<ScreenshotIdentity>, changeCount: Int) {
        self.ids = ids
        self.changeCount = changeCount
    }

    /// True while nothing else was copied since FreeDesk's last write.
    public func owns(currentChangeCount: Int) -> Bool { changeCount == currentChangeCount }

    /// True while the clipboard holds FreeDesk's write and it includes `id`.
    public func holds(_ id: ScreenshotIdentity, currentChangeCount: Int) -> Bool {
        owns(currentChangeCount: currentChangeCount) && ids.contains(id)
    }

    /// True when a late member may rewrite `group`: the clipboard still holds
    /// FreeDesk's write and that write was part of the same group.
    public func mayExtend(_ group: [ScreenshotFile], currentChangeCount: Int) -> Bool {
        owns(currentChangeCount: currentChangeCount) && !ids.isDisjoint(with: group.map(\.identity))
    }
}
