import CoreGraphics
import Foundation

/// Where a restored window's frame comes from.
public enum FrameSource: String, Equatable, Sendable {
    /// The automatic record: where the window was when its workspace was
    /// left.
    case record
    /// The saved layout ("Save layout"), because the record's display is
    /// not connected.
    case savedLayout
    /// The window is already there.
    case unchanged
    /// Neither the record's display nor a saved-layout entry is available:
    /// the window stays where macOS put it.
    case noTarget
}

/// What a workspace switch does to the windows.
public struct SwitchPlan: Equatable, Sendable {
    public struct Restore: Equatable, Sendable {
        public var window: WindowKey
        public var unminimize: Bool
        /// The frame to set; `nil` leaves position and size.
        public var frame: CGRect?
        public var source: FrameSource
        /// The usable frame of the display the window goes to. An app that
        /// keeps another size gets its position corrected with its actual
        /// size inside this frame.
        public var display: CGRect?

        public init(window: WindowKey, unminimize: Bool, frame: CGRect?, source: FrameSource, display: CGRect? = nil) {
            self.window = window
            self.unminimize = unminimize
            self.frame = frame
            self.source = source
            self.display = display
        }
    }

    public var from: String
    public var to: String
    /// Windows of the leaving workspace that are on screen, on every display.
    public var minimize: [WindowKey]
    /// Windows of the target workspace, from back to front.
    public var restore: [Restore]
    /// The window that was in front when the target workspace was left; it
    /// is raised last.
    public var front: WindowKey?
    /// Windows of the two workspaces that the switch cannot reach: on
    /// another macOS Space (Accessibility lists only the current Space) or
    /// in an app that does not answer.
    public var unreachable: Int
    /// The windows behind `unreachable`. Their goals stay in the records
    /// until a later scan reaches them.
    public var unreachableWindows: [WindowKey] = []
}

