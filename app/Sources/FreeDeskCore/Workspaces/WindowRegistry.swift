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
    /// The usable frame of each connected display (global coordinates).
    public var displayFrames: [String: CGRect]
    /// Processes whose accessibility answer misses windows that are on
    /// screen (`WindowCoverage`): their records stay as they are.
    public var degradedPids: Set<Int32>
    public var now: Date

    public init(observed: [ObservedWindow], aliveWindowIds: Set<UInt32>? = nil, unresponsivePids: Set<Int32> = [],
                runningApps: [Int32: String]? = nil, connectedDisplays: Set<String>, displayFrames: [String: CGRect] = [:],
                degradedPids: Set<Int32> = [], now: Date) {
        self.displayFrames = displayFrames
        self.degradedPids = degradedPids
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
    /// Windows whose goal is "visible" and that are still minimized (the app
    /// answered late, refused, or was not reachable): un-minimize again.
    public var retryRestore: [WindowKey] = []
    /// The windows of `reminimize` and of the placements to minimize that a
    /// window rule keeps out of the active workspace. They are minimized
    /// every time they come back; the loop guard never leaves them alone.
    public var ruled: Set<WindowKey> = []
    /// Records whose window is gone in this scan.
    public var gone: Int = 0
    /// Something in the state changed (it needs to be written).
    public var changed = false

    public static func == (a: ReconcileResult, b: ReconcileResult) -> Bool {
        a.placements == b.placements && a.gone == b.gone && a.changed == b.changed
            && a.adopted.map(\.windowId) == b.adopted.map(\.windowId) && a.reminimize == b.reminimize && a.retryRestore == b.retryRestore
            && a.ruled == b.ruled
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
/// - A window that matches a window rule (2026-12-12) always belongs to the
///   rule's workspace: when it appears, when it is matched to an old
///   record, and on every scan. While that workspace is not active it is
///   minimized every time it is on screen; it is never adopted.
/// - FreeDesk un-minimizes only windows that it minimized itself
///   (`WindowRecord.minimizedByFreeDesk`).
/// - FreeDesk's own windows, processes that a hide rule removes from the
///   Dock, and windows that are not standard windows (panels, sheets,
///   dialogs) take no part; the scanner leaves them out.
public enum WindowRegistry {
    /// Gone records are kept this long for matching recreated windows.
    public static let goneRecordLifetime: TimeInterval = 30 * 24 * 3600
    /// At most this many gone records are kept (the oldest go first).
    public static let maxGoneRecords = 400

    public struct Options: Sendable {
        /// Which scan this is: the first one of a first use (no
        /// `windows.json`: windows are recorded where they are), the first
        /// one after a FreeDesk restart (the saved layout is applied to the
        /// active workspace's windows), or any later one.
        public var startup: Startup
        public var firstScan: Bool { startup != .running }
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
        /// Windows that were minimized just before the macOS Dock restarted
        /// (in any workspace, the active one included). While
        /// `dockRestarted` holds, such a window on screen was un-minimized
        /// by the restart, not by its app or the operator: it is minimized
        /// again and keeps its record.
        public var minimizedBeforeDockRestart: Set<WindowKey>
        /// The window rules (`config.json` `windowRules`).
        public var rules: [WindowRule]
        /// Windows that FreeDesk minimized in the last seconds, also ones
        /// that have no record yet (a window rule minimized a new window as
        /// soon as it appeared): a scan that finds them minimized takes the
        /// minimize as FreeDesk's.
        public var minimizedByFreeDesk: Set<WindowKey>
        /// The scan just before a switch to this workspace: its windows are
        /// not minimized by the scan.
        public var switchingTo: String?

        public init(firstScan: Bool = false, startup: Startup? = nil, allowAdoption: Bool = true,
                    refusedMinimize: Set<UInt32> = [], layouts: SavedLayouts = SavedLayouts(), dockRestarted: Bool = false,
                    minimizedBeforeDockRestart: Set<WindowKey> = [], rules: [WindowRule] = [],
                    minimizedByFreeDesk: Set<WindowKey> = [], switchingTo: String? = nil) {
            self.minimizedByFreeDesk = minimizedByFreeDesk
            self.switchingTo = switchingTo
            self.startup = startup ?? (firstScan ? .firstUse : .running)
            self.allowAdoption = allowAdoption
            self.refusedMinimize = refusedMinimize
            self.layouts = layouts
            self.dockRestarted = dockRestarted
            self.minimizedBeforeDockRestart = minimizedBeforeDockRestart
            self.rules = rules
        }
    }

    public enum Startup: Equatable, Sendable {
        case running
        case firstUse
        case restart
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
            let key = WindowKey(pid: w.pid, windowId: w.windowId)
            // A window rule decides the workspace whatever happened before.
            let ruled = ruleWorkspace(for: w, options: options)
            if let rw = ruled, r.workspace != rw {
                // The workspace it had before a rule moved it, to go back to
                // when no rule matches it any more.
                if r.ruleOrigin == nil { r.ruleOrigin = r.workspace }
                r.workspace = rw
                r.goal = nil
                r.shownSinceActive = false
            } else if ruled == nil, let origin = r.ruleOrigin {
                // The rule was removed or narrowed: the window goes back to
                // the workspace it had before the rule moved it.
                r.ruleOrigin = nil
                if r.workspace != origin {
                    r.workspace = origin
                    r.shownSinceActive = false
                    if origin == active {
                        // FreeDesk minimized it for the rule: restored.
                        r.goal = w.isMinimized && r.minimizedByFreeDesk == true ? .visible : nil
                    } else {
                        r.goal = w.isMinimized ? nil : .minimized
                    }
                }
            }
            // A Dock restart un-minimized it: not the app's or the
            // operator's doing, so the record stays as it was.
            let undoneByDockRestart = options.dockRestarted && !w.isMinimized && !w.isFullScreen
                && options.minimizedBeforeDockRestart.contains(key) && !options.refusedMinimize.contains(w.windowId)
            if !undoneByDockRestart {
                noteMinimizedBy(&r, w, byFreeDesk: options.minimizedByFreeDesk.contains(key))
            }
            if w.isFullScreen {
                // A full-screen window has its own Space; its frame is not
                // a position to restore.
            } else if undoneByDockRestart {
                result.reminimize.append(key)
                if ruled != nil && ruled != active { result.ruled.insert(key) }
            } else if r.workspace == active {
                if !w.isMinimized {
                    r.minimized = false
                    r.shownSinceActive = true
                    if r.goal == .visible { r.goal = nil }
                    // A window on no display was put there by its app (to
                    // hide it): it is not moved onto a display.
                    if options.startup == .restart, w.display != nil,
                       let saved = layoutFrame(for: w, workspace: active, state: state, options: options, scan: scan),
                       !sameFrame(saved.frame, w.frame) {
                        // After a FreeDesk restart the saved layout is the
                        // target of the active workspace's windows.
                        r.frame = saved.frame
                        r.display = saved.display
                        r.displayFrame = scan.displayFrames[saved.display]
                        result.placements.append(WindowPlacement(windowId: w.windowId, pid: w.pid, workspace: active,
                                                                 arrival: .found, frame: saved.frame, minimize: false))
                    } else {
                        follow(&r, w, scan: scan)
                    }
                } else if r.goal == .visible && r.minimizedByFreeDesk != false {
                    // A switch wants it on screen and it is not yet: not the
                    // operator's minimize.
                    result.retryRestore.append(key)
                } else if r.goal == .visible {
                    // FreeDesk did not minimize it, or restored it and its
                    // app minimized it again: it stays minimized, so a
                    // window that its app hid does not come back.
                    r.goal = nil
                    r.minimized = true
                } else if r.shownSinceActive == true {
                    // It was on screen in this workspace and is minimized
                    // now: the operator minimized it.
                    r.minimized = true
                }
                if r.goal == .minimized { r.goal = nil }
            } else if w.isMinimized {
                if r.goal == .minimized { r.goal = nil }
                if r.goal == .visible { r.goal = nil }
            } else if ruled != nil {
                // A window rule keeps it out of the active workspace: it is
                // minimized again every time it comes back, whatever has
                // focus and however often.
                result.reminimize.append(key)
                result.ruled.insert(key)
            } else if r.goal == .minimized {
                // The last switch minimized it, or tried to; it is on screen
                // again or still. It keeps its workspace whatever has focus.
                if !options.refusedMinimize.contains(w.windowId) {
                    result.reminimize.append(WindowKey(pid: w.pid, windowId: w.windowId))
                }
            } else if options.dockRestarted {
                // Tried again on every scan of the period, also when an
                // earlier minimize failed during the restore animation.
                result.reminimize.append(WindowKey(pid: w.pid, windowId: w.windowId))
            } else if options.allowAdoption && !options.refusedMinimize.contains(w.windowId) {
                if w.isFocused {
                    result.adopted.append((w.windowId, w.pid, r.workspace))
                    r.workspace = active
                    r.minimized = false
                    r.shownSinceActive = true
                    follow(&r, w, scan: scan)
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
            if scan.unresponsivePids.contains(r.pid) || scan.degradedPids.contains(r.pid) { continue }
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
            // A new window: minimized by its app, unless FreeDesk just did it.
            let key = WindowKey(pid: w.pid, windowId: w.windowId)
            r.minimizedByFreeDesk = w.isMinimized ? options.minimizedByFreeDesk.contains(key) : nil
            let ruled = ruleWorkspace(for: w, options: options)
            if let rw = ruled {
                if r.workspace != rw {
                    if r.ruleOrigin == nil { r.ruleOrigin = r.workspace }
                    r.workspace = rw
                }
            } else if let origin = r.ruleOrigin {
                r.workspace = origin
                r.ruleOrigin = nil
            }
            // The saved layout is the target after a restart; the record's
            // own frame otherwise.
            var target: CGRect?
            if let saved = layoutFrame(for: w, workspace: r.workspace, state: state, options: options, scan: scan) {
                target = saved.frame
                r.frame = saved.frame
                r.display = saved.display
                r.displayFrame = scan.displayFrames[saved.display]
            } else if let d = r.display, let current = scan.displayFrames[d] {
                target = ScreenPlacement.place(r.frame, recordedDisplay: r.displayFrame, current: current)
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
            // a window of another workspace gets it at the next switch. A
            // window on no display was put there by its app: not moved.
            var place = inActive && !w.isMinimized && !w.isFullScreen && w.display != nil ? target : nil
            if let t = place, sameFrame(t, w.frame) { place = nil }
            let minimize = !inActive && !w.isMinimized && !w.isFullScreen
            if minimize && ruled != nil { result.ruled.insert(WindowKey(pid: w.pid, windowId: w.windowId)) }
            result.placements.append(WindowPlacement(
                windowId: w.windowId, pid: w.pid, workspace: r.workspace, arrival: .rejoined(m.reason),
                frame: place, minimize: minimize))
        }
        for (i, w) in unmatched.enumerated() where !matchedWindows.contains(i) {
            // A new window joins the active workspace, unless a window rule
            // names another one.
            let workspace = ruleWorkspace(for: w, options: options) ?? active
            let inActive = workspace == active
            // Minimized by FreeDesk (a window rule, at once) or by its app.
            let byFreeDesk = w.isMinimized && options.minimizedByFreeDesk.contains(WindowKey(pid: w.pid, windowId: w.windowId))
            var r = WindowRecord(windowId: w.windowId, pid: w.pid, app: w.app, title: w.title, document: w.document,
                                 subrole: w.subrole, workspace: workspace, frame: w.frame, display: w.display,
                                 minimized: w.isMinimized && !byFreeDesk, zIndex: w.zIndex,
                                 creationRank: rank[w.windowId] ?? 0, firstSeen: now, lastSeen: now)
            r.shownSinceActive = inActive && !w.isMinimized
            r.minimizedByFreeDesk = w.isMinimized ? byFreeDesk : nil
            if !inActive { r.ruleOrigin = active }
            r.displayFrame = w.display.flatMap { scan.displayFrames[$0] }
            var frame: CGRect?
            // First use: windows stay where they are. After a restart or
            // later: a saved-layout entry places the window. A window on no
            // display was put there by its app (to hide it): not moved.
            if inActive, options.startup != .firstUse, !w.isMinimized, !w.isFullScreen, w.display != nil,
               let saved = layoutFrame(for: w, workspace: active, state: state, options: options, scan: scan),
               !sameFrame(saved.frame, w.frame) {
                frame = saved.frame
                r.frame = saved.frame
                r.display = saved.display
                r.displayFrame = scan.displayFrames[saved.display]
            }
            state.records.append(r)
            let minimize = !inActive && !w.isMinimized && !w.isFullScreen
            if minimize { result.ruled.insert(WindowKey(pid: w.pid, windowId: w.windowId)) }
            result.placements.append(WindowPlacement(windowId: w.windowId, pid: w.pid, workspace: workspace,
                                                     arrival: options.firstScan ? .found : .new,
                                                     frame: frame, minimize: minimize))
        }

        // A switch to `switchingTo` is starting: its windows are about to be
        // shown, so this scan does not minimize them (the switch plan works
        // from the same scan and would not un-minimize them).
        if let target = options.switchingTo {
            let inTarget = Set(state.records.filter { $0.isAlive && $0.workspace == target }
                .map { WindowKey(pid: $0.pid, windowId: $0.windowId) })
            result.reminimize.removeAll { inTarget.contains($0) }
            result.ruled.subtract(inTarget)
            for i in result.placements.indices where result.placements[i].workspace == target {
                result.placements[i].minimize = false
            }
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
    static func follow(_ r: inout WindowRecord, _ w: ObservedWindow, scan: WindowScan) {
        let connected = scan.connectedDisplays
        if let d = r.display, !connected.contains(d) {
            // A window on no display was moved there by its app (to hide
            // it), not by macOS: nothing to move back when the display
            // returns.
            r.displacedFrame = w.display == nil ? nil : w.frame
        } else if let displaced = r.displacedFrame, WindowMatcher.near(displaced, w.frame) {
            // Waiting for the move back to the returned display.
        } else {
            r.frame = w.frame
            r.display = w.display
            r.displayFrame = w.display.flatMap { scan.displayFrames[$0] } ?? r.displayFrame
            r.displacedFrame = nil
        }
        r.zIndex = w.zIndex
    }

    /// The workspace that a window rule gives the window, or `nil`.
    static func ruleWorkspace(for w: ObservedWindow, options: Options) -> String? {
        WindowRuleMatcher.rule(appKey: w.app, title: w.title, rules: options.rules)?.workspace
    }

    /// Keeps `minimizedByFreeDesk` in step with what the scan sees: on
    /// screen → `nil`; minimized while the record says it was on screen →
    /// `false` (FreeDesk marks its own minimizes `true` before it makes
    /// them). Records from before the field existed get it once when
    /// `windows.json` is read (`WorkspaceState.migrateOwnership`).
    static func noteMinimizedBy(_ r: inout WindowRecord, _ w: ObservedWindow, byFreeDesk: Bool = false) {
        guard w.isMinimized else {
            r.minimizedByFreeDesk = nil
            return
        }
        if byFreeDesk { r.minimizedByFreeDesk = true; return }
        if r.minimizedByFreeDesk == nil { r.minimizedByFreeDesk = false }
    }

    /// Two frames within 1 point of each other (Accessibility rounds).
    public static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    /// A saved-layout frame for a window that a scan just recorded, or `nil`
    /// when the layout has no free entry for its app on a connected display.
    static func layoutFrame(for w: ObservedWindow, workspace: String, state: WorkspaceState, options: Options,
                            scan: WindowScan) -> (frame: CGRect, display: String)? {
        let connected = scan.connectedDisplays
        guard let layout = options.layouts.layout(for: workspace) else { return nil }
        let others = state.records.filter {
            $0.isAlive && $0.workspace == workspace && $0.app == w.app && !($0.windowId == w.windowId && $0.pid == w.pid)
        }
        let taken = SavedLayoutMatcher.taken(layout: layout, by: others)
        guard let i = SavedLayoutMatcher.entry(app: w.app, title: w.title, document: w.document, layout: layout,
                                               connected: connected, taken: taken) else { return nil }
        let s = layout.windows[i]
        guard let current = scan.displayFrames[s.display] else { return (s.frame.rect, s.display) }
        return (ScreenPlacement.place(s.frame.rect, recordedDisplay: s.displayFrame?.rect, current: current), s.display)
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
        // Moved by hand: no rule to go back from.
        state.records[i].ruleOrigin = nil
        let minimize = workspace != state.active && !state.records[i].minimized
        state.records[i].goal = minimize ? .minimized : nil
        if minimize { state.records[i].minimizedByFreeDesk = true }
        return minimize
    }

    /// The windows that the records show minimized at the last scan: by
    /// FreeDesk or by its app (`minimizedByFreeDesk` is set), or by the
    /// operator in the active workspace. After a FreeDesk restart, such a
    /// window on screen was un-minimized by the macOS Dock restart that
    /// FreeDesk's stop made (measured 2026-12-12: a Dock restart
    /// un-minimizes every minimized window, also one that its app had
    /// minimized and ordered out).
    public static func minimizedAtLastScan(_ state: WorkspaceState) -> Set<WindowKey> {
        Set(state.records.filter { r in
            r.isAlive && (r.minimizedByFreeDesk != nil || (r.workspace == state.active && r.minimized))
        }.map { WindowKey(pid: $0.pid, windowId: $0.windowId) })
    }

    /// FreeDesk is about to minimize these windows: their records say so
    /// before the call, so a scan that runs between the call and its report
    /// does not take the minimize for the app's.
    public static func markMinimizedByFreeDesk(_ state: inout WorkspaceState, _ keys: [WindowKey]) {
        let set = Set(keys)
        for i in state.records.indices where state.records[i].isAlive
            && set.contains(WindowKey(pid: state.records[i].pid, windowId: state.records[i].windowId)) {
            state.records[i].minimizedByFreeDesk = true
        }
    }

    /// FreeDesk un-minimized these windows (the calls succeeded). If one is
    /// minimized again before a scan sees it on screen, its app did it, and
    /// the next scan leaves it minimized.
    public static func markRestored(_ state: inout WorkspaceState, _ keys: [WindowKey]) {
        let set = Set(keys)
        for i in state.records.indices where state.records[i].isAlive
            && set.contains(WindowKey(pid: state.records[i].pid, windowId: state.records[i].windowId)) {
            state.records[i].minimizedByFreeDesk = nil
        }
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
        for i in state.records.indices {
            if let origin = state.records[i].ruleOrigin, !validSet.contains(origin) { state.records[i].ruleOrigin = state.active }
        }
        for i in state.records.indices where !validSet.contains(state.records[i].workspace) {
            state.records[i].workspace = state.active
            if state.records[i].isAlive && !state.records[i].staysMinimized { restore.append(state.records[i]) }
        }
        return restore
    }
}

extension SavedWindow.Frame {
    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    public init(_ r: CGRect) { self.init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
}

/// The loop guard for windows that keep coming back on screen: a window of
/// another workspace that was minimized again more than 3 times in a minute
/// is left alone (its app restores it in a loop). A window that a window
/// rule keeps out of the active workspace is never left alone; the growing
/// interval of `RetryBackoff` and `RuleEnforcementPacer` limits how often it
/// is minimized.
public struct ReminimizeLoopGuard: Sendable {
    public static var limit: Int { 3 }
    public static var window: TimeInterval { 60 }

    private var history: [WindowKey: [Date]] = [:]

    public init() {}

    /// Records this scan's re-minimizes and returns the windows to leave
    /// alone.
    public mutating func record(_ keys: [WindowKey], ruled: Set<WindowKey>, now: Date) -> Set<WindowKey> {
        history = history.mapValues { $0.filter { now.timeIntervalSince($0) < Self.window } }.filter { !$0.value.isEmpty }
        for key in keys { history[key, default: []].append(now) }
        return Set(history.filter { $0.value.count > Self.limit && !ruled.contains($0.key) }.keys)
    }
}

/// The windows that FreeDesk minimized in the last seconds, for
/// `WindowRegistry.Options.minimizedByFreeDesk` (a scan may find a window
/// minimized before its record says so, or before it has a record). A
/// successful un-minimize removes the window: if its app minimizes it again
/// at once, that minimize is the app's, not FreeDesk's.
public struct RecentMinimizes: Sendable {
    public static var lifetime: TimeInterval { 10 }

    private var times: [WindowKey: Date] = [:]

    public init() {}

    public mutating func minimized(_ keys: [WindowKey], now: Date) {
        for key in keys { times[key] = now }
    }

    public mutating func restored(_ keys: [WindowKey]) {
        for key in keys { times[key] = nil }
    }

    /// The windows minimized within `lifetime` of `now`; older entries are
    /// dropped.
    public mutating func current(now: Date) -> Set<WindowKey> {
        times = times.filter { now.timeIntervalSince($0.value) < Self.lifetime }
        return Set(times.keys)
    }
}
