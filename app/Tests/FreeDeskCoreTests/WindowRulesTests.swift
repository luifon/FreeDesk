import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

/// Window rules (2026-12-12) and the fixes for windows that FreeDesk showed
/// although their app had hidden them. Synthetic apps and display UUIDs
/// only.
@Suite("Window rules")
struct WindowRulesTests {
    let display = "11111111-1111-1111-1111-111111111111"
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var frames: [String: CGRect] { [display: CGRect(x: 0, y: 0, width: 1512, height: 982)] }

    let chatCalls = WindowRule(id: "chat-calls", app: .bundle("com.example.chat"), titleContains: "call", workspace: "personal")
    let helper = WindowRule(id: "helper", app: .instance("helper"), workspace: "personal")

    func w(_ id: UInt32, pid: Int32 = 100, app: String = "com.example.chat", title: String? = nil, min: Bool = false,
           focused: Bool = false, frame: CGRect = CGRect(x: 100, y: 100, width: 400, height: 300),
           display: String?? = .none) -> ObservedWindow {
        ObservedWindow(windowId: id, pid: pid, app: app, title: title, frame: frame,
                       display: display ?? self.display, isMinimized: min, isFocused: focused)
    }

    func scan(_ windows: [ObservedWindow], at t: Date? = nil) -> WindowScan {
        WindowScan(observed: windows, connectedDisplays: [display], displayFrames: frames, now: t ?? t0)
    }

    func record(_ id: UInt32, pid: Int32 = 100, app: String = "com.example.chat", workspace: String,
                minimized: Bool = false) -> WindowRecord {
        WindowRecord(windowId: id, pid: pid, app: app, workspace: workspace,
                     frame: CGRect(x: 100, y: 100, width: 400, height: 300), display: display,
                     minimized: minimized, firstSeen: t0, lastSeen: t0)
    }

    // MARK: Matching

