import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

// Synthetic data only: example bundle ids, example paths.

private let chromePath = "/Applications/Example Browser.app"
private let browserId = "com.example.browser"
private let profileArg = "--user-data-dir=/var/example/ResearchBoard/browser-profile"

private func proc(_ pid: Int32, _ bundleId: String?, _ name: String, path: String? = nil,
                  at time: Double? = nil, args: [String]? = []) -> RunningProcess {
    RunningProcess(pid: pid, bundleId: bundleId, name: name, bundlePath: path, launchTime: time, arguments: args)
}

private let researchRule = InstanceRule(id: "research", label: "Research", bundleId: browserId,
                                        argumentContains: "ResearchBoard/browser-profile")

private func settings(hide: [HideRule] = [HideRule(kind: .bundleId, value: "com.example.browser.for.testing"),
                                          HideRule(kind: .namePattern, value: "Chromium")],
                      instances: [InstanceRule] = [researchRule],
                      appWidgets: [AppWidget] = []) -> DockSettings {
    DockSettings(hideApps: hide, instances: instances, appWidgets: appWidgets)
}

@Suite("Dock model")
struct DockModelTests {
    @Test("Pinned apps come first in configuration order, then running apps in start order")
    func pinnedThenRunning() {
        let ws = Workspace(id: "work", name: "Work", shortcut: "cmd+opt+1",
                           apps: ["com.example.mail", "com.apple.finder", "com.example.notes"])
        let processes = [
            proc(30, "com.example.player", "Player", at: 300),
            proc(10, "com.apple.finder", "Finder", at: 100),
            proc(20, "com.example.chat", "Chat", at: 200),
            proc(11, "com.example.mail", "Mail", at: 150),
        ]
        let c = DockModel.build(workspace: ws, settings: settings(), processes: processes)
        #expect(c.apps.map(\.id) == ["app:com.example.mail", "app:com.apple.finder", "app:com.example.notes",
                                     "app:com.example.chat", "app:com.example.player"])
        #expect(c.apps.map(\.isPinned) == [true, true, true, false, false])
        #expect(c.apps.map(\.isRunning) == [true, true, false, true, true])
    }

    @Test("An app that quits leaves the Dock unless it is pinned")
    func quitAppsLeave() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["com.example.mail"])
        let running = [proc(1, "com.example.mail", "Mail", at: 1), proc(2, "com.example.chat", "Chat", at: 2)]
        let before = DockModel.build(workspace: ws, settings: settings(), processes: running)
        #expect(before.apps.map(\.id) == ["app:com.example.mail", "app:com.example.chat"])
        let after = DockModel.build(workspace: ws, settings: settings(), processes: [])
        #expect(after.apps.map(\.id) == ["app:com.example.mail"])
        #expect(after.apps[0].isRunning == false)
    }

    @Test("Four browser processes (instance, plain, two test browsers) give exactly two icons")
    func fourBrowsersTwoIcons() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: [browserId, "instance:research"])
        let processes = [
            proc(100, browserId, "Example Browser", path: chromePath, at: 10, args: []),
            proc(200, browserId, "Example Browser", path: chromePath, at: 20, args: [profileArg, "--no-first-run"]),
            proc(300, "com.example.browser.for.testing", "Example Browser for Testing", at: 30, args: ["--headless"]),
            proc(400, "org.example.Chromium", "Chromium", at: 40, args: ["--remote-debugging-pipe"]),
        ]
        let c = DockModel.build(workspace: ws, settings: settings(), processes: processes)
        #expect(c.apps.map(\.id) == ["app:\(browserId)", "instance:research"])
        #expect(c.apps[0].pids == [100])
        #expect(c.apps[1].pids == [200])
        #expect(c.apps[1].label == "Research")
    }

    @Test("A running instance that is not pinned appears after the pinned apps")
    func unpinnedInstance() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: [browserId])
        let processes = [proc(2, browserId, "Example Browser", at: 2, args: [profileArg]),
                         proc(1, browserId, "Example Browser", at: 1)]
        let c = DockModel.build(workspace: ws, settings: settings(), processes: processes)
        #expect(c.apps.map(\.id) == ["app:\(browserId)", "instance:research"])
        #expect(c.apps.map(\.isPinned) == [true, false])
    }

    @Test("A pinned instance that does not run shows with its rule's label and no process")
    func pinnedInstanceNotRunning() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["instance:research"])
        let c = DockModel.build(workspace: ws, settings: settings(), processes: [])
        #expect(c.apps.count == 1)
        #expect(c.apps[0].label == "Research")
        #expect(c.apps[0].isRunning == false)
        #expect(c.apps[0].bundleId == browserId)
    }

    @Test("A pinned instance without a rule is left out")
    func pinnedInstanceWithoutRule() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["instance:gone", "com.apple.finder"])
        let c = DockModel.build(workspace: ws, settings: settings(), processes: [])
        #expect(c.apps.map(\.id) == ["app:com.apple.finder"])
    }

    @Test("Hide rules remove running and pinned apps; name patterns ignore case")
    func hideRules() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["com.example.hidden"])
        let s = settings(hide: [HideRule(kind: .bundleId, value: "COM.EXAMPLE.HIDDEN"),
                                HideRule(kind: .namePattern, value: "helper")])
        let processes = [proc(1, "com.example.hidden", "Hidden", at: 1),
                         proc(2, "com.example.tool", "Update Helper", at: 2),
                         proc(3, "com.example.kept", "Kept", at: 3)]
        let c = DockModel.build(workspace: ws, settings: s, processes: processes)
        #expect(c.apps.map(\.id) == ["app:com.example.kept"])
    }

    @Test("An empty hide rule hides nothing")
    func emptyHideRule() {
        #expect(!HideRuleMatcher.hides(bundleId: "a.b", name: "A", rules: [HideRule(kind: .namePattern, value: " ")]))
    }

    @Test("FreeDesk's own process and duplicate pins are not shown twice")
    func ownProcessAndDuplicates() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["com.apple.finder", "com.apple.Finder"])
        let processes = [proc(1, "com.apple.finder", "Finder", at: 1), proc(99, "com.example.freedesk", "FreeDesk", at: 2)]
        let c = DockModel.build(workspace: ws, settings: settings(), processes: processes, ownPid: 99)
        #expect(c.apps.map(\.id) == ["app:com.apple.finder"])
    }

    @Test("The order of running apps stays the same when the process list order changes")
    func stableOrder() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1")
        let a = [proc(5, "a.one", "One", at: 50), proc(6, "a.two", "Two", at: 10), proc(7, "a.three", "Three")]
        let first = DockModel.build(workspace: ws, settings: settings(), processes: a).apps.map(\.id)
        let second = DockModel.build(workspace: ws, settings: settings(), processes: a.reversed()).apps.map(\.id)
        #expect(first == second)
        #expect(first == ["app:a.three", "app:a.two", "app:a.one"])
    }

    @Test("Folders, links and widget slots come from the workspace")
    func foldersLinksWidgets() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", widgets: ["calendar", "clocks"],
                           folders: [FolderEntry(path: "~/Documents/Example", label: "Example")],
                           links: [LinkEntry(url: "https://example.com", label: "Example")])
        let c = DockModel.build(workspace: ws, settings: settings(), processes: [])
        // Ids carry the position in the workspace's items list.
        #expect(c.folders.map(\.id) == ["folder:0:~/Documents/Example"])
        #expect(c.links.map(\.id) == ["link:1:https://example.com"])
        #expect(c.widgets == ["calendar", "clocks"])
        // One row without separators, in list order.
        #expect(c.items.map(\.id) == ["folder:0:~/Documents/Example", "link:1:https://example.com", "widget:calendar", "widget:clocks"])
    }

    @Test("An app widget is attached to the app's entry")
    func appWidget() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["com.example.player"])
        let s = settings(appWidgets: [AppWidget(bundleId: "com.example.player", widget: "spotify")])
        let c = DockModel.build(workspace: ws, settings: s, processes: [])
        #expect(c.apps[0].widget == "spotify")
    }
}

