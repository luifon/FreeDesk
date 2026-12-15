import CoreGraphics
import XCTest
@testable import FreeDeskCore

/// P5 workspaces: window registry, matching of recreated windows, switch
/// planner, saved-layout selection, `windows.json`. Synthetic apps and
/// display UUIDs only.
final class WorkspaceTests: XCTestCase {
    private let builtIn = "11111111-1111-1111-1111-111111111111"
    private let left = "22222222-2222-2222-2222-222222222222"
    private let wide = "44444444-4444-4444-4444-444444444444"
    private lazy var displays: Set<String> = [builtIn, left, wide]
    /// Usable display frames (global coordinates): built-in at the origin,
    /// a 1920 display at its left, the ultrawide at its right.
    private lazy var frames: [String: CGRect] = [
        builtIn: CGRect(x: 0, y: 0, width: 1512, height: 982),
        left: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
        wide: CGRect(x: 1512, y: 0, width: 2560, height: 1080),
    ]
    private func frames(_ ids: Set<String>) -> [String: CGRect] { frames.filter { ids.contains($0.key) } }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func w(_ id: UInt32, pid: Int32 = 100, app: String = "com.example.browser", title: String? = nil,
                   doc: String? = nil, frame: CGRect = CGRect(x: 0, y: 30, width: 800, height: 600),
                   display: String? = nil, min: Bool = false, full: Bool = false, z: Int? = nil) -> ObservedWindow {
        ObservedWindow(windowId: id, pid: pid, app: app, title: title, document: doc, frame: frame,
                       display: display ?? builtIn, isMinimized: min, isFullScreen: full, zIndex: min ? nil : z)
    }

    private func scan(_ windows: [ObservedWindow], at time: Date? = nil, displays: Set<String>? = nil,
                      running: [Int32: String]? = nil, alive: Set<UInt32>? = nil) -> WindowScan {
        WindowScan(observed: windows, aliveWindowIds: alive, runningApps: running,
                   connectedDisplays: displays ?? self.displays, displayFrames: frames(displays ?? self.displays),
                   now: time ?? t0)
    }

    private func state(active: String = "work") -> WorkspaceState { WorkspaceState(active: active) }

    // MARK: Membership

