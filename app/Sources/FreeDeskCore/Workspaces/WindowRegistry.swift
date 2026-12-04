import CoreGraphics
import Foundation

/// One scan of the windows, as `WindowRegistry.reconcile` needs it.
public struct WindowScan: Sendable {
    /// Standard windows of the apps that take part in workspaces, on the
    /// current macOS Space and minimized ones (Accessibility lists only
    /// those).
    public var observed: [ObservedWindow]
    /// Every window id the window server lists, on every Space. A record
    /// whose window is in this set but not observed (another Space) stays
    /// as it is.
    public var aliveWindowIds: Set<UInt32>
    /// Processes that did not answer Accessibility: their records stay as
    /// they are.
    public var unresponsivePids: Set<Int32>
    /// The app key of every process that takes part in workspaces.
    public var runningApps: [Int32: String]
    /// UUIDs of the connected displays.
    public var connectedDisplays: Set<String>
    public var now: Date

    public init(observed: [ObservedWindow], aliveWindowIds: Set<UInt32>? = nil, unresponsivePids: Set<Int32> = [],
                runningApps: [Int32: String]? = nil, connectedDisplays: Set<String>, now: Date) {
        self.observed = observed
        self.aliveWindowIds = aliveWindowIds ?? Set(observed.map(\.windowId))
        self.unresponsivePids = unresponsivePids
        var apps: [Int32: String] = [:]
        for w in observed { apps[w.pid] = w.app }
        self.runningApps = runningApps ?? apps
        self.connectedDisplays = connectedDisplays
        self.now = now
    }
}

/// How a window got its record in a scan.
public enum WindowArrival: Equatable, Sendable {
    /// A window that matches no record: it joins the active workspace.
    case new
    /// A recreated window matched to the record of the window it replaces.
    case rejoined(MatchReason)
    /// A window that was already open when FreeDesk started and has no
    /// record (first start, or `windows.json` was lost).
    case found
}

/// A window that got a record in this scan, and what to do with it.
public struct WindowPlacement: Equatable, Sendable {
    public var windowId: UInt32
    public var pid: Int32
    public var workspace: String
    public var arrival: WindowArrival
    /// The frame the window goes to; `nil` leaves it where it is.
    public var frame: CGRect?
    /// The window belongs to a workspace that is not active and is on
    /// screen: minimize it.
    public var minimize: Bool
}

/// What changed in one scan.
public struct ReconcileResult: Equatable, Sendable {
    public var placements: [WindowPlacement] = []
    /// Windows of another workspace that the operator un-minimized (from the
    /// app's Window menu, for example): on screen and focused in the
    /// frontmost app. They join the active workspace.
    public var adopted: [(windowId: UInt32, pid: Int32, from: String)] = []
    /// Windows of another workspace that came back on screen without the
    /// operator (a restart of the macOS Dock process un-minimizes every
    /// minimized window; some apps restore a window themselves): minimize
    /// them again; they keep their workspace.
    public var reminimize: [WindowKey] = []
    /// Windows that the last switch un-minimized and that are still
    /// minimized (the app answered late or not at all): un-minimize again.
    public var retryRestore: [WindowKey] = []
    /// Records whose window is gone in this scan.
    public var gone: Int = 0
    /// Something in the state changed (it needs to be written).
    public var changed = false

    public static func == (a: ReconcileResult, b: ReconcileResult) -> Bool {
        a.placements == b.placements && a.gone == b.gone && a.changed == b.changed
            && a.adopted.map(\.windowId) == b.adopted.map(\.windowId) && a.reminimize == b.reminimize && a.retryRestore == b.retryRestore
    }
}