@Suite("Instance matching and process arguments")
struct InstanceMatchingTests {
    @Test("A rule matches by bundle id and argument text",
          arguments: [
            ([profileArg], browserId, true),
            (["--profile-directory=Default"], browserId, false),
            ([profileArg], "com.example.other", false),
            ([String](), browserId, false),
          ])
    func matching(args: [String], bundleId: String, expected: Bool) {
        let p = proc(1, bundleId, "B", args: args)
        #expect((InstanceMatcher.match(p, rules: [researchRule]) != nil) == expected)
    }

    @Test("A process whose arguments cannot be read matches no rule")
    func unreadableArguments() {
        #expect(InstanceMatcher.match(proc(1, browserId, "B", args: nil), rules: [researchRule]) == nil)
    }

    @Test("A KERN_PROCARGS2 buffer is parsed into the arguments after argv[0]")
    func parseProcArgs() {
        var bytes: [UInt8] = [3, 0, 0, 0]
        bytes += Array("/Applications/Example.app/Contents/MacOS/Example".utf8) + [0, 0, 0, 0]
        bytes += Array("/Applications/Example.app/Contents/MacOS/Example".utf8) + [0]
        bytes += Array(profileArg.utf8) + [0]
        bytes += Array("--no-first-run".utf8) + [0]
        bytes += Array("HOME=/var/empty".utf8) + [0]
        #expect(ProcessArguments.parse(bytes) == [profileArg, "--no-first-run"])
    }

    @Test("A truncated buffer is rejected")
    func parseTruncated() {
        var bytes: [UInt8] = [3, 0, 0, 0]
        bytes += Array("/bin/x".utf8) + [0] + Array("x".utf8) + [0]
        #expect(ProcessArguments.parse(bytes) == nil)
        #expect(ProcessArguments.parse([1, 0]) == nil)
    }

    @Test("The arguments of this test process can be read")
    func readOwnArguments() {
        let args = ProcessArguments.read(pid: getpid())
        #expect(args != nil)
    }
}

@Suite("macOS Dock badges")
struct BadgeTests {
    private let mailPath = "/System/Applications/Mail.app"

