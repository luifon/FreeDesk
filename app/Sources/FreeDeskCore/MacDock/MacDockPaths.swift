import Foundation

extension FreeDeskPaths {
    /// The macOS Dock values from before FreeDesk changed them
    /// (`MacDockSettings`). Exists only while FreeDesk's values are in place.
    public var macDockBackup: URL { supportDirectory.appendingPathComponent(MacDockSettings.backupFileName) }
    /// Held (`flock`) by the process that manages the macOS Dock settings.
    public var macDockLock: URL { supportDirectory.appendingPathComponent(MacDockSettings.lockFileName) }
    /// Programs that the turn-off and turn-on commands run, if present:
    /// `after-off` and `before-on`. They are the operator's own files (for
    /// example to start a fallback notch app) and are never in the repo.
    public var hooksDirectory: URL { supportDirectory.appendingPathComponent("hooks", isDirectory: true) }
}