/// Keeps `WorkspaceState.records` in step with the windows.
///
/// Membership rules (decided 2026-12-03/04):
/// - A window belongs to the workspace that is active when it appears.
/// - A recreated window (new window id) that `WindowMatcher` matches to a
///   record keeps that record's workspace.
/// - "Move to <workspace>" changes it (`move`).
/// - A window of another workspace that the operator un-minimizes joins the
///   active workspace: he chose to use it here. It is told apart from a
///   window that macOS or its app restored by focus: the operator's window
///   is the focused window of the frontmost app; any other one is minimized
///   again.
/// - FreeDesk's own windows, processes that a hide rule removes from the
///   Dock, and windows that are not standard windows (panels, sheets,
///   dialogs) take no part; the scanner leaves them out.
public enum WindowRegistry {
    /// Gone records are kept this long for matching recreated windows.
    public static let goneRecordLifetime: TimeInterval = 30 * 24 * 3600
    /// At most this many gone records are kept (the oldest go first).
    public static let maxGoneRecords = 400

    public struct Options: Sendable {
        /// The first scan after FreeDesk started: windows without a record
        /// were open before FreeDesk and are not moved.
        public var firstScan: Bool
        /// False while a switch runs or is unfinished: a window of another
        /// workspace that is still on screen is then expected, not
        /// un-minimized by the operator.
        public var allowAdoption: Bool
        /// Windows that refused to minimize in the last switch: they stay in
        /// their workspace although they are on screen.
        public var refusedMinimize: Set<UInt32>
        /// The saved layout, for new windows and recreated windows.
        public var layouts: SavedLayouts
        /// The macOS Dock process just started again (or FreeDesk just
        /// started, which restarts it): restarting the Dock un-minimizes
        /// every minimized window, so on-screen windows of other workspaces
        /// are minimized again instead of joining the active workspace.
        public var dockRestarted: Bool
        /// Windows that the last switch un-minimized. While one of them is
        /// still minimized, it is not taken as minimized by the operator.
        public var expectRestored: Set<WindowKey>

        public init(firstScan: Bool = false, allowAdoption: Bool = true, refusedMinimize: Set<UInt32> = [],
                    layouts: SavedLayouts = SavedLayouts(), dockRestarted: Bool = false,
                    expectRestored: Set<WindowKey> = []) {
            self.expectRestored = expectRestored
            self.firstScan = firstScan
            self.allowAdoption = allowAdoption
            self.refusedMinimize = refusedMinimize
            self.layouts = layouts
            self.dockRestarted = dockRestarted
        }
    }