    @Test("Badges are matched by bundle path; each process of one path gets its own item in start order")
    func badgesPerInstance() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["com.example.mail", browserId])
        let processes = [
            proc(10, "com.example.mail", "Mail", path: mailPath, at: 1),
            proc(20, browserId, "Example Browser", path: chromePath, at: 2),
            proc(30, browserId, "Example Browser", path: chromePath + "/", at: 3, args: [profileArg]),
        ]
        let content = DockModel.build(workspace: ws, settings: settings(), processes: processes)
        let items = [
            MacDockItem(title: "Mail", bundlePath: mailPath, statusLabel: "7", isRunning: true),
            MacDockItem(title: "Example Browser", bundlePath: chromePath, statusLabel: nil, isRunning: true),
            MacDockItem(title: "Downloads", bundlePath: nil, statusLabel: nil, isRunning: false),
            MacDockItem(title: "Example Browser", bundlePath: chromePath, statusLabel: "2", isRunning: true),
        ]
        let badges = MacDockItemMatcher.badges(items: items, processes: processes, content: content)
        #expect(badges == ["app:com.example.mail": "7", "instance:research": "2"])
    }

    @Test("When item and process counts differ, no item of that path is paired")
    func countMismatch() {
        let processes = [proc(20, browserId, "B", path: chromePath, at: 2), proc(30, browserId, "B", path: chromePath, at: 3),
                         proc(40, "com.example.mail", "Mail", path: mailPath, at: 1)]
        let items = [MacDockItem(title: "B", bundlePath: chromePath, statusLabel: "1", isRunning: true),
                     MacDockItem(title: "Mail", bundlePath: mailPath, statusLabel: "2", isRunning: true)]
        #expect(MacDockItemMatcher.pair(items: items, processes: processes) == [1: 40])
        #expect(MacDockItemMatcher.itemIndex(for: 20, items: items, processes: processes) == nil)
    }

    @Test("Items of apps that do not run and empty labels give no badge")
    func noBadge() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["com.example.mail"])
        let processes = [proc(10, "com.example.mail", "Mail", path: mailPath, at: 1)]
        let content = DockModel.build(workspace: ws, settings: settings(), processes: processes)
        let items = [MacDockItem(title: "Mail", bundlePath: mailPath, statusLabel: " ", isRunning: true)]
        #expect(MacDockItemMatcher.badges(items: items, processes: processes, content: content).isEmpty)
    }
}

@Suite("Dock menu and configuration edits")
struct DockMenuTests {
    private func entry(_ kind: DockAppKind, running: Bool, pinned: Bool, bundleId: String?) -> DockAppEntry {
        DockAppEntry(id: "x", kind: kind, label: "X", bundleId: bundleId, bundlePath: "/Applications/X.app",
                     iconPath: nil, pids: running ? [1] : [], isPinned: pinned, widget: nil)
    }

    @Test("A running app has Quit; Option turns it into Force Quit")
    func quitAndForceQuit() {
        let e = entry(.app(bundleId: "com.example.x"), running: true, pinned: true, bundleId: "com.example.x")
        let normal = DockMenuModel.items(for: e, workspaceName: "Work", option: false)
        #expect(normal == [.newWindow, .showInFinder, .separator, .keepInDock(workspace: "Work", pinned: true),
                           .alwaysHide, .separator, .quit])
        let option = DockMenuModel.items(for: e, workspaceName: "Work", option: true)
        #expect(option.last == .forceQuit)
        #expect(!option.contains(.quit))
    }

    @Test("Finder has no Quit and no hide; Option shows Relaunch")
    func finder() {
        let e = entry(.app(bundleId: "com.apple.finder"), running: true, pinned: true, bundleId: "com.apple.finder")
        let normal = DockMenuModel.items(for: e, workspaceName: "Work", option: false)
        #expect(!normal.contains(.quit) && !normal.contains(.alwaysHide) && !normal.contains(.relaunch))
        #expect(DockMenuModel.items(for: e, workspaceName: "Work", option: true).last == .relaunch)
    }

    @Test("An app that does not run offers Open and no Quit; an instance is not offered a hide rule")
    func notRunningAndInstance() {
        let stopped = entry(.app(bundleId: "com.example.x"), running: false, pinned: true, bundleId: "com.example.x")
        let items = DockMenuModel.items(for: stopped, workspaceName: "W", option: true)
        #expect(items.first == .open)
        #expect(!items.contains(.forceQuit))
        let instance = entry(.instance(researchRule), running: true, pinned: false, bundleId: browserId)
        #expect(!DockMenuModel.items(for: instance, workspaceName: "W", option: false).contains(.alwaysHide))
    }

    @Test("Keep in Dock pins and unpins in the named workspace")
    func pinUnpin() {
        var config = FreeDeskConfig.defaults
        config.dock.instances = [researchRule]
        let app = entry(.app(bundleId: "com.example.x"), running: true, pinned: false, bundleId: "com.example.x")
        config = DockConfigEdits.setPinned(true, entry: app, workspaceId: "work", in: config)
        #expect(config.workspaces[0].appValues == ["com.apple.finder", "com.example.x"])
        #expect(config.workspaces[1].appValues == ["com.apple.finder"])
        config = DockConfigEdits.setPinned(true, entry: app, workspaceId: "work", in: config)
        #expect(config.workspaces[0].appValues.count == 2)
        let instance = entry(.instance(researchRule), running: true, pinned: false, bundleId: browserId)
        config = DockConfigEdits.setPinned(true, entry: instance, workspaceId: "work", in: config)
        #expect(config.workspaces[0].appValues.last == "instance:research")
        config = DockConfigEdits.setPinned(false, entry: app, workspaceId: "work", in: config)
        #expect(config.workspaces[0].appValues == ["com.apple.finder", "instance:research"])
        #expect(ConfigValidator.validate(config).isEmpty)
    }

    @Test("Always hide adds one bundle id rule and unpins the app everywhere")
    func alwaysHide() {
        var config = FreeDeskConfig.defaults
        config.workspaces[0].items.append(.app(.bundle("com.example.x")))
        config.workspaces[1].items.append(.app(.bundle("com.example.x")))
        config = DockConfigEdits.alwaysHide(bundleId: "com.example.x", in: config)
        config = DockConfigEdits.alwaysHide(bundleId: "com.example.x", in: config)
        #expect(config.dock.hideApps.filter { $0.value == "com.example.x" }.count == 1)
        #expect(!config.workspaces.contains { $0.appValues.contains("com.example.x") })
        #expect(ConfigValidator.validate(config).isEmpty)
    }
}