    @Test("A rule matches its app (bundle id without case, instance exactly) and the title text without case")
    func matching() {
        #expect(WindowRuleMatcher.matches(chatCalls, appKey: "com.Example.Chat", title: "Team Call — 3 people"))
        #expect(!WindowRuleMatcher.matches(chatCalls, appKey: "com.example.chat", title: "Inbox"))
        #expect(!WindowRuleMatcher.matches(chatCalls, appKey: "com.example.chat", title: nil), "no title: no match")
        #expect(!WindowRuleMatcher.matches(chatCalls, appKey: "com.example.mail", title: "Call"))
        #expect(WindowRuleMatcher.matches(helper, appKey: "instance:helper", title: nil), "no title text: every window")
        #expect(!WindowRuleMatcher.matches(helper, appKey: "instance:Helper", title: nil))
        #expect(!WindowRuleMatcher.matches(helper, appKey: "com.example.chat", title: nil),
                "an instance rule does not match the app's other processes")
        #expect(WindowRuleMatcher.names(appKey: "instance:helper", rules: [chatCalls, helper]))
        #expect(!WindowRuleMatcher.names(appKey: "com.example.mail", rules: [chatCalls, helper]))
    }

    // MARK: Membership

    @Test("A new ruled window joins the rule's workspace and is minimized when that workspace is not active")
    func newRuledWindow() {
        var s = WorkspaceState(active: "work")
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call with Ana"), w(2, title: "Inbox")]),
                                         options: .init(rules: [chatCalls]))
        #expect(s.record(windowId: 1, pid: 100)?.workspace == "personal")
        #expect(s.record(windowId: 2, pid: 100)?.workspace == "work", "an un-ruled window joins the active workspace")
        let call = r.placements.first { $0.windowId == 1 }
        #expect(call?.minimize == true)
        #expect(call?.workspace == "personal")
        #expect(r.placements.first { $0.windowId == 2 }?.minimize == false)
        #expect(r.ruled == [WindowKey(pid: 100, windowId: 1)])
        #expect(s.record(windowId: 1, pid: 100)?.shownSinceActive == false)
    }

    @Test("A ruled window in the active workspace stays on screen")
    func ruledWindowInActiveWorkspace() {
        var s = WorkspaceState(active: "personal")
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call")]), options: .init(rules: [chatCalls]))
        #expect(r.placements.first?.minimize == false)
        #expect(r.ruled.isEmpty)
        #expect(s.records.first?.workspace == "personal")
    }

    @Test("Ruled windows found at the first scan go to the rule's workspace")
    func ruledWindowAtFirstScan() {
        var s = WorkspaceState(active: "work")
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, pid: 300, app: "instance:helper")]),
                                         options: .init(firstScan: true, rules: [helper]))
        #expect(r.placements.first?.arrival == .found)
        #expect(r.placements.first?.minimize == true)
        #expect(s.records.first?.workspace == "personal")
    }

    @Test("A recreated window matched to a Work record follows the rule, not the record")
    func recreatedWindowFollowsTheRule() {
        var s = WorkspaceState(active: "work")
        var old = record(1, workspace: "work")
        old.title = "Call"
        old.goneSince = t0
        s.records = [old]
        let r = WindowRegistry.reconcile(&s, scan: scan([w(9, title: "Call")], at: t0.addingTimeInterval(5)),
                                         options: .init(rules: [chatCalls]))
        #expect(r.placements.first?.arrival == .rejoined(.title))
        #expect(r.placements.first?.minimize == true)
        #expect(r.placements.first?.workspace == "personal")
        #expect(r.ruled == [WindowKey(pid: 100, windowId: 9)])
    }

    @Test("A rule added while its window is on screen in Work moves it and minimizes it")
    func ruleAddedLater() {
        var s = WorkspaceState(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call")]), options: .init(firstScan: true))
        #expect(s.records[0].workspace == "work")
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call")]), options: .init(rules: [chatCalls]))
        #expect(s.records[0].workspace == "personal")
        #expect(r.reminimize == [WindowKey(pid: 100, windowId: 1)])
        #expect(r.ruled == [WindowKey(pid: 100, windowId: 1)])
    }

    @Test("A ruled window that its app brings back focused is minimized again and never adopted")
    func ruledWindowIsNeverAdopted() {
        var s = WorkspaceState(active: "work")
        s.records = [record(1, workspace: "personal")]
        let key = WindowKey(pid: 100, windowId: 1)
        for _ in 0..<5 {
            let r = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call", focused: true)]),
                                             options: .init(refusedMinimize: [1], rules: [chatCalls]))
            #expect(r.adopted.isEmpty)
            #expect(r.reminimize == [key], "minimized again every time, also after a refused minimize")
            #expect(r.ruled == [key])
            #expect(s.records[0].workspace == "personal")
        }
        // During a switch (no adoption) as well.
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Call")]),
                                         options: .init(allowAdoption: false, rules: [chatCalls]))
        #expect(r.reminimize == [key])
    }

    @Test("Without rules an un-minimized window of another workspace is still adopted (unchanged)")
    func unruledAdoptionUnchanged() {
        var s = WorkspaceState(active: "work")
        s.records = [record(1, workspace: "personal")]
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, title: "Inbox", focused: true)]),
                                         options: .init(rules: [chatCalls]))
        #expect(r.adopted.map(\.windowId) == [1])
        #expect(s.records[0].workspace == "work")
    }

    @Test("The loop guard leaves an un-ruled window alone after 3 times in a minute, a ruled window never")
    func loopGuard() {
        var guardian = ReminimizeLoopGuard()
        let plain = WindowKey(pid: 1, windowId: 1), ruled = WindowKey(pid: 2, windowId: 2)
        var left: Set<WindowKey> = []
        for i in 0..<10 {
            left = guardian.record([plain, ruled], ruled: [ruled], now: t0.addingTimeInterval(Double(i)))
        }
        #expect(left == [plain])
        // After a quiet minute the count starts again.
        left = guardian.record([plain], ruled: [], now: t0.addingTimeInterval(80))
        #expect(left.isEmpty)
    }

    @Test("The pacer minimizes 3 times at once, then waits 1, 2, 4 … at most 30 seconds")
    func pacer() {
        var p = RuleEnforcementPacer<Int>()
        var t = t0
        for _ in 0..<3 {
            #expect(p.delay(1, now: t) == 0)
            p.minimized(1, now: t)
            t += 0.1
        }
        #expect(abs(p.delay(1, now: t) - 0.9) < 0.001, "1 s after the third")
        t += 1
        p.minimized(1, now: t)
        #expect(abs(p.delay(1, now: t) - 2) < 0.001)
        for _ in 0..<10 { t += 30; p.minimized(1, now: t) }
        #expect(p.delay(1, now: t) <= 30)
        #expect(p.delay(2, now: t) == 0, "other windows are not delayed")
        #expect(p.delay(1, now: t + 61) == 0, "a quiet minute resets")
    }

    // MARK: Windows that their app minimized or hid

    @Test("A window that its app minimized in another workspace is not restored by a switch")
    func appMinimizedWindowStaysMinimized() {
        var s = WorkspaceState(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes")]), options: .init(firstScan: true))
        // Work → Personal: FreeDesk minimizes it.
        _ = SwitchPlanner.begin(&s, to: "personal", now: t0)
        WindowRegistry.markMinimizedByFreeDesk(&s, [WindowKey(pid: 100, windowId: 1)])
        SwitchPlanner.finish(&s)
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes", min: true)]), options: .init())
        #expect(s.records[0].minimizedByFreeDesk == true)
        var plan = SwitchPlanner.plan(state: s, from: "personal", to: "work",
                                      observed: [w(1, app: "com.example.notes", min: true)], displays: frames, layouts: SavedLayouts())
        #expect(plan.restore.map(\.window) == [WindowKey(pid: 100, windowId: 1)], "FreeDesk minimized it: restored")

        // Its app un-minimizes it (seen on screen) and minimizes it again
        // (for example to hide it): FreeDesk did not do that minimize.
        var s2 = s
        s2.records[0].workspace = "personal"
        s2.active = "work"
        _ = WindowRegistry.reconcile(&s2, scan: scan([w(1, app: "com.example.notes")]), options: .init(allowAdoption: false))
        #expect(s2.records[0].minimizedByFreeDesk == nil)
        _ = WindowRegistry.reconcile(&s2, scan: scan([w(1, app: "com.example.notes", min: true)]), options: .init())
        #expect(s2.records[0].minimizedByFreeDesk == false)
        plan = SwitchPlanner.plan(state: s2, from: "work", to: "personal",
                                  observed: [w(1, app: "com.example.notes", min: true)], displays: frames, layouts: SavedLayouts())
        #expect(plan.restore.isEmpty, "its app minimized it: left minimized")
        _ = SwitchPlanner.begin(&s2, to: "personal", now: t0)
        #expect(s2.records[0].goal == nil, "no goal, so no retry either")
    }

    @Test("A window that first appears minimized is not un-minimized by a switch")
    func windowFirstSeenMinimized() {
        var s = WorkspaceState(active: "personal")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1)]), options: .init(firstScan: true))
        _ = SwitchPlanner.begin(&s, to: "work", now: t0)
        SwitchPlanner.finish(&s)
        // A new window of Work that its app opened minimized.
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, min: true), w(2, min: true)]), options: .init())
        #expect(s.record(windowId: 2, pid: 100)?.minimizedByFreeDesk == false)
        _ = SwitchPlanner.begin(&s, to: "personal", now: t0)
        _ = SwitchPlanner.begin(&s, to: "work", now: t0)
        #expect(s.record(windowId: 2, pid: 100)?.goal == nil)
    }

    @Test("A restore that succeeded and that the app undid at once is not retried")
    func restoreUndoneByTheAppIsNotRetried() {
        var s = WorkspaceState(active: "personal")
        s.records = [record(1, workspace: "work")]
        s.records[0].minimizedByFreeDesk = true
        let key = WindowKey(pid: 100, windowId: 1)
        _ = SwitchPlanner.begin(&s, to: "work", now: t0)
        #expect(s.records[0].goal == .visible)
        // The un-minimize call succeeded; the app minimized the window again
        // before the next scan.
        WindowRegistry.markRestored(&s, [key])
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, min: true)]), options: .init())
        #expect(r.retryRestore.isEmpty)
        #expect(s.records[0].goal == nil)
        #expect(s.records[0].minimized, "left minimized from now on")
    }

    @Test("Windows of removed workspaces that their app minimized are not restored")
    func reassignRemovedSkipsAppMinimized() {
        var s = WorkspaceState(active: "work")
        var a = record(1, workspace: "old")
        a.minimizedByFreeDesk = true
        var b = record(2, workspace: "old")
        b.minimizedByFreeDesk = false
        s.records = [a, b]
        let restore = WindowRegistry.reassignRemoved(&s, valid: ["work"], fallback: "work")
        #expect(restore.map(\.windowId) == [1])
    }

    @Test("Records from before the field: a window of another workspace counts as minimized by FreeDesk, once, when the file is read")
    func olderRecordsWhenRead() throws {
        var s = WorkspaceState(active: "work")
        s.records = [record(1, workspace: "personal"), record(2, workspace: "work"), record(3, workspace: "work", minimized: true)]
        // A file written before the field: no `ownershipRecorded` key.
        s.ownershipRecorded = nil
        var back = try WorkspaceStateStore.decode(WorkspaceStateStore.encode(s))
        #expect(back.records.map(\.minimizedByFreeDesk) == [true, nil, false])
        #expect(back.ownershipRecorded == true)
        // A scan later: the Work window minimized meanwhile was not FreeDesk's.
        _ = WindowRegistry.reconcile(&back, scan: scan([w(1, min: true), w(2, min: true), w(3, min: true)]), options: .init())
        #expect(back.records.map(\.minimizedByFreeDesk) == [true, false, false])
        // A current file is not migrated again.
        let again = try WorkspaceStateStore.decode(WorkspaceStateStore.encode(back))
        #expect(again.records.map(\.minimizedByFreeDesk) == [true, false, false])
    }

    @Test("After a macOS Dock restart, windows of the active workspace that were minimized are minimized again")
    func dockRestartUnminimizedActiveWindow() {
        var s = WorkspaceState(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes", min: true)]), options: .init(firstScan: true))
        let key = WindowKey(pid: 100, windowId: 1)
        let r = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes")]),
                                         options: .init(dockRestarted: true, minimizedBeforeDockRestart: [key]))
        #expect(r.reminimize == [key])
        #expect(s.records[0].minimized, "still minimized in its record")
        #expect(s.records[0].minimizedByFreeDesk == false, "still minimized by its app")
        // Outside the restart period it is the operator's un-minimize.
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes")]),
                                     options: .init(minimizedBeforeDockRestart: [key]))
        #expect(!s.records[0].minimized)
    }

    @Test("After a FreeDesk restart, windows that the records show minimized and that are on screen are minimized again")
    func freeDeskRestart() throws {
        var s = WorkspaceState(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes"), w(2, app: "com.example.notes"),
                                                     w(3, app: "com.example.notes")]), options: .init(firstScan: true))
        // Window 1: the operator minimizes it. Window 2: moved to Personal
        // (FreeDesk minimizes it). Window 3 stays on screen.
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes", min: true), w(2, app: "com.example.notes"),
                                                     w(3, app: "com.example.notes")]), options: .init())
        _ = WindowRegistry.move(&s, windowId: 2, pid: 100, to: "personal")
        _ = WindowRegistry.reconcile(&s, scan: scan([w(1, app: "com.example.notes", min: true), w(2, app: "com.example.notes", min: true),
                                                     w(3, app: "com.example.notes")]), options: .init())
        // windows.json at the stop.
        var after = try WorkspaceStateStore.decode(WorkspaceStateStore.encode(s))
        let before = WindowRegistry.minimizedAtLastScan(after)
        #expect(before == [WindowKey(pid: 100, windowId: 1), WindowKey(pid: 100, windowId: 2)])
        // The Dock restart of the stop un-minimized both.
        let r = WindowRegistry.reconcile(&after, scan: scan([w(1, app: "com.example.notes"), w(2, app: "com.example.notes"),
                                                             w(3, app: "com.example.notes")]),
                                         options: .init(startup: .restart, dockRestarted: true, minimizedBeforeDockRestart: before))
        #expect(Set(r.reminimize) == before)
        #expect(after.record(windowId: 1, pid: 100)?.minimized == true)
        #expect(after.record(windowId: 2, pid: 100)?.minimizedByFreeDesk == true, "FreeDesk's: restored at a switch to Personal")
        #expect(r.adopted.isEmpty)
    }

    @Test("A window on no display is not moved to a saved-layout entry")
    func offScreenWindowIsNotPlaced() {
        var s = WorkspaceState(active: "work")
        _ = WindowRegistry.reconcile(&s, scan: scan([]), options: .init(firstScan: true))
        let layouts = SavedLayouts(workspaces: [WorkspaceLayout(workspace: "work", savedAt: "", windows: [
            SavedWindow(app: "com.example.chat", display: display, frame: .init(x: 10, y: 30, width: 400, height: 300)),
        ])])
        let hidden = w(1, frame: CGRect(x: -20000, y: -20000, width: 400, height: 300), display: .some(nil))
        var r = WindowRegistry.reconcile(&s, scan: scan([hidden]), options: .init(layouts: layouts))
        #expect(r.placements.first?.frame == nil)
        #expect(s.records[0].display == nil)
        // A switch back to it does not use the saved layout either.
        s.records[0].workspace = "personal"
        s.records[0].minimizedByFreeDesk = true
        let plan = SwitchPlanner.plan(state: s, from: "work", to: "personal",
                                      observed: [w(1, min: true, frame: hidden.frame, display: .some(nil))],
                                      displays: frames, layouts: SavedLayouts(workspaces: [
                                          WorkspaceLayout(workspace: "personal", savedAt: "", windows: layouts.workspaces[0].windows)]))
        #expect(plan.restore.first?.frame == nil)
        // A window on a display still gets its entry.
        r = WindowRegistry.reconcile(&s, scan: scan([hidden, w(2)]), options: .init(layouts: layouts))
        #expect(r.placements.first { $0.windowId == 2 }?.frame == CGRect(x: 10, y: 30, width: 400, height: 300))
    }

    // MARK: Configuration

    @Test("windowRules round-trips; a file without rules is written without the key")
    func configRoundTrip() throws {
        let c = try #require(load(try exampleText()).document)
        #expect(c.windowRules == [
            WindowRule(id: "chat-calls", app: .bundle("com.example.chat"), titleContains: "Call", workspace: "personal"),
            WindowRule(id: "research-windows", app: .instance("research"), workspace: "work"),
        ])
        let again = try #require(load(JSONPrinter.print(c.json())).document)
        #expect(again.windowRules == c.windowRules)
        var none = c
        none.windowRules = []
        #expect(none.json()["windowRules"] == nil)
    }

    @Test("windowRules problems are reported with their paths")
    func configProblems() throws {
        func rules(_ list: [JSONValue]) throws -> [ConfigIssue] {
            try issues { $0["windowRules"] = .array(list) }
        }
        func rule(_ members: [(String, JSONValue)]) -> JSONValue { .object(JSONObject(members)) }
        var found = try rules([rule([("id", .string("a")), ("app", .string("com.example.chat")), ("workspace", .string("garden"))])])
        #expect(found.map(\.path.description) == ["windowRules[0].workspace"])
        #expect(found.first?.message.contains("garden") == true)
        found = try rules([rule([("id", .string("a")), ("instance", .string("missing")), ("workspace", .string("work"))])])
        #expect(found.map(\.path.description) == ["windowRules[0].instance"])
        found = try rules([rule([("id", .string("a")), ("app", .string("x")), ("instance", .string("research")),
                                 ("workspace", .string("work"))])])
        #expect(found.map(\.message) == ["set either \"app\" or \"instance\", not both"])
        found = try rules([rule([("id", .string("a")), ("workspace", .string("work"))])])
        #expect(found.first?.message.hasPrefix("needs \"app\"") == true)
        found = try rules([rule([("id", .string("a")), ("app", .string("com.example.chat")), ("titleContains", .string(" ")),
                                 ("workspace", .string("work"))])])
        #expect(found.map(\.path.description) == ["windowRules[0].titleContains"])
        found = try rules([
            rule([("id", .string("a")), ("app", .string("com.example.chat")), ("workspace", .string("work"))]),
            rule([("id", .string("a")), ("app", .string("com.example.mail")), ("workspace", .string("work"))]),
        ])
        #expect(found.map(\.path.description) == ["windowRules[1].id"])
        found = try rules([rule([("id", .string("Bad Id")), ("app", .string("com example")), ("workspace", .string("work"))])])
        #expect(Set(found.map(\.path.description)) == ["windowRules[0].id", "windowRules[0].app"])
    }

    @Test("An unknown key in a rule is kept with the rule when the rules change order")
    func unknownKeyInRule() throws {
        var (value, _) = try JSONParser.parse(try exampleText())
        value["windowRules"] = .array([
            .object(JSONObject([("id", .string("a")), ("app", .string("com.example.chat")), ("workspace", .string("work")),
                                ("snooze", .bool(true))])),
            .object(JSONObject([("id", .string("b")), ("app", .string("com.example.mail")), ("workspace", .string("work"))])),
        ])
        let result = load(JSONPrinter.print(value))
        var c = try #require(result.document)
        #expect(c.unknownKeys.entries.count == 1)
        c.windowRules.reverse()
        let written = c.json()
        guard case .array(let items)? = written["windowRules"] else { Issue.record("no windowRules"); return }
        #expect(items[1]["id"] == .string("a"))
        #expect(items[1]["snooze"] == .bool(true))
        #expect(items[0]["snooze"] == nil)
    }
}
