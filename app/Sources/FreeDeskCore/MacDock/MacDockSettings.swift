import Foundation

/// A value of a macOS preference key.
public enum PreferenceValue: Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    /// Converts a value read with `CFPreferencesCopyAppValue`.
    public init?(propertyList value: Any) {
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue); return }
            if CFNumberIsFloatType(n) { self = .double(n.doubleValue); return }
            self = .int(n.intValue)
            return
        }
        if let s = value as? String { self = .string(s); return }
        return nil
    }

    public var propertyList: Any {
        switch self {
        case .bool(let b): return b as NSNumber
        case .int(let i): return i as NSNumber
        case .double(let d): return d as NSNumber
        case .string(let s): return s as NSString
        }
    }

    /// The type name in the backup file; `freedesk-off` reads it and uses
    /// the matching `defaults write` flag (`-bool`, `-int`, `-float`,
    /// `-string`).
    public var typeName: String {
        switch self {
        case .bool: return "bool"
        case .int: return "int"
        case .double: return "float"
        case .string: return "string"
        }
    }
}

/// Read and write access to one preference domain (`com.apple.dock`).
public protocol PreferenceStore: AnyObject {
    /// The current value; `nil` when the key is not set.
    func value(forKey key: String) -> PreferenceValue?
    /// Sets the value; `nil` deletes the key.
    func setValue(_ value: PreferenceValue?, forKey key: String)
    /// Writes pending changes and reads the latest values. Returns false
    /// when macOS reports that the values could not be written.
    func synchronize() -> Bool
}

/// Restarts the macOS Dock process so it reads its preferences again.
public protocol DockRestarter: AnyObject {
    /// Returns when a Dock process runs again; throws when it does not.
    func restartDock() throws
}

/// Why a change to the macOS Dock settings did not complete. In every case
/// the backup file stays, so a later restore can use it.
public enum MacDockError: Error, Equatable, CustomStringConvertible {
    /// The backup file cannot be read or is not valid JSON.
    case backupUnreadable(String)
    /// The backup file is readable but its content is not a complete,
    /// known backup.
    case backupInvalid(String)
    /// macOS reported that the preferences could not be written.
    case syncFailed
    /// A value read back after writing differs from the intended value.
    case notVerified(key: String, expected: String, actual: String)
    /// The Dock process did not start again after the restart.
    case dockRestartFailed(String)

    public var description: String {
        switch self {
        case .backupUnreadable(let s): return "the backup file cannot be read: \(s)"
        case .backupInvalid(let s): return "the backup file is not a valid backup: \(s)"
        case .syncFailed: return "macOS did not write the com.apple.dock preferences"
        case let .notVerified(key, expected, actual):
            return "com.apple.dock \(key) is \(actual) after writing \(expected)"
        case .dockRestartFailed(let s): return "the macOS Dock did not restart: \(s)"
        }
    }
}