    func testFirstScanRecordsEveryWindowInTheActiveWorkspaceWithoutMoving() {
        var s = state()
        let layouts = SavedLayouts(workspaces: [WorkspaceLayout(workspace: "work", savedAt: "", windows: [
            SavedWindow(app: "com.example.browser", display: builtIn, frame: .init(x: 500, y: 500, width: 400, height: 300)),
        ])])
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1), w(2, app: "com.example.mail")]),
                                         options: .init(firstScan: true, layouts: layouts))
        XCTAssertEqual(s.records.map(\.workspace), ["work", "work"])
        XCTAssertEqual(r.placements.map(\.arrival), [.found, .found])
        XCTAssertEqual(r.placements.compactMap(\.frame), [], "windows open before FreeDesk are not moved")
        XCTAssertTrue(r.changed)
    }

    func testNewWindowJoinsTheActiveWorkspaceAndGoesToAFreeSavedLayoutEntry() {
        var s = state(active: "personal")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, frame: CGRect(x: 0, y: 30, width: 800, height: 600))]),
                                     options: .init(firstScan: true))
        let layouts = SavedLayouts(workspaces: [WorkspaceLayout(workspace: "personal", savedAt: "", windows: [
            SavedWindow(app: "com.example.browser", display: builtIn, frame: .init(x: 0, y: 30, width: 800, height: 600)),
            SavedWindow(app: "com.example.browser", display: wide, frame: .init(x: 2000, y: 0, width: 1200, height: 1000)),
        ])])
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1), w(2)]), options: .init(layouts: layouts))
        XCTAssertEqual(r.placements.count, 1)
        XCTAssertEqual(r.placements[0].arrival, .new)
        XCTAssertEqual(r.placements[0].workspace, "personal")
        // Entry 0 is taken by window 1, so window 2 gets entry 1.
        XCTAssertEqual(r.placements[0].frame, CGRect(x: 2000, y: 0, width: 1200, height: 1000))
        XCTAssertEqual(s.record(windowId: 2, pid: 100)?.display, wide)
    }

    func testNewWindowWithoutSavedEntryStaysWhereItOpened() {
        var s = state()
        let r = WindowRegistry.reconcile(&s, scan: scan([w(5, app: "com.example.notes")]), options: .init())
        XCTAssertEqual(r.placements.first?.frame, nil)
        XCTAssertEqual(r.placements.first?.minimize, false)
    }

    func testActiveWindowRecordFollowsTheWindowButOtherWorkspaceRecordDoesNot() {
        var s = state()
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1)]), options: .init(firstScan: true))
        s.records.append(WindowRecord(windowId: 2, pid: 100, app: "com.example.browser", workspace: "personal",
                                      frame: CGRect(x: 100, y: 100, width: 500, height: 400), display: left,
                                      firstSeen: t0, lastSeen: t0))
        let moved = CGRect(x: 40, y: 60, width: 900, height: 700)
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, frame: moved, z: 0),
                                                    w(2, frame: CGRect(x: 1, y: 1, width: 10, height: 10), min: true)]),
                                     options: .init())
        XCTAssertEqual(s.record(windowId: 1, pid: 100)?.frame, moved)
        XCTAssertEqual(s.record(windowId: 1, pid: 100)?.zIndex, 0)
        XCTAssertEqual(s.record(windowId: 2, pid: 100)?.frame, CGRect(x: 100, y: 100, width: 500, height: 400))
    }

    func testRestoreThatHasNotHappenedIsNotTakenAsMinimizedByHand() {
        var s = state(active: "personal")
        s.records.append(WindowRecord(windowId: 1, pid: 100, app: "com.example.browser", workspace: "work",
                                      frame: CGRect(x: 0, y: 30, width: 800, height: 600), display: builtIn,
                                      firstSeen: t0, lastSeen: t0))
        // The switch that left Work minimized it.
        s.records[0].minimizedByFreeDesk = true
        let key = WindowKey(pid: 100, windowId: 1)
        _ = SwitchPlanner.begin(&s, to: "work", now: t0)
        XCTAssertEqual(s.records[0].goal, .visible)
        // The restore did not happen (slow app): retried, not taken as the
        // operator's minimize, on every scan until it is on screen.
        for _ in 0..<3 {
            let r = WindowRegistry.reconcile(&s, scan: scan([w(1, min: true)]), options: .init())
            XCTAssertEqual(r.retryRestore, [key])
            XCTAssertFalse(s.records[0].minimized)
        }
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1)]), options: .init())
        XCTAssertNil(s.records[0].goal, "seen on screen: the goal is met")
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, min: true)]), options: .init())
        XCTAssertEqual(r.retryRestore, [])
        XCTAssertTrue(s.records[0].minimized, "on screen in this workspace, then minimized: by the operator")
    }

    func testOperatorUnminimizedWindowOfOtherWorkspaceJoinsTheActiveOne() {
        var s = state()
        s.records.append(WindowRecord(windowId: 2, pid: 100, app: "com.example.browser", workspace: "personal",
                                      frame: .zero, display: builtIn, firstSeen: t0, lastSeen: t0))
        var r = WindowRegistry.reconcile(&s, scan: scan([w(2)]), options: .init(allowAdoption: false))
        XCTAssertEqual(r.adopted.count, 0, "during a switch the window is expected on screen")
        XCTAssertEqual(s.record(windowId: 2, pid: 100)?.workspace, "personal")
        r = WindowRegistry.reconcile(&s, scan: scan([w(2)]), options: .init(refusedMinimize: [2]))
        XCTAssertEqual(r.adopted.count, 0, "a window that refused to minimize keeps its workspace")
        r = WindowRegistry.reconcile(&s, scan: scan([w(2)]), options: .init(dockRestarted: true))
        XCTAssertEqual(r.adopted.count, 0, "a Dock restart un-minimized it: it is minimized again")
        XCTAssertEqual(r.reminimize, [WindowKey(pid: 100, windowId: 2)])
        XCTAssertEqual(s.record(windowId: 2, pid: 100)?.workspace, "personal")
        r = WindowRegistry.reconcile(&s, scan: scan([w(2)]), options: .init())
        XCTAssertEqual(r.adopted.count, 0, "not focused: restored by the app or macOS, so minimized again")
        XCTAssertEqual(r.reminimize, [WindowKey(pid: 100, windowId: 2)])
        var focused = w(2)
        focused.isFocused = true
        r = WindowRegistry.reconcile(&s, scan: scan([focused]), options: .init())
        XCTAssertEqual(r.adopted.map(\.from), ["personal"])
        XCTAssertEqual(s.record(windowId: 2, pid: 100)?.workspace, "work")
    }

    func testWindowOnAnotherSpaceOrInAHungAppKeepsItsRecord() {
        var s = state()
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1), w(2, pid: 200, app: "com.example.mail")]),
                                     options: .init(firstScan: true))
        var hung = scan([], running: [100: "com.example.browser", 200: "com.example.mail"], alive: [1])
        hung.unresponsivePids = [200]
        let r = WindowRegistry.reconcile(&s, scan: hung, options: .init())
        XCTAssertEqual(r.gone, 0)
        XCTAssertTrue(s.records.allSatisfy(\.isAlive))
        let closed = WindowRegistry.reconcile(&s, scan: scan([], running: [100: "com.example.browser"], alive: []),
                                              options: .init())
        XCTAssertEqual(closed.gone, 2)
    }

    func testMoveToAnotherWorkspace() {
        var s = state()
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1)]), options: .init(firstScan: true))
        XCTAssertTrue(WindowRegistry.move(&s, windowId: 1, pid: 100, to: "personal"))
        XCTAssertEqual(s.records[0].workspace, "personal")
        XCTAssertFalse(WindowRegistry.move(&s, windowId: 1, pid: 100, to: "personal"), "already there")
        XCTAssertFalse(WindowRegistry.move(&s, windowId: 1, pid: 100, to: "work"), "back to the active one: nothing to minimize")
    }

    func testRemovedWorkspaceWindowsJoinTheActiveOneAndAreRestored() {
        var s = state(active: "home")
        s.pendingSwitch = PendingSwitch(from: "home", to: "work", startedAt: t0)
        s.records = [
            WindowRecord(windowId: 1, pid: 1, app: "a", workspace: "home", frame: .zero, display: builtIn, firstSeen: t0, lastSeen: t0),
            WindowRecord(windowId: 2, pid: 1, app: "a", workspace: "work", frame: .zero, display: builtIn, minimized: true, firstSeen: t0, lastSeen: t0),
            WindowRecord(windowId: 3, pid: 1, app: "a", workspace: "personal", frame: .zero, display: builtIn, firstSeen: t0, lastSeen: t0),
        ]
        let restore = WindowRegistry.reassignRemoved(&s, valid: ["work", "personal"], fallback: "work")
        XCTAssertEqual(s.active, "work")
        XCTAssertNil(s.pendingSwitch)
        XCTAssertEqual(s.records.map(\.workspace), ["work", "work", "personal"])
        XCTAssertEqual(restore.map(\.windowId), [1])
    }

    func testGoneRecordsArePruned() {
        var s = state()
        for i in 0..<(WindowRegistry.maxGoneRecords + 10) {
            s.records.append(WindowRecord(windowId: UInt32(i), pid: 1, app: "a", workspace: "work", frame: .zero, display: nil,
                                          firstSeen: t0, lastSeen: t0, goneSince: t0.addingTimeInterval(Double(i))))
        }
        s.records.append(WindowRecord(windowId: 9999, pid: 1, app: "a", workspace: "work", frame: .zero, display: nil,
                                      firstSeen: t0, lastSeen: t0, goneSince: t0.addingTimeInterval(-WindowRegistry.goneRecordLifetime - 10)))
        WindowRegistry.prune(&s, now: t0.addingTimeInterval(100))
        XCTAssertEqual(s.records.count, WindowRegistry.maxGoneRecords)
        XCTAssertFalse(s.records.contains { $0.windowId == 9999 })
        XCTAssertFalse(s.records.contains { $0.windowId == 0 }, "the oldest go first")
    }

    // MARK: Matching recreated windows

    private func gone(_ id: UInt32, pid: Int32 = 100, app: String = "com.example.browser", ws: String, title: String? = nil,
                      doc: String? = nil, frame: CGRect = CGRect(x: 0, y: 30, width: 800, height: 600), rank: Int = 0,
                      display: String? = nil, goneAt: Date? = nil) -> WindowRecord {
        WindowRecord(windowId: id, pid: pid, app: app, title: title, document: doc, workspace: ws, frame: frame,
                     display: display ?? builtIn, creationRank: rank, firstSeen: t0, lastSeen: t0, goneSince: goneAt ?? t0)
    }

    func testMatchingOrderDocumentTitleNormalizedTitleFrame() {
        let records = [
            gone(1, ws: "a", title: "Report", doc: "file:///tmp/example/report.txt", rank: 0),
            gone(2, ws: "b", title: "Inbox (7 messages)", rank: 1),
            gone(3, ws: "c", title: "Exact", rank: 2),
            gone(4, ws: "d", title: nil, frame: CGRect(x: 300, y: 300, width: 640, height: 480), rank: 3),
            gone(5, ws: "e", title: nil, rank: 4),
        ]
        let new = [
            w(11, pid: 200, title: "Different title", doc: "file:///tmp/example/report.txt"),
            w(12, pid: 200, title: "Inbox (12 messages)"),
            w(13, pid: 200, title: "Exact"),
            w(14, pid: 200, frame: CGRect(x: 304, y: 296, width: 644, height: 476)),
            w(15, pid: 200, frame: CGRect(x: 700, y: 500, width: 300, height: 200)),
        ]
        let m = WindowMatcher.match(new: new, records: records, runningApps: [200: "com.example.browser"], now: t0)
        XCTAssertEqual(m.map { records[$0.record].workspace }, ["a", "b", "c", "d"])
        XCTAssertEqual(m.map(\.reason), [.document, .normalizedTitle, .title, .frame])
    }

    func testIdenticalTitlesAreMatchedByCreationOrder() {
        let records = [
            gone(1, ws: "work", title: "Untitled", frame: CGRect(x: 0, y: 30, width: 500, height: 400), rank: 0),
            gone(2, ws: "personal", title: "Untitled", frame: CGRect(x: 900, y: 30, width: 500, height: 400), rank: 1),
        ]
        // The restarted app opens them in the same order with new ids.
        let new = [w(21, pid: 300, title: "Untitled"), w(22, pid: 300, title: "Untitled")]
        let m = WindowMatcher.match(new: new, records: records, runningApps: [300: "com.example.browser"], now: t0)
        XCTAssertEqual(m.map { records[$0.record].workspace }, ["work", "personal"])
        XCTAssertEqual(m.map(\.reason), [.title, .title])
    }

    func testDifferentAppNeverMatches() {
        let m = WindowMatcher.match(new: [w(1, pid: 2, app: "com.example.other", title: "Same")],
                                    records: [gone(9, ws: "work", title: "Same")], runningApps: [:], now: t0)
        XCTAssertEqual(m, [])
    }

    func testRunningProcessWindowIsMatchedOnlyByTitleAndOnlyForTenMinutes() {
        let records = [gone(1, ws: "personal", title: nil, goneAt: t0)]
        let running: [Int32: String] = [100: "com.example.browser"]
        // Same process, no title or document, another frame: a new window,
        // not the closed one.
        XCTAssertEqual(WindowMatcher.match(new: [w(2, frame: CGRect(x: 600, y: 400, width: 500, height: 300))],
                                           records: records, runningApps: running, now: t0), [])
        let titled = [gone(1, ws: "personal", title: "Notes", goneAt: t0)]
        XCTAssertEqual(WindowMatcher.match(new: [w(2, title: "Notes")], records: titled, runningApps: running,
                                           now: t0.addingTimeInterval(60)).map(\.reason), [.title])
        XCTAssertEqual(WindowMatcher.match(new: [w(2, title: "Notes")], records: titled, runningApps: running,
                                           now: t0.addingTimeInterval(WindowMatcher.sameProcessMemory + 1)), [])
    }

    func testReusedProcessIdCannotMatchByOrderAlone() {
        // pid 100 now belongs to another app: the record's process is gone.
        let m = WindowMatcher.match(new: [w(7, pid: 101, frame: CGRect(x: 900, y: 400, width: 300, height: 200))],
                                    records: [gone(1, pid: 100, ws: "personal")],
                                    runningApps: [100: "com.example.other", 101: "com.example.browser"], now: t0)
        XCTAssertTrue(m.isEmpty)
    }

    func testRepeatedDocumentDoesNotPullWindowToOldDisplay() {
        var s = state()
        s.records = [gone(1, ws: "work", doc: "about:blank", frame: frames[left]!, display: left)]
        let window = w(2, pid: 200, doc: "about:blank")
        let r = WindowRegistry.reconcile(&s, scan: scan([window]), options: .init())
        XCTAssertEqual(r.placements.first?.arrival, .rejoined(.document))
        XCTAssertNil(r.placements.first?.frame)
        XCTAssertEqual(s.records.first?.frame, window.frame)
        XCTAssertEqual(s.records.first?.display, builtIn)
        XCTAssertEqual(s.records.first?.displayFrame, frames[builtIn])
    }

    func testNormalize() {
        XCTAssertEqual(WindowMatcher.normalize("Inbox (7 messages) — Mail"), WindowMatcher.normalize("inbox (12 messages) - Mail"))
        XCTAssertEqual(WindowMatcher.normalize("  "), "")
        XCTAssertEqual(WindowMatcher.normalize(nil), "")
    }

    func testRestartedAppWindowsRejoinTheirWorkspaces() {
        // The browser quit with one Work and one Personal window; Personal is
        // active... no: Work is active and the Personal window comes back.
        var s = state(active: "work")
        s.records = [
            gone(1, pid: 100, ws: "work", title: "Board", frame: CGRect(x: 0, y: 30, width: 900, height: 700), rank: 0),
            gone(2, pid: 100, ws: "personal", title: "Video", frame: CGRect(x: 2000, y: 0, width: 1200, height: 900),
                 rank: 1, display: wide),
        ]
        let r = WindowRegistry.reconcile(&s, scan: scan([
            w(31, pid: 400, title: "Board", frame: CGRect(x: 10, y: 40, width: 900, height: 700)),
            w(32, pid: 400, title: "Video", frame: CGRect(x: 0, y: 30, width: 800, height: 600)),
        ]), options: .init())
        XCTAssertEqual(r.placements.map(\.workspace), ["work", "personal"])
        XCTAssertEqual(r.placements.map(\.arrival), [.rejoined(.title), .rejoined(.title)])
        XCTAssertNil(r.placements[0].frame)
        XCTAssertEqual(r.placements[0].minimize, false)
        XCTAssertEqual(r.placements[1].minimize, true, "its workspace is not active")
        XCTAssertNil(r.placements[1].frame, "it gets its frame at the next switch")
        XCTAssertEqual(s.record(windowId: 32, pid: 400)?.frame, CGRect(x: 2000, y: 0, width: 1200, height: 900))
        XCTAssertEqual(s.records.filter(\.isAlive).count, 2)
    }

    func testRejoinedWindowUsesTheSavedLayoutAfterARestart() {
        var s = state(active: "work")
        s.records = [gone(1, ws: "work", title: "Board", frame: CGRect(x: 0, y: 30, width: 900, height: 700))]
        let saved = CGRect(x: 100, y: 130, width: 1000, height: 800)
        let layouts = SavedLayouts(workspaces: [WorkspaceLayout(workspace: "work", savedAt: "", windows: [
            SavedWindow(app: "com.example.browser", title: "Board", display: builtIn, frame: .init(saved)),
        ])])
        let r = WindowRegistry.reconcile(&s, scan: scan([w(50, pid: 500, title: "Board")]), options: .init(layouts: layouts))
        XCTAssertEqual(r.placements.first?.frame, saved)
        XCTAssertEqual(s.record(windowId: 50, pid: 500)?.display, builtIn)
    }

    // MARK: Switch planner

    /// Work: two windows on two displays, one minimized by the operator.
    /// Personal: two minimized windows, one on the ultrawide.
    private func sample() -> (WorkspaceState, [ObservedWindow]) {
        var s = state(active: "work")
        s.records = [
            WindowRecord(windowId: 1, pid: 10, app: "com.example.mail", workspace: "work",
                         frame: CGRect(x: 0, y: 30, width: 800, height: 600), display: builtIn, zIndex: 1,
                         firstSeen: t0, lastSeen: t0),
            WindowRecord(windowId: 2, pid: 11, app: "com.example.browser", workspace: "work",
                         frame: CGRect(x: -1920, y: 0, width: 1920, height: 1050), display: left, zIndex: 0,
                         firstSeen: t0, lastSeen: t0),
            WindowRecord(windowId: 3, pid: 12, app: "com.example.editor", workspace: "work",
                         frame: CGRect(x: 100, y: 100, width: 600, height: 400), display: builtIn, minimized: true,
                         firstSeen: t0, lastSeen: t0),
            WindowRecord(windowId: 4, pid: 11, app: "com.example.browser", workspace: "personal",
                         frame: CGRect(x: 1512, y: 0, width: 2560, height: 1050), display: wide, zIndex: 1,
                         firstSeen: t0, lastSeen: t0),
            WindowRecord(windowId: 5, pid: 13, app: "com.example.chat", workspace: "personal",
                         frame: CGRect(x: 200, y: 80, width: 900, height: 700), display: builtIn, zIndex: 0,
                         firstSeen: t0, lastSeen: t0),
        ]
        let observed = [
            w(1, pid: 10, app: "com.example.mail", frame: s.records[0].frame, z: 1),
            w(2, pid: 11, frame: s.records[1].frame, display: left, z: 0),
            w(3, pid: 12, app: "com.example.editor", frame: s.records[2].frame, min: true),
            w(4, pid: 11, frame: s.records[3].frame, display: wide, min: true),
            w(5, pid: 13, app: "com.example.chat", frame: CGRect(x: 200, y: 80, width: 900, height: 700), min: true),
        ]
        // The switch that left Personal minimized its windows.
        s.records[3].minimizedByFreeDesk = true
        s.records[4].minimizedByFreeDesk = true
        return (s, observed)
    }

    func testSwitchMinimizesLeavingAndRestoresTargetBackToFront() {
        let (s, observed) = sample()
        let plan = SwitchPlanner.plan(state: s, from: "work", to: "personal", observed: observed,
                                      displays: frames, layouts: SavedLayouts())
        XCTAssertEqual(Set(plan.minimize), [WindowKey(pid: 10, windowId: 1), WindowKey(pid: 11, windowId: 2)],
                       "every on-screen Work window, on every display; the operator-minimized one is already minimized")
        XCTAssertEqual(plan.restore.map(\.window.windowId), [4, 5], "back (z 1) to front (z 0)")
        XCTAssertTrue(plan.restore.allSatisfy(\.unminimize))
        // Both come back to their recorded frames by themselves.
        XCTAssertEqual(plan.restore.map(\.frame), [nil, nil])
        XCTAssertEqual(plan.restore.map(\.source), [.unchanged, .unchanged])
        XCTAssertEqual(plan.front, WindowKey(pid: 13, windowId: 5))
        XCTAssertEqual(plan.unreachable, 0)
    }

    func testSwitchBackKeepsOperatorMinimizedWindowMinimizedAndSetsFrames() {
        var (s, observed) = sample()
        s.active = "personal"
        // After the switch to Personal, macOS reports Work minimized and the
        // browser window moved by an app on its own.
        observed[0].isMinimized = true
        observed[1].isMinimized = true
        observed[1].frame = CGRect(x: -1900, y: 20, width: 1000, height: 800)
        observed[3].isMinimized = false
        observed[4].isMinimized = false
        let plan = SwitchPlanner.plan(state: s, from: "personal", to: "work", observed: observed,
                                      displays: frames, layouts: SavedLayouts())
        XCTAssertEqual(Set(plan.minimize.map(\.windowId)), [4, 5])
        XCTAssertEqual(plan.restore.map(\.window.windowId), [1, 2], "window 3 stays minimized")
        XCTAssertEqual(plan.restore[1].frame, CGRect(x: -1920, y: 0, width: 1920, height: 1050))
        XCTAssertEqual(plan.restore[1].source, .record)
        XCTAssertEqual(plan.restore[0].frame, nil, "already at its record")
        XCTAssertEqual(plan.front, WindowKey(pid: 11, windowId: 2))
    }

    func testSwitchWithTheUltrawideUnpluggedUsesTheSavedLayoutOrLeavesTheWindow() {
        let (s, observed) = sample()
        let noWide: Set<String> = [builtIn, left]
        var plan = SwitchPlanner.plan(state: s, from: "work", to: "personal", observed: observed,
                                      displays: frames(noWide), layouts: SavedLayouts())
        let four = plan.restore.first { $0.window.windowId == 4 }
        XCTAssertEqual(four?.source, .noTarget)
        XCTAssertNil(four?.frame)
        XCTAssertEqual(four?.unminimize, true)

        let layouts = SavedLayouts(workspaces: [WorkspaceLayout(workspace: "personal", savedAt: "", windows: [
            SavedWindow(app: "com.example.browser", display: wide, frame: .init(x: 1512, y: 0, width: 2560, height: 1050)),
            SavedWindow(app: "com.example.browser", display: left, frame: .init(x: -1900, y: 0, width: 1800, height: 1000)),
        ])])
        plan = SwitchPlanner.plan(state: s, from: "work", to: "personal", observed: observed,
                                  displays: frames(noWide), layouts: layouts)
        let placed = plan.restore.first { $0.window.windowId == 4 }
        XCTAssertEqual(placed?.source, .savedLayout)
        XCTAssertEqual(placed?.frame, CGRect(x: -1900, y: 0, width: 1800, height: 1000), "the entry on a connected display")
    }

    func testFullScreenAndUnreachableWindowsAreLeftAlone() {
        var (s, observed) = sample()
        observed[1].isFullScreen = true            // Work browser in full screen
        observed.remove(at: 4)                      // Personal chat on another Space
        s.records[4].zIndex = 0
        let plan = SwitchPlanner.plan(state: s, from: "work", to: "personal", observed: observed,
                                      displays: frames, layouts: SavedLayouts())
        XCTAssertEqual(plan.minimize.map(\.windowId), [1])
        XCTAssertEqual(plan.restore.map(\.window.windowId), [4])
        XCTAssertEqual(plan.unreachable, 1)
        XCTAssertEqual(plan.front, WindowKey(pid: 11, windowId: 4))
    }

    func testBeginAndFinishMarkThePendingSwitch() {
        var s = state(active: "work")
        let p = SwitchPlanner.begin(&s, to: "personal", now: t0)
        XCTAssertEqual(s.active, "personal")
        XCTAssertEqual(s.pendingSwitch, p)
        XCTAssertEqual(p.from, "work")
        SwitchPlanner.finish(&s)
        XCTAssertNil(s.pendingSwitch)
    }

    func testTenSwitchesReturnEveryWindowToItsFrame() {
        // Simulates the window server: the planner's actions are applied to
        // the observed windows. Every switch puts every window back to its
        // record.
        var (s, observed) = sample()
        let original = Dictionary(uniqueKeysWithValues: s.records.map { ($0.windowId, $0.frame) })
        for n in 0..<10 {
            let from = s.active, to = from == "work" ? "personal" : "work"
            _ = WindowRegistry.reconcile(&s, scan: scan(observed), options: .init(allowAdoption: false))
            let plan = SwitchPlanner.plan(state: s, from: from, to: to, observed: observed,
                                          displays: frames, layouts: SavedLayouts())
            _ = SwitchPlanner.begin(&s, to: to, now: t0.addingTimeInterval(Double(n)))
            for ref in plan.minimize {
                let i = observed.firstIndex { $0.windowId == ref.windowId }!
                observed[i].isMinimized = true
                observed[i].zIndex = nil
            }
            for step in plan.restore {
                let i = observed.firstIndex { $0.windowId == step.window.windowId }!
                if step.unminimize { observed[i].isMinimized = false }
                if let f = step.frame { observed[i].frame = f }
            }
            SwitchPlanner.finish(&s)
            // The window server lists front to back after the switch.
            for (z, step) in plan.restore.reversed().enumerated() {
                let i = observed.firstIndex { $0.windowId == step.window.windowId }!
                observed[i].zIndex = z
            }
            for step in plan.restore {
                let i = observed.firstIndex { $0.windowId == step.window.windowId }!
                XCTAssertEqual(observed[i].frame, original[step.window.windowId], "switch \(n + 1), window \(step.window.windowId)")
            }
        }
        XCTAssertEqual(s.active, "work")
        XCTAssertTrue(observed.first { $0.windowId == 3 }!.isMinimized, "the operator's minimized window stayed minimized")
    }

    // MARK: Display return

    func testDisplayReturnMovesActiveWindowsBack() {
        var s = state(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, frame: CGRect(x: 1600, y: 10, width: 1000, height: 800), display: wide)]),
                                     options: .init(firstScan: true))
        // The ultrawide is unplugged: macOS moves the window to the built-in display.
        let displaced = CGRect(x: 10, y: 40, width: 1000, height: 800)
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, frame: displaced, display: builtIn)], displays: [builtIn, left]),
                                     options: .init())
        XCTAssertEqual(s.records[0].frame, CGRect(x: 1600, y: 10, width: 1000, height: 800), "the target is kept")
        XCTAssertEqual(s.records[0].display, wide)
        XCTAssertEqual(s.records[0].displacedFrame, displaced)
        XCTAssertEqual(DisplayReturn.plan(state: s, observed: [w(1, frame: displaced)], displays: frames([builtIn, left])), [],
                       "the display is still away")
        // The ultrawide returns; the window is still where macOS put it.
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, frame: displaced, display: builtIn)]), options: .init())
        XCTAssertEqual(s.records[0].frame, CGRect(x: 1600, y: 10, width: 1000, height: 800), "the target survives the scan")
        let back = DisplayReturn.plan(state: s, observed: [w(1, frame: displaced, display: builtIn)], displays: frames)
        XCTAssertEqual(back.map(\.frame), [CGRect(x: 1600, y: 10, width: 1000, height: 800)])
        // After the move the record follows the window again.
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, frame: CGRect(x: 1600, y: 10, width: 1000, height: 800), display: wide)]),
                                     options: .init())
        XCTAssertNil(s.records[0].displacedFrame)
        XCTAssertEqual(DisplayReturn.plan(state: s, observed: [w(1, frame: CGRect(x: 1600, y: 10, width: 1000, height: 800), display: wide)],
                                          displays: frames), [])
    }

    // MARK: Saved layout

    func testSaveLayoutAndEntrySelection() {
        let (s, _) = sample()
        let layout = SavedLayoutMatcher.build(workspace: "work", state: s, savedAt: t0)
        XCTAssertEqual(layout.windows.map(\.app), ["com.example.browser", "com.example.editor", "com.example.mail"])
        XCTAssertEqual(layout.windows[0].display, left)
        XCTAssertEqual(SavedLayouts.validate(SavedLayouts(workspaces: [layout])), [])

        let l = WorkspaceLayout(workspace: "work", savedAt: "", windows: [
            SavedWindow(app: "a", title: "One", display: builtIn, frame: .init(x: 0, y: 0, width: 10, height: 10)),
            SavedWindow(app: "a", title: "Two", document: "file:///tmp/example/two.txt", display: builtIn,
                        frame: .init(x: 20, y: 0, width: 10, height: 10)),
            SavedWindow(app: "a", title: "Inbox (3)", display: wide, frame: .init(x: 40, y: 0, width: 10, height: 10)),
        ])
        XCTAssertEqual(SavedLayoutMatcher.entry(app: "a", title: "x", document: "file:///tmp/example/two.txt", layout: l,
                                                connected: displays, taken: []), 1)
        XCTAssertEqual(SavedLayoutMatcher.entry(app: "a", title: "One", document: nil, layout: l, connected: displays, taken: []), 0)
        XCTAssertEqual(SavedLayoutMatcher.entry(app: "a", title: "Inbox (9)", document: nil, layout: l, connected: displays, taken: []), 2)
        XCTAssertEqual(SavedLayoutMatcher.entry(app: "a", title: "Inbox (9)", document: nil, layout: l,
                                                connected: [builtIn], taken: []), 0, "entry 2's display is gone")
        XCTAssertNil(SavedLayoutMatcher.entry(app: "b", title: nil, document: nil, layout: l, connected: displays, taken: []))
        XCTAssertNil(SavedLayoutMatcher.entry(app: "a", title: nil, document: nil, layout: l, connected: displays, taken: [0, 1, 2]))
    }

    func testSavedLayoutDocumentRoundTrip() {
        let layouts = SavedLayouts(workspaces: [WorkspaceLayout(workspace: "work", savedAt: "2026-12-04T09:00:00Z", windows: [
            SavedWindow(app: "a", title: "T", document: "file:///tmp/example/a.txt", display: builtIn,
                        frame: .init(x: 1, y: 2, width: 3, height: 4)),
        ])])
        let sink = IssueSink()
        let read = SavedLayouts.read(layouts.json(), sink: sink)
        XCTAssertEqual(sink.issues, [])
        XCTAssertEqual(read, layouts)
    }

    // MARK: windows.json

    func testStateFileRoundTripAndDamagedFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-ws-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(WorkspaceStateStore.fileName)
        XCTAssertEqual(WorkspaceStateStore.load(url), .missing)
        var (s, _) = sample()
        s.pendingSwitch = PendingSwitch(from: "work", to: "personal", startedAt: t0)
        try WorkspaceStateStore.save(s, to: url)
        XCTAssertEqual(WorkspaceStateStore.load(url), .loaded(s))

        try Data("{ not json".utf8).write(to: url)
        guard case .damaged(_, let moved?) = WorkspaceStateStore.load(url, now: t0) else { return XCTFail("expected damaged") }
        XCTAssertTrue(moved.hasPrefix("windows.json.damaged-"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(moved).path))
    }

    // MARK: Dock and previews

    func testPreviewSplitAndHiddenDockEntries() {
        let (s, _) = sample()
        let windows = [
            PreviewWindow(pid: 11, windowId: 2, axIndex: 0, title: "Board", frame: nil, isMinimized: false, isOnScreen: true),
            PreviewWindow(pid: 11, windowId: 4, axIndex: 1, title: "Video", frame: nil, isMinimized: true, isOnScreen: false),
            PreviewWindow(pid: 11, windowId: 77, axIndex: 2, title: "No record yet", frame: nil, isMinimized: false, isOnScreen: true),
        ]
        let split = WorkspaceVisibility.previewSplit(windows: windows, state: s, names: ["personal": "Personal"])
        XCTAssertEqual(split.shown.map(\.windowId), [2, 77])
        XCTAssertEqual(split.other, OtherWorkspaceWindows(count: 1, workspaceName: "Personal"))

        func entry(_ id: String, pids: [Int32], pinned: Bool) -> DockAppEntry {
            DockAppEntry(id: id, kind: .app(bundleId: id), label: id, pids: pids, isPinned: pinned)
        }
        let apps = [entry("chat", pids: [13], pinned: false), entry("chat-pinned", pids: [13], pinned: true),
                    entry("browser", pids: [11], pinned: false), entry("idle", pids: [99], pinned: false)]
        XCTAssertEqual(WorkspaceVisibility.hiddenDockEntries(apps: apps, state: s), ["chat"])
        XCTAssertEqual(WorkspaceVisibility.windowsInActive(pids: [11], state: s).active, 1)
        XCTAssertEqual(WorkspaceVisibility.windowsInActive(pids: [11], state: s).other, 1)
    }

    func testAppKeyAndMoveMenu() {
        var settings = DockSettings()
        settings.hideApps = [HideRule(kind: .namePattern, value: "Chromium")]
        XCTAssertNil(WorkspaceAppKey.key(for: RunningProcess(pid: 1, bundleId: "org.example.chromium", name: "Chromium"), settings: settings))
        XCTAssertEqual(WorkspaceAppKey.key(for: RunningProcess(pid: 1, bundleId: "com.example.mail", name: "Mail"), settings: settings),
                       "com.example.mail")
        XCTAssertEqual(WorkspaceAppKey.key(for: RunningProcess(pid: 7, bundleId: nil, name: "tool"), settings: settings), "pid:7")

        let app = DockAppEntry(id: "app:com.example.mail", kind: .app(bundleId: "com.example.mail"), label: "Mail",
                               bundleId: "com.example.mail", pids: [1], isPinned: true)
        let items = DockMenuModel.items(for: app, workspaceName: "Work", option: false,
                                        moveTargets: [(id: "personal", name: "Personal")])
        XCTAssertTrue(items.contains(.moveWindows(workspaceId: "personal", workspaceName: "Personal")))
        XCTAssertEqual(DockMenuItem.moveWindows(workspaceId: "personal", workspaceName: "Personal").title, "Move windows to Personal")
    }

    // MARK: Review fixes (P5 review, 2026-12-04)

    func testCoverageFindsOnScreenWindowsMissingFromAccessibility() {
        let onScreen: [(id: UInt32, bounds: CGRect)] = [
            (1, CGRect(x: 0, y: 0, width: 800, height: 600)),
            (2, CGRect(x: 0, y: 0, width: 800, height: 600)),
            (3, CGRect(x: 0, y: 0, width: 20, height: 20)),      // helper window, not counted
        ]
        XCTAssertEqual(WindowCoverage.missing(accessibility: [1], onScreen: onScreen), [2])
        XCTAssertEqual(WindowCoverage.missing(accessibility: [], onScreen: onScreen), [1, 2], "success with an empty list")
        XCTAssertEqual(WindowCoverage.missing(accessibility: [1, 2], onScreen: onScreen), [])
    }

    func testRetryBackoffGrowsAndResets() {
        var b = RetryBackoff<Int32>()
        XCTAssertTrue(b.due(7, now: t0))
        b.failed(7, now: t0)
        XCTAssertFalse(b.due(7, now: t0.addingTimeInterval(1)))
        XCTAssertTrue(b.due(7, now: t0.addingTimeInterval(2)))
        var now = t0
        for _ in 0..<10 { b.failed(7, now: now); now = now.addingTimeInterval(100) }
        XCTAssertEqual(b.interval(7), RetryBackoff<Int32>.maximum)
        b.succeeded(7)
        XCTAssertTrue(b.due(7, now: now))
        b.failed(8, now: now)
        b.retain([7])
        XCTAssertNil(b.interval(8))
    }

    func testDegradedAppKeepsRecordsAndStaysInTheDock() {
        var s = state()
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, pid: 300, app: "com.example.chat")]), options: .init(firstScan: true))
        _ = WindowRegistry.move(&s, windowId: 1, pid: 300, to: "personal")
        // Accessibility answers with an empty list; the window server still
        // lists the window as alive.
        var degraded = scan([], running: [300: "com.example.chat"], alive: [1])
        degraded.degradedPids = [300]
        var r = WindowRegistry.reconcile(&s, scan: degraded, options: .init())
        XCTAssertEqual(r.gone, 0)
        XCTAssertEqual(s.records[0].workspace, "personal", "membership unchanged")
        XCTAssertTrue(s.records[0].isAlive)
        // Even when the window server no longer lists the id (another Space),
        // a degraded app's record is not closed.
        degraded.aliveWindowIds = []
        r = WindowRegistry.reconcile(&s, scan: degraded, options: .init())
        XCTAssertEqual(r.gone, 0)
        let app = DockAppEntry(id: "chat", kind: .app(bundleId: "com.example.chat"), label: "Chat", pids: [300], isPinned: false)
        XCTAssertEqual(WorkspaceVisibility.hiddenDockEntries(apps: [app], state: s), ["chat"])
        XCTAssertEqual(WorkspaceVisibility.hiddenDockEntries(apps: [app], state: s, degraded: [300]), [],
                       "FreeDesk cannot see all its windows: not hidden")
    }

    func testUnreachableWindowKeepsItsGoalAcrossARestartAndIsNotAdopted() throws {
        var (s, observed) = sample()
        // The browser (pid 11) does not answer during Work → Personal.
        let reachable = observed.filter { $0.pid != 11 }
        let plan = SwitchPlanner.plan(state: s, from: "work", to: "personal", observed: reachable,
                                      displays: frames, layouts: SavedLayouts())
        XCTAssertEqual(Set(plan.unreachableWindows), [WindowKey(pid: 11, windowId: 2), WindowKey(pid: 11, windowId: 4)])
        _ = SwitchPlanner.begin(&s, to: "personal", now: t0)
        XCTAssertEqual(s.records.first { $0.windowId == 2 }?.goal, .minimized)
        XCTAssertEqual(s.records.first { $0.windowId == 4 }?.goal, .visible)

        // FreeDesk restarts: the goals are in windows.json.
        s = try WorkspaceStateStore.decode(WorkspaceStateStore.encode(s))
        XCTAssertEqual(s.records.first { $0.windowId == 2 }?.goal, .minimized)

        // The browser answers again at the first scan after the restart; its Work
        // window is on screen and focused.
        observed[1].isFocused = true
        let r = WindowRegistry.reconcile(&s, scan: scan(observed), options: .init(startup: .restart))
        XCTAssertEqual(r.adopted.count, 0, "a window with an open minimize goal is never adopted")
        XCTAssertTrue(r.reminimize.contains(WindowKey(pid: 11, windowId: 2)))
        XCTAssertTrue(r.retryRestore.contains(WindowKey(pid: 11, windowId: 4)), "the Personal window is still minimized")
        XCTAssertEqual(s.records.first { $0.windowId == 2 }?.workspace, "work")

        // The next scan sees both goals met.
        observed[1].isMinimized = true
        observed[3].isMinimized = false
        _ = WindowRegistry.reconcile(&s, scan: scan(observed), options: .init())
        XCTAssertNil(s.records.first { $0.windowId == 2 }?.goal)
        XCTAssertNil(s.records.first { $0.windowId == 4 }?.goal)
    }

    func testMoveSetsTheGoal() {
        var s = state()
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1)]), options: .init(firstScan: true))
        XCTAssertTrue(WindowRegistry.move(&s, windowId: 1, pid: 100, to: "personal"))
        XCTAssertEqual(s.records[0].goal, .minimized)
        XCTAssertFalse(WindowRegistry.move(&s, windowId: 1, pid: 100, to: "work"))
        XCTAssertNil(s.records[0].goal)
    }

    func testDisplayConnectedInAnotherPlaceMovesTheFrameWithIt() {
        // The ultrawide was at the right of the built-in display; it comes
        // back at the left (same UUID, new origin).
        let oldWide = CGRect(x: 1512, y: 0, width: 2560, height: 1080)
        let newWide = CGRect(x: -2560, y: 0, width: 2560, height: 1080)
        let recorded = CGRect(x: 1600, y: 10, width: 1000, height: 800)
        XCTAssertEqual(ScreenPlacement.place(recorded, recordedDisplay: oldWide, current: newWide),
                       CGRect(x: -2472, y: 10, width: 1000, height: 800))
        // An older record without the display frame, far from the display:
        // centered on it instead of being sent off-screen.
        let legacy = ScreenPlacement.place(recorded, recordedDisplay: nil, current: newWide)
        XCTAssertEqual(legacy, CGRect(x: -1780, y: 140, width: 1000, height: 800))
        XCTAssertTrue(newWide.contains(legacy))
        // Larger than the display: limited to it.
        XCTAssertEqual(ScreenPlacement.clamp(CGRect(x: 100, y: -50, width: 3000, height: 2000), to: newWide), newWide)
        // A fixed-size window wider than wanted stays inside the display.
        XCTAssertEqual(ScreenPlacement.origin(for: CGPoint(x: -400, y: 900), actualSize: CGSize(width: 600, height: 400),
                                              display: newWide), CGPoint(x: -600, y: 680))

        // The planner uses it.
        var s = state(active: "personal")
        s.records = [WindowRecord(windowId: 9, pid: 5, app: "a", workspace: "work", frame: recorded, display: wide,
                                  firstSeen: t0, lastSeen: t0)]
        s.records[0].displayFrame = oldWide
        var moved = frames
        moved[wide] = newWide
        let plan = SwitchPlanner.plan(state: s, from: "personal", to: "work",
                                      observed: [w(9, pid: 5, app: "a", frame: CGRect(x: 0, y: 0, width: 10, height: 10), min: true)],
                                      displays: moved, layouts: SavedLayouts())
        XCTAssertEqual(plan.restore.first?.frame, CGRect(x: -2472, y: 10, width: 1000, height: 800))
        XCTAssertEqual(plan.restore.first?.display, newWide)
    }

    func testRestartAppliesTheSavedLayoutButFirstUseDoesNot() {
        let saved = CGRect(x: 100, y: 130, width: 1000, height: 700)
        let layouts = SavedLayouts(workspaces: [WorkspaceLayout(workspace: "work", savedAt: "", windows: [
            SavedWindow(app: "com.example.mail", title: "Inbox", display: builtIn, frame: .init(saved)),
            SavedWindow(app: "com.example.browser", display: left, frame: .init(x: -1800, y: 40, width: 1200, height: 900)),
        ])])
        let mail = w(1, pid: 10, app: "com.example.mail", title: "Inbox", frame: CGRect(x: 300, y: 200, width: 900, height: 600))
        let browser = w(2, pid: 11, frame: CGRect(x: 0, y: 30, width: 800, height: 600))

        // First use: windows stay where they are.
        var first = state()
        var r = WindowRegistry.reconcile(&first, scan: scan([mail, browser]), options: .init(startup: .firstUse, layouts: layouts))
        XCTAssertEqual(r.placements.compactMap(\.frame), [])

        // Restart: Mail has a record at another place; the browser window has
        // no record. Both go to their saved entries.
        var s = state()
        s.records = [WindowRecord(windowId: 1, pid: 10, app: "com.example.mail", title: "Inbox", workspace: "work",
                                  frame: CGRect(x: 300, y: 200, width: 900, height: 600), display: builtIn,
                                  firstSeen: t0, lastSeen: t0)]
        r = WindowRegistry.reconcile(&s, scan: scan([mail, browser]), options: .init(startup: .restart, layouts: layouts))
        let byId = Dictionary(uniqueKeysWithValues: r.placements.map { ($0.windowId, $0.frame) })
        XCTAssertEqual(byId[1] ?? nil, saved)
        XCTAssertEqual(byId[2] ?? nil, CGRect(x: -1800, y: 40, width: 1200, height: 900))
        XCTAssertEqual(s.record(windowId: 1, pid: 10)?.frame, saved)
    }

    func testIdenticalTitlesRecreatedInReverseOrderAreMatchedByFrame() {
        let records = [
            gone(1, ws: "work", title: "New Tab", frame: CGRect(x: -1900, y: 30, width: 1200, height: 900), rank: 0, display: left),
            gone(2, ws: "personal", title: "New Tab", frame: CGRect(x: 1600, y: 30, width: 1400, height: 900), rank: 1, display: wide),
        ]
        // The restarted app opens the ultrawide window first.
        let new = [w(31, pid: 300, title: "New Tab", frame: CGRect(x: 1602, y: 32, width: 1400, height: 900)),
                   w(32, pid: 300, title: "New Tab", frame: CGRect(x: -1898, y: 30, width: 1200, height: 900))]
        let m = WindowMatcher.match(new: new, records: records, runningApps: [300: "com.example.browser"], now: t0)
        let ws = Dictionary(uniqueKeysWithValues: m.map { (new[$0.window].windowId, records[$0.record].workspace) })
        XCTAssertEqual(ws[31], "personal")
        XCTAssertEqual(ws[32], "work")
    }

    func testRunningAppReopeningAWindowIsMatchedByFrame() {
        let records = [gone(1, ws: "personal", title: nil, frame: CGRect(x: 300, y: 300, width: 640, height: 480), goneAt: t0)]
        let m = WindowMatcher.match(new: [w(5, frame: CGRect(x: 302, y: 298, width: 640, height: 480))], records: records,
                                    runningApps: [100: "com.example.browser"], now: t0.addingTimeInterval(30))
        XCTAssertEqual(m.map(\.reason), [.frame])
    }

    func testSavedLayoutDisplayFrameRoundTrip() {
        let layouts = SavedLayouts(workspaces: [WorkspaceLayout(workspace: "work", savedAt: "2026-12-04T09:00:00Z", windows: [
            SavedWindow(app: "a", display: builtIn, frame: .init(x: 1, y: 2, width: 3, height: 4),
                        displayFrame: .init(x: 0, y: 0, width: 1512, height: 982)),
        ])])
        let sink = IssueSink()
        XCTAssertEqual(SavedLayouts.read(layouts.json(), sink: sink), layouts)
        XCTAssertEqual(sink.issues, [])
    }
}