    public static func reconcile(_ state: inout WorkspaceState, scan: WindowScan, options: Options) -> ReconcileResult {
        var result = ReconcileResult()
        let active = state.active
        let now = scan.now
        let before = state

        // Creation order of each app's observed windows.
        var rank: [UInt32: Int] = [:]
        for (_, windows) in Dictionary(grouping: scan.observed, by: \.app) {
            for (i, w) in windows.sorted(by: { $0.windowId < $1.windowId }).enumerated() { rank[w.windowId] = i }
        }

        // 1. Windows that have a live record.
        var unmatched: [ObservedWindow] = []
        var seenRecords = Set<Int>()
        for w in scan.observed {
            guard let i = state.records.firstIndex(where: { $0.goneSince == nil && $0.describes(w) }) else {
                unmatched.append(w)
                continue
            }
            seenRecords.insert(i)
            var r = state.records[i]
            r.title = w.title
            r.document = w.document
            r.subrole = w.subrole
            r.lastSeen = now
            r.creationRank = rank[w.windowId] ?? r.creationRank
            if w.isFullScreen {
                // A full-screen window has its own Space; its frame is not
                // a position to restore.
            } else if r.workspace == active {
                if !w.isMinimized {
                    r.minimized = false
                    r.shownSinceActive = true
                } else if options.expectRestored.contains(WindowKey(pid: w.pid, windowId: w.windowId)) {
                    result.retryRestore.append(WindowKey(pid: w.pid, windowId: w.windowId))
                } else if r.shownSinceActive == true {
                    // It was on screen in this workspace and is minimized
                    // now: the operator minimized it.
                    r.minimized = true
                }
                if !w.isMinimized { follow(&r, w, connected: scan.connectedDisplays) }
            } else if !w.isMinimized && options.dockRestarted {
                // Tried again on every scan of the period, also when an
                // earlier minimize failed during the restore animation.
                result.reminimize.append(WindowKey(pid: w.pid, windowId: w.windowId))
            } else if !w.isMinimized && options.allowAdoption && !options.refusedMinimize.contains(w.windowId) {
                if w.isFocused {
                    result.adopted.append((w.windowId, w.pid, r.workspace))
                    r.workspace = active
                    r.minimized = false
                    follow(&r, w, connected: scan.connectedDisplays)
                } else {
                    result.reminimize.append(WindowKey(pid: w.pid, windowId: w.windowId))
                }
            }
            state.records[i] = r
        }

        // 2. Live records whose window was not observed.
        for i in state.records.indices where state.records[i].goneSince == nil && !seenRecords.contains(i) {
            let r = state.records[i]
            if scan.aliveWindowIds.contains(r.windowId) && scan.runningApps[r.pid] == r.app { continue }
            if scan.unresponsivePids.contains(r.pid) { continue }
            state.records[i].goneSince = now
            result.gone += 1
        }

        // 3. Windows without a record: recreated (matched) or new.
        let matches = WindowMatcher.match(new: unmatched, records: state.records, runningApps: scan.runningApps, now: now)
        var matchedWindows = Set<Int>()
        for m in matches {
            matchedWindows.insert(m.window)
            let w = unmatched[m.window]
            var r = state.records[m.record]
            r.windowId = w.windowId
            r.pid = w.pid
            r.title = w.title
            r.document = w.document
            r.subrole = w.subrole
            r.goneSince = nil
            r.lastSeen = now
            r.creationRank = rank[w.windowId] ?? r.creationRank
            // The saved layout is the target after a restart; the record's
            // own frame otherwise.
            var target: CGRect?
            if let saved = layoutFrame(for: w, workspace: r.workspace, state: state, options: options,
                                       connected: scan.connectedDisplays) {
                target = saved.frame
                r.frame = saved.frame
                r.display = saved.display
            } else if let d = r.display, scan.connectedDisplays.contains(d) {
                target = r.frame
            }
            let inActive = r.workspace == active
            if inActive {
                r.minimized = w.isMinimized
                r.shownSinceActive = !w.isMinimized
            }
            state.records[m.record] = r
            // The frame is set now only for a window that stays on screen;
            // a window of another workspace gets it at the next switch.
            var place = inActive && !w.isMinimized && !w.isFullScreen ? target : nil
            if let t = place, sameFrame(t, w.frame) { place = nil }
            result.placements.append(WindowPlacement(
                windowId: w.windowId, pid: w.pid, workspace: r.workspace, arrival: .rejoined(m.reason),
                frame: place, minimize: !inActive && !w.isMinimized && !w.isFullScreen))
        }
        for (i, w) in unmatched.enumerated() where !matchedWindows.contains(i) {
            var r = WindowRecord(windowId: w.windowId, pid: w.pid, app: w.app, title: w.title, document: w.document,
                                 subrole: w.subrole, workspace: active, frame: w.frame, display: w.display,
                                 minimized: w.isMinimized, zIndex: w.zIndex, creationRank: rank[w.windowId] ?? 0,
                                 firstSeen: now, lastSeen: now)
            r.shownSinceActive = !w.isMinimized
            var frame: CGRect?
            if !options.firstScan, !w.isMinimized, !w.isFullScreen,
               let saved = layoutFrame(for: w, workspace: active, state: state, options: options,
                                       connected: scan.connectedDisplays) {
                frame = saved.frame
                r.frame = saved.frame
                r.display = saved.display
            }
            state.records.append(r)
            result.placements.append(WindowPlacement(windowId: w.windowId, pid: w.pid, workspace: active,
                                                     arrival: options.firstScan ? .found : .new,
                                                     frame: frame, minimize: false))
        }

        prune(&state, now: now)
        result.changed = state != before
        return result
    }