/// The values of `com.apple.dock` before FreeDesk changed them.
///
/// File format 2 (written by FreeDesk; `freedesk-off` reads it with
/// `plutil`):
///
/// ```json
/// { "format": 2, "savedAt": "2026-12-04T04:21:52Z", "ownerPid": 123,
///   "entries": [ { "key": "autohide", "present": false },
///                { "key": "autohide-delay", "present": true, "type": "float", "value": 0.5 } ] }
/// ```
///
/// Each key in `MacDockSettings.savedKeys` appears exactly once. Format 1
/// (the first P3 build) is still read.
public struct MacDockBackup: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var key: String
        /// `nil`: the key was not set; restoring deletes it.
        public var value: PreferenceValue?
        public init(key: String, value: PreferenceValue?) { self.key = key; self.value = value }
    }
    public static let currentFormat = 2

    public var format: Int
    public var savedAt: Date
    /// The FreeDesk process that saved it.
    public var ownerPid: Int32
    public var entries: [Entry]

    public init(format: Int = MacDockBackup.currentFormat, savedAt: Date, ownerPid: Int32, entries: [Entry]) {
        self.format = format
        self.savedAt = savedAt
        self.ownerPid = ownerPid
        self.entries = entries
    }

    public func value(forKey key: String) -> PreferenceValue? { entries.first { $0.key == key }?.value }

    // MARK: file format

    public func encoded() throws -> Data {
        var list: [[String: Any]] = []
        for e in entries {
            var item: [String: Any] = ["key": e.key, "present": e.value != nil]
            if let v = e.value {
                item["type"] = v.typeName
                item["value"] = v.propertyList
            }
            list.append(item)
        }
        let object: [String: Any] = [
            "format": format,
            "savedAt": ISO8601DateFormatter().string(from: savedAt),
            "ownerPid": Int(ownerPid),
            "entries": list,
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    /// Decodes and checks a backup: a known format, and exactly one valid
    /// entry for each key in `keys`.
    public static func decode(_ data: Data, keys: [String]) throws -> MacDockBackup {
        let raw: Any
        do { raw = try JSONSerialization.jsonObject(with: data) } catch {
            throw MacDockError.backupUnreadable("not valid JSON (\(error.localizedDescription))")
        }
        guard let object = raw as? [String: Any] else { throw MacDockError.backupInvalid("the top level is not an object") }
        guard let format = object["format"] as? Int else { throw MacDockError.backupInvalid("\"format\" is missing") }
        guard format == 1 || format == 2 else { throw MacDockError.backupInvalid("unknown format \(format)") }
        let savedAt = (object["savedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? .distantPast
        let ownerPid = Int32((object["ownerPid"] as? Int) ?? 0)
        guard let list = object["entries"] as? [[String: Any]] else { throw MacDockError.backupInvalid("\"entries\" is not a list") }

        var entries: [Entry] = []
        for item in list {
            guard let key = item["key"] as? String else { throw MacDockError.backupInvalid("an entry has no key") }
            guard keys.contains(key) else { throw MacDockError.backupInvalid("unknown key \(key)") }
            guard !entries.contains(where: { $0.key == key }) else { throw MacDockError.backupInvalid("\(key) appears twice") }
            let value = format == 2 ? try decodeV2(item, key: key) : try decodeV1(item, key: key)
            entries.append(Entry(key: key, value: value))
        }
        for key in keys where !entries.contains(where: { $0.key == key }) {
            throw MacDockError.backupInvalid("\(key) is missing")
        }
        return MacDockBackup(format: format, savedAt: savedAt, ownerPid: ownerPid,
                             entries: keys.compactMap { k in entries.first { $0.key == k } })
    }

    private static func decodeV2(_ item: [String: Any], key: String) throws -> PreferenceValue? {
        guard let present = item["present"] as? Bool else { throw MacDockError.backupInvalid("\(key): \"present\" is missing") }
        guard present else {
            guard item["value"] == nil else { throw MacDockError.backupInvalid("\(key): a value for a key that was not set") }
            return nil
        }
        guard let type = item["type"] as? String, let raw = item["value"] else {
            throw MacDockError.backupInvalid("\(key): \"type\" or \"value\" is missing")
        }
        switch (type, raw) {
        case ("bool", let n as NSNumber) where CFGetTypeID(n) == CFBooleanGetTypeID(): return .bool(n.boolValue)
        case ("int", let n as NSNumber) where CFGetTypeID(n) != CFBooleanGetTypeID(): return .int(n.intValue)
        case ("float", let n as NSNumber) where CFGetTypeID(n) != CFBooleanGetTypeID(): return .double(n.doubleValue)
        case ("string", let s as String): return .string(s)
        default: throw MacDockError.backupInvalid("\(key): value does not match type \(type)")
        }
    }

    /// Format 1: `{"key": k}` for a key that was not set, or
    /// `{"key": k, "value": {"bool": {"_0": true}}}` (Swift's encoding of an
    /// enum with an associated value).
    private static func decodeV1(_ item: [String: Any], key: String) throws -> PreferenceValue? {
        guard let wrapped = item["value"] else { return nil }
        guard let dict = wrapped as? [String: Any], dict.count == 1, let (type, inner) = dict.first,
              let box = inner as? [String: Any], let raw = box["_0"] else {
            throw MacDockError.backupInvalid("\(key): unknown value encoding")
        }
        switch (type, raw) {
        case ("bool", let n as NSNumber): return .bool(n.boolValue)
        case ("int", let n as NSNumber): return .int(n.intValue)
        case ("double", let n as NSNumber): return .double(n.doubleValue)
        case ("string", let s as String): return .string(s)
        default: throw MacDockError.backupInvalid("\(key): unknown value type \(type)")
        }
    }
}

/// Hides the macOS Dock while FreeDesk runs and restores it afterwards.
///
/// FreeDesk sets `autohide = true` and `autohide-delay = 1000` in
/// `com.apple.dock` and restarts the Dock, so the macOS Dock does not appear
/// on any display. Before the first change it saves the earlier values of
/// `autohide`, `autohide-delay` and `autohide-time-modifier` (and which of
/// them were not set) to `macos-dock-backup.json`.
///
/// The backup file exists while the macOS Dock settings may be FreeDesk's.
/// `hide()` writes it (and reads it back) before it changes a value.
/// `restore()` deletes it only after it read the restored values back from
/// the preferences and the Dock process started again; on any failure the
/// file stays and the error says what failed. So any process that finds the
/// file (FreeDesk at start, `FreeDeskDockGuard` after FreeDesk exited,
/// `freedesk-off`) knows that a restore is due.
public final class MacDockSettings {
    public static let domain = "com.apple.dock"
    public static let savedKeys = ["autohide", "autohide-delay", "autohide-time-modifier"]
    /// The values FreeDesk sets while it runs.
    public static let hiddenValues: [(String, PreferenceValue)] = [
        ("autohide", .bool(true)),
        ("autohide-delay", .double(1000)),
    ]
    public static let backupFileName = "macos-dock-backup.json"
    public static let lockFileName = "macos-dock.lock"

    public let backupURL: URL
    private let store: PreferenceStore
    private let restarter: DockRestarter
    private let log: (String) -> Void

    public init(supportDirectory: URL, store: PreferenceStore, restarter: DockRestarter,
                log: @escaping (String) -> Void = { _ in }) {
        backupURL = supportDirectory.appendingPathComponent(Self.backupFileName)
        self.store = store
        self.restarter = restarter
        self.log = log
    }

    public var hasBackup: Bool { FileManager.default.fileExists(atPath: backupURL.path) }

    /// The backup, or `nil` when there is none. Throws when the file exists
    /// but is unreadable or invalid; the file is left as it is.
    public func readBackup() throws -> MacDockBackup? {
        guard hasBackup else { return nil }
        let data: Data
        do { data = try Data(contentsOf: backupURL) } catch {
            throw MacDockError.backupUnreadable(error.localizedDescription)
        }
        return try MacDockBackup.decode(data, keys: Self.savedKeys)
    }

    /// True when every value FreeDesk sets is in place.
    public func isHidden() -> Bool {
        _ = store.synchronize()
        return Self.hiddenValues.allSatisfy { key, value in Self.equal(store.value(forKey: key), value) }
    }

    /// Saves the current values (when no backup exists yet), sets FreeDesk's
    /// values, checks them and restarts the Dock when a value changed.
    public func hide(ownerPid: Int32) throws {
        _ = store.synchronize()
        if !hasBackup {
            let backup = currentBackup(ownerPid: ownerPid)
            try writeBackup(backup)
            // Only a backup that reads back equal is a backup.
            guard try readBackup() == backup else {
                throw MacDockError.backupInvalid("the backup read back differs from the one written")
            }
        } else {
            _ = try readBackup()
        }
        var changed = false
        for (key, value) in Self.hiddenValues where !Self.equal(store.value(forKey: key), value) {
            store.setValue(value, forKey: key)
            changed = true
        }
        guard store.synchronize() else { throw MacDockError.syncFailed }
        try verify(Self.hiddenValues.map { MacDockBackup.Entry(key: $0.0, value: $0.1) })
        if changed {
            log("macOS Dock: autohide on, delay 1000 s; restarting the Dock")
            try restarter.restartDock()
        }
    }

    /// Sets FreeDesk's values again when something changed them (⌥⌘D, System
    /// Settings). Returns true when it had to.
    @discardableResult
    public func reapplyIfChanged(ownerPid: Int32) throws -> Bool {
        guard !isHidden() else { return false }
        log("macOS Dock: settings were changed outside FreeDesk; hiding the Dock again")
        try hide(ownerPid: ownerPid)
        return true
    }

    /// Puts the saved values back, reads them back, restarts the Dock, and
    /// only then deletes the backup. Does nothing when there is no backup.
    /// Returns true when it restored. Throws `MacDockError` and keeps the
    /// backup when any step fails.
    @discardableResult
    public func restore() throws -> Bool {
        guard let backup = try readBackup() else { return false }
        _ = store.synchronize()
        for entry in backup.entries {
            store.setValue(entry.value, forKey: entry.key)
        }
        guard store.synchronize() else { throw MacDockError.syncFailed }
        try verify(backup.entries)
        try restarter.restartDock()
        try FileManager.default.removeItem(at: backupURL)
        log("macOS Dock: settings restored and checked (backup of \(ISO8601DateFormatter().string(from: backup.savedAt)))")
        return true
    }

    /// Reads the values back from the preferences and compares them.
    private func verify(_ entries: [MacDockBackup.Entry]) throws {
        _ = store.synchronize()
        for entry in entries {
            let actual = store.value(forKey: entry.key)
            guard Self.equal(actual, entry.value) else {
                throw MacDockError.notVerified(key: entry.key, expected: Self.describe(entry.value),
                                               actual: Self.describe(actual))
            }
        }
    }

    /// The current values as a backup.
    ///
    /// If `autohide-delay` already has FreeDesk's value 1000 while no backup
    /// exists, an earlier FreeDesk run lost its backup: macOS has no other
    /// reason for that value. Saving it would keep the macOS Dock hidden
    /// after every restore, so FreeDesk saves both keys it sets as "not set"
    /// (the macOS default) instead.
    func currentBackup(ownerPid: Int32) -> MacDockBackup {
        var entries = Self.savedKeys.map { MacDockBackup.Entry(key: $0, value: store.value(forKey: $0)) }
        if Self.equal(store.value(forKey: "autohide-delay"), .double(1000)) {
            log("macOS Dock: autohide-delay is already 1000 without a backup; the backup records the macOS defaults")
            for i in entries.indices where Self.hiddenValues.contains(where: { $0.0 == entries[i].key }) {
                entries[i].value = nil
            }
        }
        // Whole seconds: the file stores ISO 8601 without fractions.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        return MacDockBackup(savedAt: now, ownerPid: ownerPid, entries: entries)
    }

    private func writeBackup(_ backup: MacDockBackup) throws {
        try FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try backup.encoded().write(to: backupURL, options: .atomic)
    }

    static func describe(_ v: PreferenceValue?) -> String {
        guard let v else { return "not set" }
        switch v {
        case .bool(let b): return String(b)
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .string(let s): return "\"\(s)\""
        }
    }

    /// Numbers compare by value: the Dock may store 1000 as an integer.
    static func equal(_ a: PreferenceValue?, _ b: PreferenceValue?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (.bool(x)?, .bool(y)?): return x == y
        case let (.string(x)?, .string(y)?): return x == y
        case let (x?, y?):
            guard let dx = x.number, let dy = y.number else { return false }
            return dx == dy
        default: return false
        }
    }
}

extension PreferenceValue {
    var number: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        case .bool(let b): return b ? 1 : 0
        case .string: return nil
        }
    }
}

