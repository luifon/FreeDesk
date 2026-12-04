import Foundation

/// One running app process, as the Dock model sees it.
///
/// The app fills these from `NSWorkspace.runningApplications` (regular apps
/// only: apps with a macOS Dock icon) and the process's start arguments.
public struct RunningProcess: Equatable, Sendable {
    public var pid: Int32
    public var bundleId: String?
    /// The app's display name, for example `Google Chrome`.
    public var name: String
    /// Path of the app bundle, for example `/Applications/Mail.app`.
    public var bundlePath: String?
    /// Seconds since the reference date when the process started; `nil`
    /// when macOS does not report it. Running apps that are not pinned are
    /// shown in start order.
    public var launchTime: Double?
    /// The process's start arguments (without the executable path); `nil`
    /// when they cannot be read.
    public var arguments: [String]?

    public init(pid: Int32, bundleId: String?, name: String, bundlePath: String? = nil,
                launchTime: Double? = nil, arguments: [String]? = nil) {
        self.pid = pid
        self.bundleId = bundleId
        self.name = name
        self.bundlePath = bundlePath
        self.launchTime = launchTime
        self.arguments = arguments
    }

    /// Start order: start time, then process id. Processes without a start
    /// time come first, because macOS reports none for apps started before
    /// the login session finished.
    public static func startOrder(_ a: RunningProcess, _ b: RunningProcess) -> Bool {
        switch (a.launchTime, b.launchTime) {
        case let (x?, y?) where x != y: return x < y
        case (nil, _?): return true
        case (_?, nil): return false
        default: return a.pid < b.pid
        }
    }
}
