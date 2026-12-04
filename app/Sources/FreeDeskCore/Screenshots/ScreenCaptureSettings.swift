import Foundation

/// Why a change to the macOS screenshot settings did not complete. In every
/// case the backup file stays, so a later restore can use it.
public enum ScreenCaptureError: Error, Equatable, CustomStringConvertible {
    /// The backup file cannot be read or is not valid JSON.
    case backupUnreadable(String)
    /// The backup file is readable but its content is not a complete,
    /// known backup.
    case backupInvalid(String)
    /// macOS reported that the preferences could not be written.
    case syncFailed
    /// A value read back after writing differs from the intended value.
    case notVerified(key: String, expected: String, actual: String)
    /// The screenshot folder does not exist and could not be made.
    case folderUnavailable(String)

    public var description: String {
        switch self {
        case .backupUnreadable(let s): return "the screenshot settings backup cannot be read: \(s)"
        case .backupInvalid(let s): return "the screenshot settings backup is not a valid backup: \(s)"
        case .syncFailed: return "macOS did not write the com.apple.screencapture preferences"
        case let .notVerified(key, expected, actual):
            return "com.apple.screencapture \(key) is \(actual) after writing \(expected)"
        case .folderUnavailable(let s): return "the screenshot folder cannot be used: \(s)"
        }
    }
}

/// Makes macOS save screenshots (⇧⌘3, ⇧⌘4, ⇧⌘5) to FreeDesk's screenshot
/// folder at once, and puts the earlier settings back.
///
/// FreeDesk sets three keys of `com.apple.screencapture`:
///
/// - `location-screenshot`: the folder. macOS 27 reads this key (checked on
///   2026-12-04 with ⇧⌘3: the older key alone did not move the files).
/// - `location`: the same folder, for macOS versions before the key above.
/// - `show-thumbnail = false`: no floating preview. With the preview, macOS
///   writes the file only when the preview goes away (6.4 s in the same
///   check); without it, 0.4 s after the key press.
///
/// macOS reads these keys at every capture; no process needs a restart
/// (checked in the same session).
///
/// Before the first change FreeDesk saves the earlier values of the three
/// keys (and which were not set) to `screencapture-backup.json`, in the
/// format of `PreferenceBackup`. The backup exists while the settings may be
/// FreeDesk's. `restore()` deletes it only after it read the restored
/// values back. Unlike the macOS Dock settings, these settings stay when
/// FreeDesk quits, so screenshots keep going to the folder; they are restored
/// when the user turns the setting off in Settings (or removes the widget
/// from every workspace) and by `freedesk-off`.
public final class ScreenCaptureSettings {
    public static let domain = "com.apple.screencapture"
    public static let savedKeys = ["location-screenshot", "location", "show-thumbnail"]
    public static let backupFileName = "screencapture-backup.json"
    /// `freedesk-off` takes the same lock (`lockf`) while it restores.
    public static let lockFileName = "screencapture.lock"

    public let backupURL: URL
    public let lockURL: URL
    private let store: PreferenceStore
    private let log: (String) -> Void

    public init(supportDirectory: URL, store: PreferenceStore, log: @escaping (String) -> Void = { _ in }) {
        backupURL = supportDirectory.appendingPathComponent(Self.backupFileName)
        lockURL = supportDirectory.appendingPathComponent(Self.lockFileName)
        self.store = store
        self.log = log
    }

    /// The values FreeDesk sets for `folder` (an absolute path).
    public static func values(folder: String) -> [(String, PreferenceValue)] {
        [("location-screenshot", .string(folder)), ("location", .string(folder)), ("show-thumbnail", .bool(false))]
    }

    public var hasBackup: Bool { FileManager.default.fileExists(atPath: backupURL.path) }

    /// The backup, or `nil` when there is none. Throws when the file exists
    /// but is unreadable or invalid; the file is left as it is.
    public func readBackup() throws -> PreferenceBackup? {
        guard hasBackup else { return nil }
        let data: Data
        do { data = try Data(contentsOf: backupURL) } catch {
            throw ScreenCaptureError.backupUnreadable(error.localizedDescription)
        }
        do {
            return try PreferenceBackup.decode(data, keys: Self.savedKeys)
        } catch PreferenceBackupError.unreadable(let s) {
            throw ScreenCaptureError.backupUnreadable(s)
        } catch PreferenceBackupError.invalid(let s) {
            throw ScreenCaptureError.backupInvalid(s)
        }
    }