@Suite("Dock layout, scrolling and displays")
struct DockLayoutTests {
    @Test("Positions: border 1, padding 10, gap 5, separator with 2 on each side")
    func positions() {
        let slots = DockLayout.slots(groups: [[("a", 46), ("b", 46)], [], [("w", 150)]])
        #expect(slots == [.item(id: "a", width: 46), .item(id: "b", width: 46), .separator, .item(id: "w", width: 150)])
        let (xs, width) = DockLayout.positions(slots)
        #expect(xs == [11, 62, 115, 123])
        #expect(abs(width - 284) < 0.001, "width \(width)")
    }

    @Test("The window is centered and never wider than the display minus the margins")
    func windowFrame() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let narrow = DockLayout.windowFrame(contentWidth: 400, screen: screen)
        #expect(narrow == CGRect(x: 556, y: 0, width: 400, height: 82))
        let wide = DockLayout.windowFrame(contentWidth: 1574, screen: screen)
        #expect(wide.width == 1496)
        #expect(wide.minX == 8)
        let offset = DockLayout.windowFrame(contentWidth: 400, screen: CGRect(x: -1920, y: 100, width: 1920, height: 1080))
        #expect(offset.minX == -1920 + 760 && offset.minY == 100)
    }

    @Test("Scrolling: the larger delta decides, the offset stays inside the content")
    func scrollOffset() {
        // Two-finger swipe to the left (negative x) moves toward the right end.
        #expect(DockScroll.offset(current: 0, contentWidth: 1574, viewWidth: 1496, deltaX: -30, deltaY: 2, precise: true) == 30)
        // Vertical wheel, one line down (negative y) scrolls toward the right end.
        #expect(DockScroll.offset(current: 0, contentWidth: 1574, viewWidth: 1496, deltaX: 0, deltaY: -1, precise: false) == 12)
        #expect(DockScroll.offset(current: 70, contentWidth: 1574, viewWidth: 1496, deltaX: -50, deltaY: 0, precise: true) == 78)
        #expect(DockScroll.offset(current: 10, contentWidth: 1574, viewWidth: 1496, deltaX: 40, deltaY: 0, precise: true) == 0)
        // Content that fits does not scroll.
        #expect(DockScroll.offset(current: 0, contentWidth: 800, viewWidth: 1496, deltaX: -40, deltaY: 0, precise: true) == 0)
    }

    @Test("The fade shows on the edge where items are hidden")
    func fades() {
        #expect(DockScroll.fadedEdges(offset: 0, contentWidth: 1574, viewWidth: 1496) == (false, true))
        #expect(DockScroll.fadedEdges(offset: 78, contentWidth: 1574, viewWidth: 1496) == (true, false))
        #expect(DockScroll.fadedEdges(offset: 40, contentWidth: 1574, viewWidth: 1496) == (true, true))
        #expect(DockScroll.fadedEdges(offset: 0, contentWidth: 900, viewWidth: 900) == (false, false))
    }

    @Test("Without movement the rest offset is the nearest row end or position before an item")
    func restingOffsetNearest() {
        // Items start at 8, 59, 110, ...; the rest positions are 0 (the
        // first item's position is the row start), 52, 103, ... and the end.
        let xs: [CGFloat] = (0..<30).map { 1 + DockMetrics.horizontalPadding + CGFloat($0) * 51 }
        func rest(_ x: CGFloat, width: CGFloat = 1574) -> CGFloat {
            DockScroll.restingOffset(current: x, previous: x, itemMinXs: xs, contentWidth: width, viewWidth: 1496)
        }
        #expect(rest(0) == 0)
        #expect(rest(30) == 52)
        #expect(rest(20) == 0)
        #expect(rest(75) == 78)
        #expect(rest(500) == 78)
        // A row that fits rests at 0.
        #expect(rest(12, width: 900) == 0)
    }

    @Test("After a scroll the rest offset is the next position in the direction of travel")
    func restingOffsetDirection() {
        let xs: [CGFloat] = (0..<30).map { 1 + DockMetrics.horizontalPadding + CGFloat($0) * 51 }
        func rest(_ x: CGFloat, from previous: CGFloat) -> CGFloat {
            DockScroll.restingOffset(current: x, previous: previous, itemMinXs: xs, contentWidth: 1574, viewWidth: 1496)
        }
        // Toward the end: never back toward the start.
        #expect(rest(12, from: 0) == 52)
        #expect(rest(2, from: 0) == 52)
        #expect(rest(64, from: 52) == 78)
        // Toward the start: never back toward the end.
        #expect(rest(66, from: 78) == 52)
        #expect(rest(50, from: 52) == 0)
        // A step that ends on a rest position stays there.
        #expect(rest(52, from: 0) == 52)
    }

    /// Scrolls with repeated single wheel steps (one line, 12 points), each
    /// followed by a rest, and returns the rest offsets.
    private func wheelSteps(itemMinXs: [CGFloat], contentWidth: CGFloat, viewWidth: CGFloat,
                            from start: CGFloat, lines: CGFloat, count: Int) -> [CGFloat] {
        var offset = start
        var rests: [CGFloat] = []
        for _ in 0..<count {
            let moved = DockScroll.offset(current: offset, contentWidth: contentWidth, viewWidth: viewWidth,
                                          deltaX: 0, deltaY: lines, precise: false)
            offset = DockScroll.restingOffset(current: moved, previous: offset, itemMinXs: itemMinXs,
                                              contentWidth: contentWidth, viewWidth: viewWidth)
            rests.append(offset)
        }
        return rests
    }

    @Test("Single wheel steps reach the last item of a row 40 points wider than the Dock, and come back")
    func singleWheelStepsSmallOverflow() {
        // The Work row of 2026-12-04: 40 points of overflow; the first rest
        // position after the start is the row's end.
        let items: [(minX: CGFloat, maxX: CGFloat)] = [(8, 54), (59, 105), (110, 156), (1400, 1460), (1465, 1527)]
        let width: CGFloat = 1534, view: CGFloat = 1494
        let forward = wheelSteps(itemMinXs: items.map(\.minX), contentWidth: width, viewWidth: view, from: 0, lines: -1, count: 1)
        #expect(forward == [40])
        #expect(items.last!.maxX <= 40 + view)
        let back = wheelSteps(itemMinXs: items.map(\.minX), contentWidth: width, viewWidth: view, from: 40, lines: 1, count: 1)
        #expect(back == [0])
        #expect(items.first!.minX >= 0)
    }

    @Test("Single wheel steps pass every rest position of a long row, to both ends")
    func singleWheelStepsLongRow() {
        let xs: [CGFloat] = (0..<40).map { 8 + CGFloat($0) * 51 }
        let items = xs.map { (minX: $0, maxX: $0 + 46) }
        let width: CGFloat = 8 + 40 * 51 + 2, view: CGFloat = 1494
        let maxOffset = width - view
        let forward = wheelSteps(itemMinXs: xs, contentWidth: width, viewWidth: view, from: 0, lines: -1, count: 40)
        #expect(zip(forward, forward.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(forward.last == maxOffset)
        #expect(items.last!.maxX <= maxOffset + view)
        let back = wheelSteps(itemMinXs: xs, contentWidth: width, viewWidth: view, from: maxOffset, lines: 1, count: 40)
        #expect(zip(back, back.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(back.last == 0)
    }

    @Test("One short trackpad swipe toward the end moves on to the next rest position")
    func shortSwipe() {
        let xs: [CGFloat] = [8, 59, 110, 1400, 1465]
        // A 15-point swipe across a 40-point overflow: before, the nearest
        // position (0) took the row back.
        let moved = DockScroll.offset(current: 0, contentWidth: 1534, viewWidth: 1494, deltaX: -15, deltaY: 0, precise: true)
        #expect(DockScroll.restingOffset(current: moved, previous: 0, itemMinXs: xs, contentWidth: 1534, viewWidth: 1494) == 40)
    }

    @Test("At rest no slot is cut and no end is empty: the leftover space goes into the gaps")
    func restLayout() {
        // Five 100-point slots, 5 points apart, from x = padding (10): the
        // row is 540 wide; the view is 300 wide, so the end offset is 240.
        let pad = DockMetrics.horizontalPadding
        let slots: [(minX: CGFloat, width: CGFloat)] = (0..<5).map { (pad + CGFloat($0) * 105, 100) }
        // At the start: slots 0 and 1 fit between 10 and 290; slot 2 would
        // be cut. The 75 points left over widen the one gap.
        let start = DockScroll.restLayout(slots: slots, offset: 0, viewWidth: 300)
        #expect(start.shown == [true, true, false, false, false])
        #expect(start.minXs[0] == pad)
        #expect(start.minXs[1] + 100 == 300 - pad)
        // Hidden slots after the shown ones move with the last shown slot.
        #expect(start.minXs[2] >= 300 - pad)
        // At the end: slots 3 and 4 are shown, the last one ends one
        // padding before the right edge.
        let end = DockScroll.restLayout(slots: slots, offset: 240, viewWidth: 300)
        #expect(end.shown == [false, false, false, true, true])
        #expect(end.minXs[3] == 240 + pad)
        #expect(end.minXs[4] + 100 == 240 + 300 - pad)
        // A row that fits keeps its layout.
        let fits = DockScroll.restLayout(slots: slots, offset: 0, viewWidth: 600)
        #expect(fits.minXs == slots.map(\.minX) && fits.shown.allSatisfy { $0 })
    }

    @Test("Reveal scrolls just enough to show an item past the fade")
    func reveal() {
        #expect(DockScroll.reveal(itemMinX: 1500, itemMaxX: 1546, current: 0, viewWidth: 1496, contentWidth: 1574) == 78)
        #expect(DockScroll.reveal(itemMinX: 100, itemMaxX: 146, current: 0, viewWidth: 1496, contentWidth: 1574) == 0)
        #expect(DockScroll.reveal(itemMinX: 10, itemMaxX: 56, current: 60, viewWidth: 1496, contentWidth: 1574) == 0)
    }

    private let displays = [
        DockDisplay(id: 1, uuidValue: "uuid:AAAA", isBuiltIn: true, isMain: true),
        DockDisplay(id: 2, uuidValue: "uuid:BBBB", isBuiltIn: false, isMain: false),
    ]

    @Test("Display choice: built-in, main, a UUID, every display, and the fallback for a missing UUID")
    func displayChoice() {
        #expect(DockDisplayChooser.choose(settings: DockSettings(display: "built-in"), displays: displays).map(\.id) == [1])
        #expect(DockDisplayChooser.choose(settings: DockSettings(display: "uuid:bbbb"), displays: displays).map(\.id) == [2])
        #expect(DockDisplayChooser.choose(settings: DockSettings(display: "uuid:CCCC"), displays: displays).map(\.id) == [1])
        #expect(DockDisplayChooser.choose(settings: DockSettings(displays: .every), displays: displays).map(\.id) == [1, 2])
        let external = [DockDisplay(id: 2, uuidValue: "uuid:BBBB", isBuiltIn: false, isMain: true)]
        #expect(DockDisplayChooser.choose(settings: DockSettings(display: "built-in"), displays: external).map(\.id) == [2])
        #expect(DockDisplayChooser.choose(settings: DockSettings(), displays: []).isEmpty)
    }
}