// MARK: - System implementations

/// `com.apple.dock` through CFPreferences (the same storage as
/// `defaults write com.apple.dock`).
public final class CFPreferenceStore: PreferenceStore {
    private let domain: CFString
    public init(domain: String = MacDockSettings.domain) { self.domain = domain as CFString }

    public func value(forKey key: String) -> PreferenceValue? {
        guard let raw = CFPreferencesCopyAppValue(key as CFString, domain) else { return nil }
        return PreferenceValue(propertyList: raw)
    }

    public func setValue(_ value: PreferenceValue?, forKey key: String) {
        CFPreferencesSetAppValue(key as CFString, value?.propertyList as CFPropertyList?, domain)
    }

    public func synchronize() -> Bool {
        CFPreferencesAppSynchronize(domain)
    }
}

/// Restarts the Dock through launchd and waits until a new Dock process
/// runs (up to 10 seconds).
///
/// The restart is `launchctl kickstart -k gui/<uid>/com.apple.Dock.agent`:
/// launchd stops the Dock and starts it again itself. `killall Dock` alone
/// is not enough: on 2026-12-04 (macOS 27.2), after about 65 restarts in one
/// night, the Dock exited with status 1 after `killall` and launchd did not
/// start it again, which left the Mac without a Dock process (no ⌘Tab,
/// Mission Control or Space switching) until the job was kickstarted.
/// `killall` is used only when launchd does not know the Dock job; when no
/// new Dock process appears within 3 seconds, the job is kickstarted once
/// more (without `-k`, which only starts a job that does not run).
public final class LaunchdDockRestarter: DockRestarter {
    public init() {}

