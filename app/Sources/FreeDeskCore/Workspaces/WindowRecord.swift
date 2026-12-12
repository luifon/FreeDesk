import CoreGraphics
import Foundation

/// One window of another app as a scan of the window list sees it: an
/// accessibility window (`kAXWindowsAttribute`) with its window-server id.
///
/// Frames are in global screen coordinates with the origin at the top left
/// of the main display (the Accessibility API's coordinates).
public struct ObservedWindow: Equatable, Sendable {
    /// Window-server id (from `_AXUIElementGetWindow`).
    public var windowId: UInt32
    public var pid: Int32
    /// The app key: a bundle id, `instance:<id>` for a process that an
    /// instance rule matches, or `pid:<n>` for a process without a bundle id.
    /// The same key as `SavedWindow.app`.
    public var app: String
    public var title: String?
    /// `kAXDocumentAttribute`: the file URL of the window's document, when
    /// the app gives one.
    public var document: String?
    public var subrole: String?
    public var frame: CGRect
    /// UUID of the display that holds the largest part of the frame.
    public var display: String?
    public var isMinimized: Bool
    /// `AXFullScreen`: the window has its own full-screen Space.
    public var isFullScreen: Bool
    /// Position in the window server's front-to-back order of the windows on
    /// screen (0 is the front window); `nil` for a window that is not drawn
    /// now (minimized).
    public var zIndex: Int?
    /// The focused window of the frontmost app: the window the operator
    /// works in.
    public var isFocused: Bool

    public init(windowId: UInt32, pid: Int32, app: String, title: String? = nil, document: String? = nil,
                subrole: String? = "AXStandardWindow", frame: CGRect, display: String?,
                isMinimized: Bool = false, isFullScreen: Bool = false, zIndex: Int? = nil, isFocused: Bool = false) {
        self.isFocused = isFocused
        self.windowId = windowId
        self.pid = pid
        self.app = app
        self.title = title
        self.document = document
        self.subrole = subrole
        self.frame = frame
        self.display = display
        self.isMinimized = isMinimized
        self.isFullScreen = isFullScreen
        self.zIndex = zIndex
    }
}

/// What FreeDesk knows about one window: its workspace and where it belongs.
///
/// `frame` and `display` are the automatic record: the window's position and
/// size the last time it was shown in its workspace. While the window is in
/// the active workspace they follow the window. When the record's display is
/// disconnected, they keep the frame on that display (the target for its
/// return) and `displacedFrame` holds where macOS put the window.
public struct WindowRecord: Codable, Equatable, Sendable {
    public var windowId: UInt32
    public var pid: Int32
    public var app: String
    public var title: String?
    public var document: String?
    public var subrole: String?
    /// The workspace id from `config.json`.
    public var workspace: String
    public var frame: CGRect
    public var display: String?
    /// The usable frame of `display` when `frame` was recorded (global
    /// coordinates). A display that is connected again in another place
    /// moves the frame with it (`ScreenPlacement`). `nil` in records written
    /// before this field existed.
    public var displayFrame: CGRect?
    /// What the last switch wants for this window, until a scan sees it:
    /// minimized (its workspace was left) or on screen (its workspace was
    /// entered). Written to `windows.json` before the first window action,
    /// so it survives a FreeDesk restart.
    public var goal: WindowGoal?
    /// Where macOS put the window while `display` was disconnected.
    public var displacedFrame: CGRect?
    /// The operator minimized the window in its own workspace. A switch to
    /// that workspace leaves it minimized.
    public var minimized: Bool
    /// FreeDesk saw the window on screen since its workspace last became
    /// active. Only such a window that is later seen minimized counts as
    /// minimized by the operator; a window that a switch is still restoring
    /// does not. Optional so that older `windows.json` files still read.
    public var shownSinceActive: Bool?
    /// Who minimized the window, as far as FreeDesk knows: `true` when
    /// FreeDesk minimized it (a switch, a window rule, "Move to", a
    /// re-minimize), `false` when a scan found it minimized and FreeDesk had
    /// not done it (its app or the operator did), `nil` when the window was
    /// on screen at the last scan. FreeDesk un-minimizes only a window that
    /// it minimized itself: an app can hide a window by minimizing it and
    /// ordering it out, and un-minimizing such a window puts it on screen
    /// (measured 2026-12-12). Optional so that older `windows.json` files
    /// still read.
    public var minimizedByFreeDesk: Bool?
    /// The workspace the window had before a window rule moved it (for a
    /// new window: the workspace that was active when it appeared). When no
    /// rule matches the window any more, it goes back there. `nil` when no
    /// rule moved it.
    public var ruleOrigin: String?
    /// Front-to-back position when the window was last on screen in its
    /// workspace (0 is the front window). A switch restores the windows from
    /// back to front, so the front window ends at the front again.
    public var zIndex: Int?
    /// Position of the window among its app's windows, ordered by window id
    /// (the window server gives increasing ids, so this is creation order).
    public var creationRank: Int
    public var firstSeen: Date
    public var lastSeen: Date
    /// Set when the window is no longer in the window list. The record is
    /// kept so a recreated window can be matched to it (`WindowMatcher`).
    public var goneSince: Date?