@Suite("Keeping windows off the Dock")
struct WindowOverlapTests {
    // Built-in display 1512 × 982, menu bar 37 points; Dock 1496 × 62 at
    // the bottom with 6 points below it (y grows downward).
    private let band = DockBand(dock: CGRect(x: 8, y: 914, width: 1496, height: 62), usableTop: 37, gap: 4)

    // The Dock as installed since 2026-12-04 10:05: 1496 × 82 on the bottom
    // edge of the 982-point display (top y 900), menu bar 33 points, no gap.
    private let flush = DockBand(dock: CGRect(x: 8, y: 900, width: 1496, height: 82), usableTop: 33)

    @Test("With no gap a zoomed window ends exactly at the Dock's top")
    func zoomedNoGap() {
        #expect(flush.gap == 0 && flush.limit == 900)
        let w = CGRect(x: 0, y: 33, width: 1512, height: 949)
        #expect(WindowOverlap.plan(window: w, band: flush) == .resize(to: CGRect(x: 0, y: 33, width: 1512, height: 867)))
        // A window tiled to the bottom half moves up to end at the Dock's top.
        let half = CGRect(x: 0, y: 507, width: 1512, height: 475)
        #expect(WindowOverlap.plan(window: half, band: flush) == .move(to: CGPoint(x: 0, y: 425)))
    }