    public static var dockService: String { "gui/\(getuid())/com.apple.Dock.agent" }

    public func restartDock() throws {
        let before = Self.dockPid()
        let kick: Int32
        do { kick = try Self.run("/bin/launchctl", ["kickstart", "-k", Self.dockService]).status } catch {
            throw MacDockError.dockRestartFailed("launchctl could not run: \(error.localizedDescription)")
        }
        if kick != 0 {
            // launchd does not know the job under this name: stop the Dock
            // and let launchd start it.
            let status: Int32
            do { status = try Self.run("/usr/bin/killall", ["Dock"]).status } catch {
                throw MacDockError.dockRestartFailed("killall could not run: \(error.localizedDescription)")
            }
            // 0: the Dock was stopped. 1: no Dock process was running.
            guard status == 0 || status == 1 else {
                throw MacDockError.dockRestartFailed("launchctl kickstart exited with status \(kick), killall Dock with status \(status)")
            }
        }
        if waitForNewDock(before: before, seconds: 3) { return }
        // No new Dock: ask launchd to start the job (it may have stopped
        // restarting it).
        _ = try? Self.run("/bin/launchctl", ["kickstart", Self.dockService])
        if waitForNewDock(before: before, seconds: 7) { return }
        throw MacDockError.dockRestartFailed("no new Dock process within 10 seconds")
    }

