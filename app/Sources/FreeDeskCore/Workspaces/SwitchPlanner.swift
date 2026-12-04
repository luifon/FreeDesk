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

        public init(window: WindowKey, unminimize: Bool, frame: CGRect?, source: FrameSource) {
            self.window = window
            self.unminimize = unminimize
            self.frame = frame
            self.source = source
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
    public static func plan(state: WorkspaceState, from: String, to: String, observed: [ObservedWindow],
                            connectedDisplays: Set<String>, layouts: SavedLayouts) -> SwitchPlan {
        var seen: [WindowKey: ObservedWindow] = [:]
        for w in observed { seen[WindowKey(pid: w.pid, windowId: w.windowId)] = w }
        var unreachable = 0

        var minimize: [WindowKey] = []
        if from != to {
            for r in state.alive(in: from) {
                let ref = WindowKey(pid: r.pid, windowId: r.windowId)
                guard let w = seen[ref], w.app == r.app else { unreachable += 1; continue }
                if !w.isMinimized && !w.isFullScreen { minimize.append(ref) }
            }
        }

        let layout = layouts.layout(for: to)
        var taken = Set<Int>()
        var steps: [(SwitchPlan.Restore, Int?)] = []
        for r in state.alive(in: to).sorted(by: { ($0.app, $0.creationRank) < ($1.app, $1.creationRank) }) {
            let ref = WindowKey(pid: r.pid, windowId: r.windowId)
            guard let w = seen[ref], w.app == r.app else { unreachable += 1; continue }
            if w.isFullScreen { continue }
            // The operator minimized it in this workspace: it stays so.
            if w.isMinimized && r.minimized { continue }
            var frame: CGRect?
            var source = FrameSource.noTarget
            if let d = r.display, connectedDisplays.contains(d) {
                frame = r.frame
                source = .record
            } else if let layout,
                      let i = SavedLayoutMatcher.entry(app: r.app, title: r.title, document: r.document, layout: layout,
                                                       connected: connectedDisplays, taken: taken) {
                taken.insert(i)
                frame = layout.windows[i].frame.rect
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
            steps.append((SwitchPlan.Restore(window: ref, unminimize: w.isMinimized, frame: frame, source: source), r.zIndex))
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
            return !w.isFullScreen && !(w.isMinimized && r.minimized)
        }
        var front: WindowKey?
        var frontIndex = Int.max
        for r in visible {
            guard let z = r.zIndex, z < frontIndex else { continue }
            frontIndex = z
            front = WindowKey(pid: r.pid, windowId: r.windowId)
        }
        return SwitchPlan(from: from, to: to, minimize: minimize, restore: steps.map(\.0), front: front,
                          unreachable: unreachable)
    }

    /// Starts a switch in the state: the leaving workspace's records were
    /// updated by the last scan; the target becomes active and the switch
    /// is marked pending until `finish`.
    public static func begin(_ state: inout WorkspaceState, to: String, now: Date) -> PendingSwitch {
        let pending = PendingSwitch(from: state.active, to: to, startedAt: now)
        state.active = to
        for i in state.records.indices where state.records[i].workspace == to { state.records[i].shownSinceActive = false }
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
    public static func plan(state: WorkspaceState, observed: [ObservedWindow], connected: Set<String>) -> [SwitchPlan.Restore] {
        var seen: [WindowKey: ObservedWindow] = [:]
        for w in observed { seen[WindowKey(pid: w.pid, windowId: w.windowId)] = w }
        var out: [SwitchPlan.Restore] = []
        for r in state.alive(in: state.active) {
            guard let d = r.display, connected.contains(d), let displaced = r.displacedFrame else { continue }
            let ref = WindowKey(pid: r.pid, windowId: r.windowId)
            guard let w = seen[ref], !w.isMinimized, !w.isFullScreen, WindowMatcher.near(displaced, w.frame) else { continue }
            out.append(SwitchPlan.Restore(window: ref, unminimize: false, frame: r.frame, source: .record))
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
                            frame: SavedWindow.Frame(r.frame))
            }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return WorkspaceLayout(workspace: workspace, savedAt: f.string(from: savedAt), windows: windows)
    }
}