    @Test("A window that ends a few points above the Dock is made taller to end at its top")
    func endsJustAbove() {
        // Left 9 points above by the earlier 4-point gap and Dock position.
        let old = CGRect(x: 0, y: 33, width: 1512, height: 858)
        #expect(WindowOverlap.plan(window: old, band: flush) == .resize(to: CGRect(x: 0, y: 33, width: 1512, height: 867)))
        // Already at the Dock's top: nothing to do.
        #expect(WindowOverlap.plan(window: CGRect(x: 0, y: 33, width: 1512, height: 867), band: flush) == .none)
        // More than 12 points above, or beside the Dock: not moved.
        #expect(WindowOverlap.plan(window: CGRect(x: 0, y: 33, width: 800, height: 850), band: flush) == .none)
        let narrow = DockBand(dock: CGRect(x: 556, y: 900, width: 400, height: 82), usableTop: 33)
        #expect(WindowOverlap.plan(window: CGRect(x: 0, y: 33, width: 500, height: 860), band: narrow) == .none)
    }

    @Test("A window above the Dock is left alone")
    func above() {
        #expect(WindowOverlap.plan(window: CGRect(x: 0, y: 37, width: 800, height: 600), band: band) == .none)
        #expect(WindowOverlap.plan(window: CGRect(x: 0, y: 37, width: 800, height: 873), band: band) == .none)
    }

    @Test("A window beside a narrow Dock is left alone")
    func beside() {
        let narrow = DockBand(dock: CGRect(x: 556, y: 914, width: 400, height: 62), usableTop: 37)
        #expect(WindowOverlap.plan(window: CGRect(x: 0, y: 500, width: 500, height: 482), band: narrow) == .none)
    }

    @Test("A window that fits above the Dock is moved up and keeps its size")
    func moved() {
        let w = CGRect(x: 100, y: 600, width: 800, height: 400)
        #expect(WindowOverlap.plan(window: w, band: band) == .move(to: CGPoint(x: 100, y: 510)))
    }