    private func waitForNewDock(before: Int32?, seconds: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let pid = Self.dockPid(), pid != before { return true }
            usleep(100_000)
        }
        return false
    }

    /// The process id of the current user's Dock, if one runs.
    static func dockPid() -> Int32? {
        guard let out = try? run("/usr/bin/pgrep", ["-x", "-U", String(getuid()), "Dock"]), out.status == 0 else { return nil }
        return out.output.split(separator: "\n").first.flatMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }

    static func run(_ path: String, _ args: [String]) throws -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// An exclusive lock on a file (`flock`), held by the one process that
/// manages the macOS Dock settings. The system releases it when the process
/// exits, crashes included. `freedesk-off` takes the same lock with
/// `lockf(1)`, which uses the same kind of lock.
public final class FileLock {
    public let url: URL
    private var fd: Int32 = -1

    public init(url: URL) { self.url = url }
    deinit { unlock() }

    public var isHeld: Bool { fd >= 0 }

    /// Takes the lock without waiting. Returns false when another process
    /// holds it.
    public func tryLock() -> Bool {
        if fd >= 0 { return true }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let f = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard f >= 0 else { return false }
        if flock(f, LOCK_EX | LOCK_NB) != 0 {
            close(f)
            return false
        }
        fd = f
        return true
    }

    /// Tries to take the lock until `timeout` passes.
    public func lock(timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while true {
            if tryLock() { return true }
            if Date() >= end { return false }
            usleep(100_000)
        }
    }

    public func unlock() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }
}
