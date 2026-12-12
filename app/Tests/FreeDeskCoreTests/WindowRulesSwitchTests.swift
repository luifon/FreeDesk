import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

/// Review findings on the window-rules change whose fixes added an API
/// (`switchingTo`, `RecentMinimizes`), so the tests cannot run against the
/// earlier commit. Synthetic apps and display UUIDs only.
@Suite("Window rules during a switch")
struct WindowRulesSwitchTests {
    let display = "11111111-1111-1111-1111-111111111111"
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var frames: [String: CGRect] { [display: CGRect(x: 0, y: 0, width: 1512, height: 982)] }
    let calls = WindowRule(id: "chat-calls", app: .bundle("com.example.chat"), titleContains: "call", workspace: "personal")
    let key = WindowKey(pid: 100, windowId: 1)

    func w(_ id: UInt32, app: String = "com.example.chat", title: String? = "Call", min: Bool = false) -> ObservedWindow {
        ObservedWindow(windowId: id, pid: 100, app: app, title: title, frame: CGRect(x: 100, y: 100, width: 400, height: 300),
                       display: display, isMinimized: min)
    }

    func scan(_ windows: [ObservedWindow]) -> WindowScan {
        WindowScan(observed: windows, connectedDisplays: [display], displayFrames: frames, now: t0)
    }

    // Finding 2
    @Test("The scan before a switch to Personal does not minimize a ruled Personal window that came back")
    func scanBeforeSwitchKeepsTargetWindows() {
        var s = WorkspaceState(active: "work")
        var r = WindowRecord(windowId: 1, pid: 100, app: "com.example.chat", workspace: "personal",
                             frame: CGRect(x: 100, y: 100, width: 400, height: 300), display: display, firstSeen: t0, lastSeen: t0)
        r.minimizedByFreeDesk = true
        s.records = [r]
        // Without a switch the window is minimized again.
        var copy = s
        #expect(WindowRegistry.reconcile(&copy, scan: scan([w(1)]), options: .init(rules: [calls])).reminimize == [key])
        // The scan of a switch to Personal leaves it, and the switch keeps it
        // on screen (no step needed).
        let result = WindowRegistry.reconcile(&s, scan: scan([w(1)]), options: .init(rules: [calls], switchingTo: "personal"))
        #expect(result.reminimize.isEmpty)
        #expect(result.ruled.isEmpty)
        // A new ruled window too.
        let fresh = WindowRegistry.reconcile(&s, scan: scan([w(1), w(2)]), options: .init(rules: [calls], switchingTo: "personal"))
        #expect(fresh.placements.first { $0.windowId == 2 }?.minimize == false)
        _ = SwitchPlanner.begin(&s, to: "personal", now: t0)
        #expect(s.record(windowId: 1, pid: 100)?.goal == .visible)
    }

    // Finding 3
    @Test("A successful restore clears the recent minimize: the app's own minimize right after is not taken for FreeDesk's")
    func restoreClearsRecentMinimize() {
        var recent = RecentMinimizes()
        recent.minimized([key], now: t0)
        #expect(recent.current(now: t0.addingTimeInterval(1)) == [key])
        recent.restored([key])
        #expect(recent.current(now: t0.addingTimeInterval(1)).isEmpty)
        recent.minimized([key], now: t0)
        #expect(recent.current(now: t0.addingTimeInterval(11)).isEmpty, "entries end after 10 seconds")

        // The whole sequence: Work → Personal minimizes the window, Personal →
        // Work restores it, its app hides it again at once.
        var s = WorkspaceState(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes", title: nil)]), options: .init(firstScan: true))
        _ = SwitchPlanner.begin(&s, to: "personal", now: t0)
        WindowRegistry.markMinimizedByFreeDesk(&s, [key])
        recent.minimized([key], now: t0)
        SwitchPlanner.finish(&s)
        _ = SwitchPlanner.begin(&s, to: "work", now: t0)
        WindowRegistry.markRestored(&s, [key])
        recent.restored([key])
        SwitchPlanner.finish(&s)
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes", title: nil, min: true)]),
                                         options: .init(minimizedByFreeDesk: recent.current(now: t0.addingTimeInterval(2))))
        #expect(r.retryRestore.isEmpty, "left hidden")
        #expect(s.records[0].minimizedByFreeDesk == false)
    }
}