    @Test("A zoomed window taller than the free area is resized to end above the Dock")
    func zoomed() {
        let w = CGRect(x: 0, y: 37, width: 1512, height: 945)
        #expect(WindowOverlap.plan(window: w, band: band) == .resize(to: CGRect(x: 0, y: 37, width: 1512, height: 873)))
    }

    @Test("A window that refuses the size is moved up as far as it fits, then left alone")
    func refusedSize() {
        var tracker = OverlapTracker()
        let id: UInt64 = 7
        // Fixed size 900 high, placed at y 300: does not fit above the Dock (873 free).
        let start = CGRect(x: 0, y: 300, width: 700, height: 900)
        #expect(tracker.correction(for: id, frame: start, band: band)
                == .resize(to: CGRect(x: 0, y: 37, width: 700, height: 873)))
        // The app keeps its height and only takes the new origin.
        let afterResize = CGRect(x: 0, y: 37, width: 700, height: 900)
        tracker.observedResult(for: id, frame: afterResize)
        // Already at the top: nothing more can be done.
        #expect(tracker.correction(for: id, frame: afterResize, band: band) == .none)
        // The notification for the same frame arrives again: still nothing.
        #expect(tracker.correction(for: id, frame: afterResize, band: band) == .none)
        #expect(tracker.attempts(for: id) <= OverlapTracker.maxAttempts)
    }

    @Test("A refused resize that left the window low is followed by one move up")
    func refusedThenMoved() {
        var tracker = OverlapTracker()
        let id: UInt64 = 8
        let start = CGRect(x: 0, y: 500, width: 700, height: 900)
        _ = tracker.correction(for: id, frame: start, band: band)
        // The app ignored both size and origin.
        tracker.observedResult(for: id, frame: start)
        #expect(tracker.correction(for: id, frame: start, band: band) == .move(to: CGPoint(x: 0, y: 37)))
        let moved = CGRect(x: 0, y: 37, width: 700, height: 900)
        tracker.observedResult(for: id, frame: moved)
        #expect(tracker.correction(for: id, frame: moved, band: band) == .none)
        #expect(tracker.correction(for: id, frame: start, band: band) == .none)
    }

    @Test("FreeDesk's own change does not cause another correction; a new frame from the user does")
    func noLoop() {
        var tracker = OverlapTracker()
        let id: UInt64 = 9
        let zoomed = CGRect(x: 0, y: 37, width: 1512, height: 945)
        let fixed = CGRect(x: 0, y: 37, width: 1512, height: 873)
        #expect(tracker.correction(for: id, frame: zoomed, band: band) == .resize(to: fixed))
        tracker.observedResult(for: id, frame: fixed)
        #expect(tracker.correction(for: id, frame: fixed, band: band) == .none)
        // The user drags it down later.
        let dragged = CGRect(x: 0, y: 200, width: 1512, height: 873)
        #expect(tracker.correction(for: id, frame: dragged, band: band) == .move(to: CGPoint(x: 0, y: 37)))
    }
}

@Suite("Full-screen detection")
struct FullScreenDetectorTests {
    private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test("A window with AXFullScreen on the display hides the Dock there")
    func axFullScreen() {
        let windows = [ScreenWindow(pid: 5, layer: 0, bounds: CGRect(x: 0, y: 121, width: 1512, height: 861), axFullScreen: true)]
        #expect(FullScreenDetector.isFullScreen(display: display, menuBarHeight: 33, windows: windows))
        let other = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        #expect(!FullScreenDetector.isFullScreen(display: other, menuBarHeight: 25, windows: windows))
    }

    @Test("Normal and zoomed windows with a known AXFullScreen of false do not")
    func notFullScreen() {
        let windows = [ScreenWindow(pid: 5, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1512, height: 949), axFullScreen: false),
                       ScreenWindow(pid: 6, layer: 25, bounds: display, axFullScreen: nil)]
        #expect(!FullScreenDetector.isFullScreen(display: display, menuBarHeight: 33, windows: windows))
    }

    @Test("Without Accessibility, windows of one process that cover the display below the menu bar count as full screen")
    func boundsFallback() {
        let toolbar = ScreenWindow(pid: 5, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1512, height: 88))
        let page = ScreenWindow(pid: 5, layer: 0, bounds: CGRect(x: 0, y: 121, width: 1512, height: 861))
        #expect(FullScreenDetector.isFullScreen(display: display, menuBarHeight: 33, windows: [toolbar, page]))
        #expect(!FullScreenDetector.isFullScreen(display: display, menuBarHeight: 33, windows: [page]))
    }
}


@Suite("Dock model: names, hide rules and instances")
struct DockModelNameTests {
    private let names: (String) -> String? = { ["com.example.mail": "Mail", "org.example.Chromium": "Chromium"][$0] }