    public var isAlive: Bool { goneSince == nil }

    /// A switch to the window's workspace leaves it minimized: the operator
    /// minimized it there, or its app minimized it (FreeDesk did not).
    public var staysMinimized: Bool { minimized || minimizedByFreeDesk == false }

    public init(windowId: UInt32, pid: Int32, app: String, title: String? = nil, document: String? = nil,
                subrole: String? = "AXStandardWindow", workspace: String, frame: CGRect, display: String?,
                displacedFrame: CGRect? = nil, minimized: Bool = false, zIndex: Int? = nil, creationRank: Int = 0,
                firstSeen: Date, lastSeen: Date, goneSince: Date? = nil) {
        self.windowId = windowId
        self.pid = pid
        self.app = app
        self.title = title
        self.document = document
        self.subrole = subrole
        self.workspace = workspace
        self.frame = frame
        self.display = display
        self.displacedFrame = displacedFrame
        self.minimized = minimized
        self.zIndex = zIndex
        self.creationRank = creationRank
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.goneSince = goneSince
    }

    /// The record describes `w`: same window id, process and app. The app is
    /// compared too, because window ids and process ids start again after a
    /// Mac restart.
    public func describes(_ w: ObservedWindow) -> Bool {
        windowId == w.windowId && pid == w.pid && app == w.app
    }
}

/// The state a switch wants for one window.
public enum WindowGoal: String, Codable, Equatable, Sendable {
    case minimized
    case visible
}

/// A switch that started and has not finished. It is written to
/// `windows.json` before the first window changes, so a FreeDesk that
/// stopped during a switch finishes it at its next start.
public struct PendingSwitch: Codable, Equatable, Sendable {
    public var from: String
    public var to: String
    public var startedAt: Date

    public init(from: String, to: String, startedAt: Date) {
        self.from = from
        self.to = to
        self.startedAt = startedAt
    }
}

/// The contents of `windows.json`: the active workspace and the window
/// records. Window ids stay valid while the apps run, so a FreeDesk restart
/// keeps every window's workspace.
public struct WorkspaceState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    /// The active workspace id; empty before the first start.
    public var active: String
    public var pendingSwitch: PendingSwitch?
    public var records: [WindowRecord]
    /// The records carry `minimizedByFreeDesk`. Absent in files written
    /// before 2026-12-12; `migrateOwnership` sets it once when such a file
    /// is read. Older FreeDesk versions ignore the key.
    public var ownershipRecorded: Bool?

    public init(schemaVersion: Int = WorkspaceState.currentSchemaVersion, active: String = "",
                pendingSwitch: PendingSwitch? = nil, records: [WindowRecord] = []) {
        self.schemaVersion = schemaVersion
        self.active = active
        self.pendingSwitch = pendingSwitch
        self.records = records
        self.ownershipRecorded = true
    }

    /// For a file from before `minimizedByFreeDesk`: a window of another
    /// workspace, or one that a switch still wants on screen, was minimized
    /// by FreeDesk (a switch was the only thing that minimized such
    /// windows); a window of the active workspace minimized by hand was
    /// minimized by the operator. Done once, whether or not a scan reaches
    /// the window soon (its app may not answer at first).
    public mutating func migrateOwnership() {
        guard ownershipRecorded != true else { return }
        for i in records.indices where records[i].isAlive && records[i].minimizedByFreeDesk == nil {
            let r = records[i]
            if r.workspace != active || r.goal == .visible {
                records[i].minimizedByFreeDesk = true
            } else if r.minimized {
                records[i].minimizedByFreeDesk = false
            }
        }
        ownershipRecorded = true
    }

    /// The live record of a window, if any.
    public func record(windowId: UInt32, pid: Int32) -> WindowRecord? {
        records.first { $0.isAlive && $0.windowId == windowId && $0.pid == pid }
    }

    /// The live records of one workspace.
    public func alive(in workspace: String) -> [WindowRecord] {
        records.filter { $0.isAlive && $0.workspace == workspace }
    }
}