/// Plans a workspace switch from the window records (plan part P5).
///
/// - Every on-screen window of the leaving workspace is minimized, on every
///   display. Nothing is moved off-screen: a minimized window stays
///   reachable from its app's Window menu whatever happens to FreeDesk.
/// - Every window of the target workspace is un-minimized, unless the
///   operator had minimized it himself, and goes back to the frame in its
///   record. When the record's display is not connected, the saved layout's
///   entry for the window is used; without one the window stays where macOS
///   put it.
/// - Full-screen windows (own Space) are not touched.
/// - Windows that belong to no workspace (FreeDesk's own, system windows,
///   apps hidden from the Dock) have no record and are not touched.
public enum SwitchPlanner {
    /// `displays`: the usable frame of each connected display, by UUID.
    public static func plan(state: WorkspaceState, from: String, to: String, observed: [ObservedWindow],
                            displays: [String: CGRect], layouts: SavedLayouts) -> SwitchPlan {
        let connectedDisplays = Set(displays.keys)
        var seen: [WindowKey: ObservedWindow] = [:]
        for w in observed { seen[WindowKey(pid: w.pid, windowId: w.windowId)] = w }
        var unreachable = 0
        var unreachableWindows: [WindowKey] = []

        var minimize: [WindowKey] = []
        if from != to {
            for r in state.alive(in: from) {
                let ref = WindowKey(pid: r.pid, windowId: r.windowId)
                guard let w = seen[ref], w.app == r.app else { unreachable += 1; unreachableWindows.append(ref); continue }
                if !w.isMinimized && !w.isFullScreen { minimize.append(ref) }
            }
        }

        let layout = layouts.layout(for: to)
        var taken = Set<Int>()
        var steps: [(SwitchPlan.Restore, Int?)] = []
        for r in state.alive(in: to).sorted(by: { ($0.app, $0.creationRank) < ($1.app, $1.creationRank) }) {
            let ref = WindowKey(pid: r.pid, windowId: r.windowId)
            guard let w = seen[ref], w.app == r.app else { unreachable += 1; unreachableWindows.append(ref); continue }
            if w.isFullScreen { continue }
            // The operator or its app minimized it (FreeDesk did not): it
            // stays so. An app can hide a window by minimizing it and
            // ordering it out; un-minimizing it would show it.
            if w.isMinimized && r.staysMinimized { continue }
            var frame: CGRect?
            var display: CGRect?
            var source = FrameSource.noTarget
            // On screen on no display: its app moved it off every display
            // (to hide it); it stays there.
            let offScreen = !w.isMinimized && w.display == nil
            if offScreen {
                // No frame.
            } else if let d = r.display, let current = displays[d] {
                // The display may be connected in another place of the
                // arrangement now: the frame moves with it and stays on it.
                frame = ScreenPlacement.place(r.frame, recordedDisplay: r.displayFrame, current: current)
                display = current
                source = .record
            } else if r.display != nil, // nil: its app put the window on no display; it stays there.
                      let layout,
                      let i = SavedLayoutMatcher.entry(app: r.app, title: r.title, document: r.document, layout: layout,
                                                       connected: connectedDisplays, taken: taken),
                      let current = displays[layout.windows[i].display] {
                taken.insert(i)
                let entry = layout.windows[i]
                frame = ScreenPlacement.place(entry.frame.rect, recordedDisplay: entry.displayFrame?.rect, current: current)
                display = current
                source = .savedLayout
            }
            // A minimized window comes back to the frame it had (measured on
            // 2026-12-04: 20 of 20 switches); a frame is set only where the
            // record differs from it. Calls during the restore animation
            // wait for the app.
            if let f = frame, WindowRegistry.sameFrame(f, w.frame) {
                frame = nil
                source = .unchanged
            }
            guard w.isMinimized || frame != nil else { continue }
            steps.append((SwitchPlan.Restore(window: ref, unminimize: w.isMinimized, frame: frame, source: source,
                                             display: display), r.zIndex))
        }
        // Back to front: windows without a known order first, then from the
        // largest index (back) to 0 (front).
        steps.sort { a, b in
            switch (a.1, b.1) {
            case (nil, nil): return false
            case (nil, _): return true
            case (_, nil): return false
            case let (x?, y?): return x > y
            }
        }
        let visible = state.alive(in: to).filter { r in
            guard let w = seen[WindowKey(pid: r.pid, windowId: r.windowId)] else { return false }
            return !w.isFullScreen && !(w.isMinimized && r.staysMinimized)
        }
        var front: WindowKey?
        var frontIndex = Int.max
        for r in visible {
            guard let z = r.zIndex, z < frontIndex else { continue }
            frontIndex = z
            front = WindowKey(pid: r.pid, windowId: r.windowId)
        }
        return SwitchPlan(from: from, to: to, minimize: minimize, restore: steps.map(\.0), front: front,
                          unreachable: unreachable, unreachableWindows: unreachableWindows)
    }

    /// Starts a switch in the state: the leaving workspace's records were
    /// updated by the last scan; the target becomes active, the switch is
    /// marked pending until `finish`, and every live window of the two
    /// workspaces gets its goal (leaving: minimized; target: on screen,
    /// except the ones the operator minimized). A goal stays until a scan
    /// sees the window in that state, also across a FreeDesk restart, so
    /// windows that the switch could not reach are handled when they can be.
    public static func begin(_ state: inout WorkspaceState, to: String, now: Date) -> PendingSwitch {
        let from = state.active
        let pending = PendingSwitch(from: from, to: to, startedAt: now)
        state.active = to
        for i in state.records.indices where state.records[i].isAlive {
            if state.records[i].workspace == to {
                state.records[i].shownSinceActive = false
                state.records[i].goal = state.records[i].staysMinimized ? nil : .visible
            } else if state.records[i].workspace == from && from != to {
                state.records[i].goal = .minimized
            }
        }
        state.pendingSwitch = pending
        return pending
    }