    /// True when every value FreeDesk sets for `folder` is in place.
    public func isApplied(folder: String) -> Bool {
        _ = store.synchronize()
        return Self.values(folder: folder).allSatisfy { key, value in MacDockSettings.equal(store.value(forKey: key), value) }
    }

    /// Saves the current values (when no backup exists yet), sets FreeDesk's
    /// values for `folder` and reads them back. Returns true when a value
    /// changed. The folder must exist.
    @discardableResult
    public func apply(folder: String, ownerPid: Int32) throws -> Bool {
        _ = store.synchronize()
        if !hasBackup {
            let backup = currentBackup(ownerPid: ownerPid)
            try writeBackup(backup)
            // Only a backup that reads back equal is a backup.
            guard try readBackup() == backup else {
                throw ScreenCaptureError.backupInvalid("the backup read back differs from the one written")
            }
        } else {
            _ = try readBackup()
        }
        let target = Self.values(folder: folder)
        var changed = false
        for (key, value) in target where !MacDockSettings.equal(store.value(forKey: key), value) {
            store.setValue(value, forKey: key)
            changed = true
        }
        guard store.synchronize() else { throw ScreenCaptureError.syncFailed }
        try verify(target.map { PreferenceBackup.Entry(key: $0.0, value: $0.1) })
        if changed { log("screenshots: macOS saves screenshots to \(folder); floating preview off") }
        return changed
    }

    /// Puts the saved values back, reads them back, and only then deletes
    /// the backup. Does nothing when there is no backup. Returns true when
    /// it restored.
    @discardableResult
    public func restore() throws -> Bool {
        guard let backup = try readBackup() else { return false }
        _ = store.synchronize()
        for entry in backup.entries { store.setValue(entry.value, forKey: entry.key) }
        guard store.synchronize() else { throw ScreenCaptureError.syncFailed }
        try verify(backup.entries)
        try FileManager.default.removeItem(at: backupURL)
        log("screenshots: macOS screenshot settings restored and checked (backup of \(ISO8601DateFormatter().string(from: backup.savedAt)))")
        return true
    }

    /// The current values as a backup. When there is no backup and the
    /// values are already FreeDesk's (the user set the same folder, or a
    /// backup was deleted by hand), they are saved as they are: FreeDesk
    /// cannot know other earlier values, and a restore then changes nothing.
    func currentBackup(ownerPid: Int32) -> PreferenceBackup {
        let entries = Self.savedKeys.map { PreferenceBackup.Entry(key: $0, value: store.value(forKey: $0)) }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        return PreferenceBackup(savedAt: now, ownerPid: ownerPid, entries: entries)
    }

    private func writeBackup(_ backup: PreferenceBackup) throws {
        try FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try backup.encoded().write(to: backupURL, options: .atomic)
    }

    private func verify(_ entries: [PreferenceBackup.Entry]) throws {
        _ = store.synchronize()
        for entry in entries {
            let actual = store.value(forKey: entry.key)
            guard MacDockSettings.equal(actual, entry.value) else {
                throw ScreenCaptureError.notVerified(key: entry.key, expected: MacDockSettings.describe(entry.value),
                                                     actual: MacDockSettings.describe(actual))
            }
        }
    }

    /// Makes `path` (with `~` expanded) when it is missing. Returns the
    /// absolute, standardized path. Throws when the path exists and is not
    /// a folder, or cannot be made.
    public static func prepareFolder(_ path: String, home: String = NSHomeDirectory()) throws -> String {
        let absolute = expand(path, home: home)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: absolute, isDirectory: &isDir) {
            guard isDir.boolValue else { throw ScreenCaptureError.folderUnavailable("\(absolute) is a file, not a folder") }
            return absolute
        }
        do {
            try FileManager.default.createDirectory(atPath: absolute, withIntermediateDirectories: true)
        } catch {
            throw ScreenCaptureError.folderUnavailable("\(absolute) cannot be made: \(error.localizedDescription)")
        }
        return absolute
    }

    /// `~` and `~/…` against `home`; the result is standardized and has no
    /// trailing slash.
    public static func expand(_ path: String, home: String = NSHomeDirectory()) -> String {
        var p = path.trimmingCharacters(in: .whitespaces)
        if p == "~" { p = home } else if p.hasPrefix("~/") { p = home + p.dropFirst(1) }
        return (p as NSString).standardizingPath
    }
}
