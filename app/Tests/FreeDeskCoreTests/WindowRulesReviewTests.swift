import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

/// Review findings on the window-rules change (2026-12-12). These tests use
/// only APIs that existed in commit 63a422e, so they can be run against it:
/// each failed there. Synthetic apps and display UUIDs only.
@Suite("Window rules review")
struct WindowRulesReviewTests {
    let display = "11111111-1111-1111-1111-111111111111"
    let other = "22222222-2222-2222-2222-222222222222"
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var frames: [String: CGRect] {
        [display: CGRect(x: 0, y: 0, width: 1512, height: 982), other: CGRect(x: 1512, y: 0, width: 1920, height: 1080)]
    }

    let calls = WindowRule(id: "chat-calls", app: .bundle("com.example.chat"), titleContains: "call", workspace: "personal")

    func w(_ id: UInt32, app: String = "com.example.chat", title: String? = nil, min: Bool = false,
           frame: CGRect = CGRect(x: 100, y: 100, width: 400, height: 300), display: String?? = .none) -> ObservedWindow {
        ObservedWindow(windowId: id, pid: 100, app: app, title: title, frame: frame,
                       display: display ?? self.display, isMinimized: min)
    }

    func scan(_ windows: [ObservedWindow], displays: Set<String>? = nil) -> WindowScan {
        let connected = displays ?? Set(frames.keys)
        return WindowScan(observed: windows, connectedDisplays: connected,
                          displayFrames: frames.filter { connected.contains($0.key) }, now: t0)
    }

    // Finding 4
    @Test("An old windows.json record that a switch wants on screen keeps its goal when its app answers only later")
    func legacyRecordMissedAtFirstScan() throws {
        let json = """
        {"schemaVersion":1,"active":"personal","records":[{"windowId":7,"pid":100,"app":"com.example.notes",
        "workspace":"personal","frame":[[100,100],[400,300]],"display":"\(display)","goal":"visible","minimized":false,
        "shownSinceActive":false,"creationRank":0,"firstSeen":"2026-12-01T10:00:00Z","lastSeen":"2026-12-01T10:00:00Z"}]}
        """
        var s = try WorkspaceStateStore.decode(Data(json.utf8))
        // First scan after the start: the app does not answer.
        var first = scan([])
        first.unresponsivePids = [100]
        first.runningApps = [100: "com.example.notes"]
        _ = WindowRegistry.reconcile(&s, scan: first, options: .init(startup: .restart))
        // A later scan reaches it, still minimized.
        let r = WindowRegistry.reconcile(&s, scan: scan([w(7, app: "com.example.notes", min: true)]), options: .init())
        #expect(r.retryRestore == [WindowKey(pid: 100, windowId: 7)])
        #expect(s.records[0].goal == .visible)
    }

    // Finding 5, switch
    @Test("A switch does not move a window that its app keeps on no display")
    func switchLeavesOffScreenWindow() {
        var s = WorkspaceState(active: "work")
        var r = WindowRecord(windowId: 1, pid: 100, app: "com.example.notes", workspace: "personal",
                             frame: CGRect(x: 100, y: 100, width: 400, height: 300), display: display,
                             firstSeen: t0, lastSeen: t0)
        r.minimizedByFreeDesk = true
        s.records = [r]
        let hidden = w(1, app: "com.example.notes", frame: CGRect(x: -20000, y: -20000, width: 400, height: 300), display: .some(nil))
        let plan = SwitchPlanner.plan(state: s, from: "work", to: "personal", observed: [hidden],
                                      displays: frames, layouts: SavedLayouts())
        #expect(plan.restore.isEmpty)
    }

    // Finding 5, display return
    @Test("A window that its app moved off screen while a display was disconnected is not moved back when it returns")
    func displayReturnLeavesOffScreenWindow() {
        var s = WorkspaceState(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes", frame: CGRect(x: 1600, y: 100, width: 400, height: 300),
                                                     display: .some(other))]), options: .init(firstScan: true))
        // The display is removed; the app moves the window off every display.
        let hiddenFrame = CGRect(x: -20000, y: -20000, width: 400, height: 300)
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes", frame: hiddenFrame, display: .some(nil))],
                                                    displays: [display]), options: .init())
        // The display returns; the window is still off screen.
        let observed = [w(1, app: "com.example.notes", frame: hiddenFrame, display: .some(nil))]
        _ = WindowRegistry.reconcile(&s, scan: scan(observed), options: .init())
        #expect(DisplayReturn.plan(state: s, observed: observed, displays: frames).isEmpty)
    }

    // Finding 6, rule removed
    @Test("A window that a rule moved goes back to its workspace when the rule is removed, and is restored there")
    func ruleRemovedReturnsWindow() {
        var s = WorkspaceState(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call with Ana")]), options: .init(firstScan: true))
        // The rule moves it to Personal; FreeDesk minimizes it.
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call with Ana")]), options: .init(rules: [calls]))
        WindowRegistry.markMinimizedByFreeDesk(&s, [WindowKey(pid: 100, windowId: 1)])
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call with Ana", min: true)]), options: .init(rules: [calls]))
        #expect(s.records[0].workspace == "personal")
        // The rule is removed.
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call with Ana", min: true)]), options: .init())
        #expect(s.records[0].workspace == "work")
        #expect(r.retryRestore == [WindowKey(pid: 100, windowId: 1)], "FreeDesk minimized it for the rule: restored")
    }

    // Finding 6, rule narrowed
    @Test("A window that a rule placed when it appeared goes back when a narrower rule no longer matches it")
    func ruleNarrowedReturnsWindow() {
        var s = WorkspaceState(active: "work")
        let everything = WindowRule(id: "chat", app: .bundle("com.example.chat"), workspace: "personal")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Inbox")]), options: .init(rules: [everything]))
        #expect(s.records[0].workspace == "personal")
        // The title is narrowed to "call": the inbox window no longer matches.
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Inbox")]), options: .init(rules: [calls]))
        #expect(s.records[0].workspace == "work")
        #expect(r.reminimize.isEmpty)
    }

    // Finding 9
    @Test("\"app\": \"instance:<id>\" in a rule is refused")
    func instanceWrittenAsApp() throws {
        let found = try issues { $0["windowRules"] = .array([.object(JSONObject([
            ("id", .string("a")), ("app", .string("instance:missing")), ("workspace", .string("work")),
        ]))]) }
        #expect(found.map(\.path.description) == ["windowRules[0].app"])
    }
}