    public static func finish(_ state: inout WorkspaceState) {
        state.pendingSwitch = nil
    }
}

/// Moves windows back to a display that was connected again.
///
/// On a display removal macOS moves its windows to the remaining displays.
/// Their records keep the frame on the removed display and note where macOS
/// put them (`displacedFrame`, see `WindowRegistry.follow`). When a display
/// with the same UUID is connected again, the active workspace's windows
/// that are still where macOS put them go back to their recorded frames; the
/// other workspaces' windows go back at their next switch.
public enum DisplayReturn {
    public static func plan(state: WorkspaceState, observed: [ObservedWindow], displays: [String: CGRect]) -> [SwitchPlan.Restore] {
        var seen: [WindowKey: ObservedWindow] = [:]
        for w in observed { seen[WindowKey(pid: w.pid, windowId: w.windowId)] = w }
        var out: [SwitchPlan.Restore] = []
        for r in state.alive(in: state.active) {
            guard let d = r.display, let current = displays[d], let displaced = r.displacedFrame else { continue }
            let ref = WindowKey(pid: r.pid, windowId: r.windowId)
            // A window on no display was moved there by its app: not moved.
            guard let w = seen[ref], !w.isMinimized, !w.isFullScreen, w.display != nil,
                  WindowMatcher.near(displaced, w.frame) else { continue }
            out.append(SwitchPlan.Restore(window: ref, unminimize: false,
                                          frame: ScreenPlacement.place(r.frame, recordedDisplay: r.displayFrame, current: current),
                                          source: .record, display: current))
        }
        return out
    }
}

/// Chooses saved-layout entries for windows.
public enum SavedLayoutMatcher {
    /// The entry for a window of `app`: on a connected display, not taken by
    /// another window; preferring the same document, then the same title,
    /// then the same normalized title, then the first free entry of the app.
    public static func entry(app: String, title: String?, document: String?, layout: WorkspaceLayout,
                             connected: Set<String>, taken: Set<Int>) -> Int? {
        let candidates = layout.windows.indices.filter { i in
            let s = layout.windows[i]
            return s.app == app && connected.contains(s.display) && !taken.contains(i)
        }
        if let doc = WindowMatcher.nonEmpty(document),
           let i = candidates.first(where: { layout.windows[$0].document == doc }) { return i }
        if let t = WindowMatcher.nonEmpty(title),
           let i = candidates.first(where: { layout.windows[$0].title == t }) { return i }
        let n = WindowMatcher.normalize(title)
        if !n.isEmpty, let i = candidates.first(where: { WindowMatcher.normalize(layout.windows[$0].title) == n }) { return i }
        return candidates.first
    }

    /// The entries that live windows already stand on (frame within 8
    /// points), so a new window does not go on top of one of them.
    public static func taken(layout: WorkspaceLayout, by records: [WindowRecord]) -> Set<Int> {
        var out = Set<Int>()
        for r in records {
            if let i = layout.windows.indices.first(where: { !out.contains($0) && layout.windows[$0].app == r.app
                && WindowMatcher.near(layout.windows[$0].frame.rect, r.frame) }) {
                out.insert(i)
            }
        }
        return out
    }

    /// "Save layout": every live window of the workspace with its recorded
    /// display and frame, in app and creation order.
    public static func build(workspace: String, state: WorkspaceState, savedAt: Date) -> WorkspaceLayout {
        let windows = state.alive(in: workspace)
            .filter { $0.display != nil }
            .sorted { ($0.app, $0.creationRank) < ($1.app, $1.creationRank) }
            .map { r in
                SavedWindow(app: r.app, title: r.title, document: r.document, display: r.display!,
                            frame: SavedWindow.Frame(r.frame), displayFrame: r.displayFrame.map(SavedWindow.Frame.init))
            }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return WorkspaceLayout(workspace: workspace, savedAt: f.string(from: savedAt), windows: windows)
    }
}