    /// The window is on screen in the active workspace: its record follows
    /// it, except while the record's display is disconnected (then the
    /// record keeps the frame on that display as the target and
    /// `displacedFrame` follows the window). After the display returns, the
    /// record keeps its target while the window is still where macOS put it
    /// (`DisplayReturn` moves it back); once the window is elsewhere, the
    /// record follows it again.
    static func follow(_ r: inout WindowRecord, _ w: ObservedWindow, connected: Set<String>) {
        if let d = r.display, !connected.contains(d) {
            r.displacedFrame = w.frame
        } else if let displaced = r.displacedFrame, WindowMatcher.near(displaced, w.frame) {
            // Waiting for the move back to the returned display.
        } else {
            r.frame = w.frame
            r.display = w.display
            r.displacedFrame = nil
        }
        r.zIndex = w.zIndex
    }

    /// Two frames within 1 point of each other (Accessibility rounds).
    public static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    /// A saved-layout frame for a window that a scan just recorded, or `nil`
    /// when the layout has no free entry for its app on a connected display.
    static func layoutFrame(for w: ObservedWindow, workspace: String, state: WorkspaceState, options: Options,
                            connected: Set<String>) -> (frame: CGRect, display: String)? {
        guard let layout = options.layouts.layout(for: workspace) else { return nil }
        let others = state.records.filter {
            $0.isAlive && $0.workspace == workspace && $0.app == w.app && !($0.windowId == w.windowId && $0.pid == w.pid)
        }
        let taken = SavedLayoutMatcher.taken(layout: layout, by: others)
        guard let i = SavedLayoutMatcher.entry(app: w.app, title: w.title, document: w.document, layout: layout,
                                               connected: connected, taken: taken) else { return nil }
        let s = layout.windows[i]
        return (s.frame.rect, s.display)
    }

    /// Removes gone records older than `goneRecordLifetime` and keeps at
    /// most `maxGoneRecords` of them.
    static func prune(_ state: inout WorkspaceState, now: Date) {
        state.records.removeAll { r in
            guard let gone = r.goneSince else { return false }
            return now.timeIntervalSince(gone) > goneRecordLifetime
        }
        let gone = state.records.enumerated().filter { $0.element.goneSince != nil }
        if gone.count > maxGoneRecords {
            let drop = Set(gone.sorted { $0.element.goneSince! < $1.element.goneSince! }
                .prefix(gone.count - maxGoneRecords).map(\.offset))
            state.records = state.records.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        }
    }

    // MARK: membership changes

    /// Moves a window to `workspace`. Returns true when it must be
    /// minimized now (it was on screen and the target is not active).
    @discardableResult
    public static func move(_ state: inout WorkspaceState, windowId: UInt32, pid: Int32, to workspace: String) -> Bool {
        guard let i = state.records.firstIndex(where: { $0.isAlive && $0.windowId == windowId && $0.pid == pid }),
              state.records[i].workspace != workspace else { return false }
        state.records[i].workspace = workspace
        return workspace != state.active && !state.records[i].minimized
    }

    /// Workspaces were removed from the configuration: their windows join
    /// `fallback` (the active workspace). Returns the windows that FreeDesk
    /// had minimized and must restore, because no switch can reach them any
    /// more. An unknown active workspace becomes `fallback`.
    public static func reassignRemoved(_ state: inout WorkspaceState, valid: [String], fallback: String) -> [WindowRecord] {
        let validSet = Set(valid)
        if !validSet.contains(state.active) { state.active = fallback }
        if let p = state.pendingSwitch, !validSet.contains(p.to) || !validSet.contains(p.from) {
            state.pendingSwitch = nil
        }
        var restore: [WindowRecord] = []
        for i in state.records.indices where !validSet.contains(state.records[i].workspace) {
            state.records[i].workspace = state.active
            if state.records[i].isAlive && !state.records[i].minimized { restore.append(state.records[i]) }
        }
        return restore
    }
}

extension SavedWindow.Frame {
    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    public init(_ r: CGRect) { self.init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
}
