import Foundation

/// A value of a macOS preference key.
public enum PreferenceValue: Equatable, Sendable, Codable {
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
}

/// Read and write access to one preference domain (`com.apple.dock`).
public protocol PreferenceStore: AnyObject {
    /// The current value; `nil` when the key is not set.
    func value(forKey key: String) -> PreferenceValue?
    /// Sets the value; `nil` deletes the key.
    func setValue(_ value: PreferenceValue?, forKey key: String)
    /// Writes pending changes and reads the latest values from disk.
    func synchronize()
}

/// Restarts the macOS Dock process so it reads its preferences again.
public protocol DockRestarter: AnyObject {
    func restartDock()
}

/// The values of `com.apple.dock` before FreeDesk changed them. `nil` means
/// the key was not set; restoring deletes it.
public struct MacDockBackup: Equatable, Sendable, Codable {
    public struct Entry: Equatable, Sendable, Codable {
        public var key: String
        public var value: PreferenceValue?
    }
    public var format: Int
    public var savedAt: Date
    /// The FreeDesk process that saved it.
    public var ownerPid: Int32
    public var entries: [Entry]

    public func value(forKey key: String) -> PreferenceValue? { entries.first { $0.key == key }?.value }
}

/// Hides the macOS Dock while FreeDesk runs and restores it afterwards.
///
/// FreeDesk sets `autohide = true` and `autohide-delay = 1000` in
/// `com.apple.dock` and restarts the Dock, so the macOS Dock does not appear
/// on any display. Before the first change it saves the earlier values of
/// `autohide`, `autohide-delay` and `autohide-time-modifier` (and which of
/// them were not set) to `macos-dock-backup.json`.
///
/// The backup file exists exactly while the macOS Dock settings are
/// FreeDesk's: `hide()` writes it before it changes a value, and `restore()`
/// deletes it only after the earlier values are back. So any process that
/// finds the file (FreeDesk at start, `FreeDeskDockGuard` after FreeDesk
/// exited) knows that a restore is due.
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

    public func readBackup() throws -> MacDockBackup? {
        guard hasBackup else { return nil }
        let data = try Data(contentsOf: backupURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MacDockBackup.self, from: data)
    }

    /// True when every value FreeDesk sets is in place.
    public func isHidden() -> Bool {
        store.synchronize()
        return Self.hiddenValues.allSatisfy { key, value in Self.equal(store.value(forKey: key), value) }
    }

    /// Saves the current values (when no backup exists yet), sets FreeDesk's
    /// values and restarts the Dock when a value changed.
    public func hide(ownerPid: Int32) throws {
        store.synchronize()
        if !hasBackup {
            try writeBackup(currentBackup(ownerPid: ownerPid))
        }
        var changed = false
        for (key, value) in Self.hiddenValues where !Self.equal(store.value(forKey: key), value) {
            store.setValue(value, forKey: key)
            changed = true
        }
        store.synchronize()
        if changed {
            log("macOS Dock: autohide on, delay 1000 s; restarting the Dock")
            restarter.restartDock()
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

    /// Puts the saved values back, restarts the Dock and deletes the backup.
    /// Does nothing when there is no backup. Returns true when it restored.
    @discardableResult
    public func restore() throws -> Bool {
        guard let backup = try readBackup() else { return false }
        store.synchronize()
        for key in Self.savedKeys {
            store.setValue(backup.value(forKey: key), forKey: key)
        }
        store.synchronize()
        restarter.restartDock()
        try FileManager.default.removeItem(at: backupURL)
        log("macOS Dock: settings restored from the backup of \(ISO8601DateFormatter().string(from: backup.savedAt))")
        return true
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
        return MacDockBackup(format: 1, savedAt: Date(), ownerPid: ownerPid, entries: entries)
    }

    private func writeBackup(_ backup: MacDockBackup) throws {
        try FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(backup).write(to: backupURL, options: .atomic)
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

    public func synchronize() {
        CFPreferencesAppSynchronize(domain)
    }
}

/// Restarts the Dock with `killall Dock`; macOS starts it again at once.
public final class KillallDockRestarter: DockRestarter {
    public init() {}
    public func restartDock() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            FileHandle.standardError.write(Data("macOS Dock: killall Dock failed: \(error)\n".utf8))
        }
    }
}

/// An exclusive lock on a file (`flock`), held by the one process that
/// manages the macOS Dock settings. The system releases it when the process
/// exits, crashes included.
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