    @Test("A pinned app that does not run shows the installed app's name")
    func installedName() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["com.example.mail", "com.example.gone"])
        let c = DockModel.build(workspace: ws, settings: settings(), processes: [], appName: names)
        #expect(c.apps.map(\.label) == ["Mail", "com.example.gone"])
    }

    @Test("The hover name: a configured label, else the app name; Settings suggests the name without a vendor or product word")
    func shortLabels() {
        #expect(DockLabels.defaultLabel(for: "Google Chrome") == "Chrome")
        #expect(DockLabels.defaultLabel(for: "Docker Desktop") == "Docker")
        #expect(DockLabels.defaultLabel(for: "WhatsApp Web") == "WhatsApp")
        #expect(DockLabels.defaultLabel(for: "Microsoft Teams") == "Teams")
        #expect(DockLabels.defaultLabel(for: "Google") == "Google")
        #expect(DockLabels.defaultLabel(for: "Mail") == "Mail")
        let configured = [AppLabel(bundleId: "com.example.Browser", label: "Web")]
        #expect(DockLabels.label(name: "Example Browser", bundleId: "com.example.browser", configured: configured) == "Web")
        #expect(DockLabels.label(name: "Google Chrome", bundleId: "com.example.other", configured: configured) == "Google Chrome")
        #expect(DockLabels.label(name: "Example Browser", bundleId: "com.example.browser",
                                 configured: [AppLabel(bundleId: "com.example.browser", label: "  ")]) == "Example Browser")

        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["com.example.mail", "org.example.browserweb"])
        var s = settings()
        s.appLabels = [AppLabel(bundleId: "COM.EXAMPLE.MAIL", label: "Inbox")]
        let c = DockModel.build(workspace: ws, settings: s,
                                processes: [proc(1, "org.example.browserweb", "Example Browser Web", at: 1)], appName: names)
        #expect(c.apps.map(\.shortLabel) == ["Inbox", "Example Browser Web"])
        // The full name stays the label of menus and previews.
        #expect(c.apps.map(\.label) == ["Mail", "Example Browser Web"])
    }

    @Test("A name rule hides a pinned app whether it runs or not")
    func pinnedNameRule() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", apps: ["org.example.Chromium"])
        let stopped = DockModel.build(workspace: ws, settings: settings(), processes: [], appName: names)
        #expect(stopped.apps.isEmpty)
        let running = DockModel.build(workspace: ws, settings: settings(),
                                      processes: [proc(1, "org.example.Chromium", "Chromium", at: 1)], appName: names)
        #expect(running.apps.isEmpty)
    }

    @Test("Instance rules come before hide rules: hiding the plain app keeps the instance")
    func instanceBeforeHide() {
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1")
        let s = settings(hide: [HideRule(kind: .bundleId, value: browserId)])
        let processes = [proc(1, browserId, "Example Browser", at: 1), proc(2, browserId, "Example Browser", at: 2, args: [profileArg])]
        let c = DockModel.build(workspace: ws, settings: s, processes: processes)
        #expect(c.apps.map(\.id) == ["instance:research"])
    }

    @Test("Two folders or links with the same target keep separate entries, and removal takes the right one")
    func duplicates() {
        var config = FreeDeskConfig.defaults
        config.workspaces[0].items += [.folder(FolderEntry(path: "~/A", label: "One")), .folder(FolderEntry(path: "~/A", label: "Two"))]
        config.workspaces[0].items += [.link(LinkEntry(url: "https://example.com", label: "One")), .link(LinkEntry(url: "https://example.com", label: "Two"))]
        let c = DockModel.build(workspace: config.workspaces[0], settings: settings(), processes: [])
        #expect(Set(c.folders.map(\.id)).count == 2)
        #expect(Set(c.links.map(\.id)).count == 2)
        let second = c.folders[1]
        let edited = DockConfigEdits.removeFolder(at: second.index, path: "~/A", workspaceId: "work", in: config)
        #expect(edited.workspaces[0].folderEntries.map(\.label) == ["One"])
        let unchanged = DockConfigEdits.removeLink(at: c.links[1].index, url: "https://other.example", workspaceId: "work", in: config)
        #expect(unchanged == config)
    }
}

@Suite("Keeping windows off the Dock: band changes")
struct WindowOverlapBandTests {
    @Test("A window left alone over one band is corrected again when the Dock band changes")
    func bandChange() {
        var tracker = OverlapTracker()
        let bandA = DockBand(dock: CGRect(x: 8, y: 914, width: 1496, height: 62), usableTop: 37, gap: 4)
        let refused = CGRect(x: 0, y: 37, width: 700, height: 900)
        _ = tracker.correction(for: 1, frame: refused, band: bandA)
        tracker.observedResult(for: 1, frame: refused)
        #expect(tracker.correction(for: 1, frame: refused, band: bandA) == .none)
        #expect(tracker.correction(for: 1, frame: refused, band: bandA) == .none)
        // The Dock moves to a narrow position on the right: the window now fits beside it.
        let bandB = DockBand(dock: CGRect(x: 1000, y: 914, width: 400, height: 62), usableTop: 37, gap: 4)
        #expect(tracker.correction(for: 1, frame: refused, band: bandB) == .none)
        // A wider Dock band again: a new attempt is made for the same frame.
        let bandC = DockBand(dock: CGRect(x: 0, y: 914, width: 1512, height: 62), usableTop: 37, gap: 4)
        #expect(tracker.correction(for: 1, frame: refused, band: bandC) == .resize(to: CGRect(x: 0, y: 37, width: 700, height: 873)))
    }
}
