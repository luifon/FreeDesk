import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

// Synthetic data only: example bundle ids and widget ids.

private func running(_ bundleIds: [String]) -> [RunningProcess] {
    bundleIds.enumerated().map { n, id in
        RunningProcess(pid: Int32(100 + n), bundleId: id, name: id, launchTime: Double(n), arguments: [])
    }
}

/// The work workspace with `items`.
private func config(_ items: [DockItem]) -> FreeDeskConfig {
    var c = FreeDeskConfig.defaults
    c.workspaces[0].items = items
    return c
}

private func a(_ id: String) -> DockItem { .app(AppRef(value: id)) }
private func w(_ id: String) -> DockItem { .widget(id) }

/// The Dock row of the work workspace.
private func row(_ c: FreeDeskConfig, running ids: [String] = [], hide: [HideRule] = [],
                 disabled: Set<String> = []) -> [DockRowItem] {
    var settings = c.dock
    settings.hideApps = hide
    return DockModel.build(workspace: c.workspaces[0], settings: settings, processes: running(ids),
                           disabledWidgets: disabled).items
}

private func drop(_ source: DockArrange.Source, _ destination: DockArrange.Destination, _ c: FreeDeskConfig,
                  running ids: [String] = [], hide: [HideRule] = [], disabled: Set<String> = []) -> [DockItem]? {
    DockArrange.dropping(source, at: destination, row: row(c, running: ids, hide: hide, disabled: disabled),
                         workspaceId: "work", in: c)?.workspaces[0].items
}

/// Short names of a row's items: the app's bundle id without "com.example.", or the widget id.
private func names(_ items: [DockRowItem]) -> [String] {
    items.map { item in
        switch item {
        case .app(let e): (e.bundleId ?? e.id).replacingOccurrences(of: "com.example.", with: "")
        case .widget(let id): id
        default: "?"
        }
    }
}

private func group(_ id: String, _ name: String, _ apps: [String]) -> DockItem {
    .group(AppGroup(id: id, name: name, apps: apps.map { AppRef(value: $0) }))
}

@Suite("Dock drag to arrange")
struct DockArrangeTests {
    @Test("A press becomes a drag only after the pointer moves 4 points")
    func threshold() {
        #expect(!DockArrange.isDrag(from: .zero, to: CGPoint(x: 3, y: 0)))
        #expect(!DockArrange.isDrag(from: .zero, to: CGPoint(x: 2, y: 2)))
        #expect(DockArrange.isDrag(from: .zero, to: CGPoint(x: 4, y: 0)))
        #expect(DockArrange.isDrag(from: .zero, to: CGPoint(x: -3, y: 3)))
    }

    @Test("Positions follow the order with the Dock gap")
    func positions() {
        let xs = DockArrange.positions(widths: [50, 100, 50], order: [1, 0, 2], startX: 10)
        #expect(xs == [115, 10, 170])
        #expect(DockArrange.order(count: 4, moving: 0, to: 3) == [1, 2, 3, 0])
        #expect(DockArrange.order(count: 4, moving: 3, to: 1) == [0, 3, 1, 2])
    }

    @Test("The landing position is the slot whose center is nearest to the dragged item")
    func target() {
        // Three 50-point items at 0, 55, 110 (centers 25, 80, 135).
        let w: [CGFloat] = [50, 50, 50]
        #expect(DockArrange.targetIndex(widths: w, dragged: 0, centerX: 25, startX: 0) == 0)
        #expect(DockArrange.targetIndex(widths: w, dragged: 0, centerX: 60, startX: 0) == 1)
        #expect(DockArrange.targetIndex(widths: w, dragged: 0, centerX: 200, startX: 0) == 2)
        #expect(DockArrange.targetIndex(widths: w, dragged: 2, centerX: -40, startX: 0) == 0)
        // Items of different widths: a wide tile dragged right past a
        // narrow one.
        let mixed: [CGFloat] = [150, 50]
        #expect(DockArrange.targetIndex(widths: mixed, dragged: 0, centerX: 75, startX: 0) == 0)
        #expect(DockArrange.targetIndex(widths: mixed, dragged: 0, centerX: 140, startX: 0) == 1)
    }

    @Test("The dragged item stays inside its group's range")
    func range() {
        let r = DockArrange.dragRange(widths: [50, 100, 50], dragged: 1, startX: 10)
        #expect(r == 10...120)
    }

    @Test("A dragged app drops onto an app or a group only near its middle")
    func ontoZone() {
        // Three 50-point items at 0, 55, 110 (centers 25, 80, 135); item 0
        // is dragged and shown at position 0.
        let w: [CGFloat] = [50, 50, 50]
        #expect(DockArrange.ontoTarget(widths: w, dragged: 0, target: 0, centerX: 80, startX: 0, candidates: [1, 2]) == 1)
        #expect(DockArrange.ontoTarget(widths: w, dragged: 0, target: 0, centerX: 92, startX: 0, candidates: [1, 2]) == 1)
        #expect(DockArrange.ontoTarget(widths: w, dragged: 0, target: 0, centerX: 94, startX: 0, candidates: [1, 2]) == nil)
        #expect(DockArrange.ontoTarget(widths: w, dragged: 0, target: 0, centerX: 80, startX: 0, candidates: [2]) == nil)
        // With the dragged item shown at position 1, item 1 is at 0.
        #expect(DockArrange.ontoTarget(widths: w, dragged: 0, target: 1, centerX: 25, startX: 0, candidates: [1]) == 1)
    }

    @Test("Dragging right, an app reaches the next app's middle zone before that app moves aside")
    func dragStepReachesOnto() {
        // Three 62-point apps at 0, 67, 134 (centers 31, 98, 165); app 0 is
        // dragged right step by step.
        let w: [CGFloat] = [62, 62, 62]
        var target = 0
        var ontoSeen: Int?
        for x in stride(from: CGFloat(31), through: 98, by: 1) {
            let step = DockArrange.dragStep(widths: w, dragged: 0, target: target, centerX: x, startX: 0, candidates: [1, 2])
            target = step.target
            if step.onto != nil { ontoSeen = step.onto; break }
        }
        #expect(ontoSeen == 1)
        #expect(target == 0)
        // Past the zone (center beyond 98 + 15.5) app 1 moves aside.
        #expect(DockArrange.dragStep(widths: w, dragged: 0, target: 0, centerX: 120, startX: 0, candidates: [1, 2]) == (1, nil))
        // A widget is not a candidate: it moves aside at the usual point.
        #expect(DockArrange.dragStep(widths: w, dragged: 0, target: 0, centerX: 70, startX: 0, candidates: [2]).target == 1)
        // Dragging left over app 0 from position 2.
        // Dragging left from position 2 to app 0's middle: app 1 moves aside
        // (its zone is passed), app 0 does not, and the next move drops onto it.
        var leftTarget = 2
        var leftOnto: [Int] = []
        for x in stride(from: CGFloat(165), through: 31, by: -1) {
            let step = DockArrange.dragStep(widths: w, dragged: 2, target: leftTarget, centerX: x, startX: 0, candidates: [0, 1])
            leftTarget = step.target
            if let o = step.onto, leftOnto.last != o { leftOnto.append(o) }
        }
        #expect(leftOnto == [1, 0])
        #expect(leftTarget == 1)
    }

    @Test("Apps and widgets move across one list")
    func moveAcrossKinds() throws {
        let c = config([a("com.example.a"), w("calendar"), a("com.example.b"), w("focus")])
        let moved = try #require(drop(.row(0), .position(3), c))
        #expect(moved == [w("calendar"), a("com.example.b"), w("focus"), a("com.example.a")])
        let widget = try #require(drop(.row(3), .position(0), c))
        #expect(widget == [w("focus"), a("com.example.a"), w("calendar"), a("com.example.b")])
        #expect(drop(.row(1), .position(1), c) == nil)
        #expect(ConfigValidator.validate(config(moved)).isEmpty)
    }

    @Test("A running app that is not kept is kept where it is dropped")
    func moveRunning() throws {
        let c = config([a("com.example.a"), a("com.example.b"), w("calendar")])
        // Row: a, b, r, s, calendar.
        let first = try #require(drop(.row(3), .position(0), c, running: ["com.example.r", "com.example.s"]))
        #expect(first == [a("com.example.s"), a("com.example.a"), a("com.example.b"), w("calendar")])
        // Row after the drop: a, b, s, calendar, r. s stays before calendar
        // only when it is kept too.
        let last = try #require(drop(.row(2), .position(4), c, running: ["com.example.r", "com.example.s"]))
        #expect(last == [a("com.example.a"), a("com.example.b"), a("com.example.s"), w("calendar"), a("com.example.r")])
    }

    @Test("A widget dropped between running apps that are not kept stays there")
    func widgetBetweenRunning() throws {
        let ids = ["com.example.term", "com.example.slack", "com.example.orca"]
        let c = config([a("com.example.chrome"), w("calendar")])
        // Row: chrome, term, slack, orca, calendar. Calendar goes between term and slack.
        let items = try #require(drop(.row(4), .position(2), c, running: ids))
        #expect(items == [a("com.example.chrome"), a("com.example.term"), w("calendar"), a("com.example.slack")])
        // The Dock shows the order of the drop; orca, still not kept, follows slack.
        #expect(names(row(config(items), running: ids)) == ["chrome", "term", "calendar", "slack", "orca"])
    }

    @Test("A drop that keeps the running apps in their place keeps none of them")
    func widgetAfterRunning() throws {
        let ids = ["com.example.term", "com.example.slack"]
        let c = config([w("calendar"), a("com.example.chrome")])
        // Row: calendar, chrome, term, slack. Calendar goes to the end.
        let items = try #require(drop(.row(0), .position(3), c, running: ids))
        #expect(items == [a("com.example.chrome"), w("calendar")])
    }

    @Test("Items the Dock does not show keep their place after the item before them")
    func hiddenItemsKeepPlace() throws {
        // "instance:gone" has no rule, "com.example.hidden" matches a hide
        // rule and "spotify" is turned off: none is shown.
        let c = config([a("instance:gone"), a("com.example.a"), a("com.example.hidden"), a("com.example.b"),
                        w("spotify"), a("com.example.c")])
        let moved = try #require(drop(.row(0), .position(2), c, hide: [HideRule(kind: .bundleId, value: "com.example.hidden")],
                                      disabled: ["spotify"]))
        #expect(moved == [a("instance:gone"), a("com.example.b"), w("spotify"), a("com.example.c"), a("com.example.a"),
                          a("com.example.hidden")])
    }

    @Test("A kept value in another case is matched to its Dock entry")
    func caseInsensitive() throws {
        let c = config([a("COM.EXAMPLE.A"), a("com.example.b")])
        let moved = try #require(drop(.row(1), .position(0), c, running: ["com.example.a"]))
        #expect(moved == [a("com.example.b"), a("COM.EXAMPLE.A")])
    }

    @Test("A process without a bundle id does not move and joins no group")
    func processDoesNotMove() {
        let c = config([a("com.example.a")])
        let bare = DockAppEntry(id: "pid:9", kind: .process(pid: 9), label: "tool", bundleId: nil, bundlePath: nil,
                                iconPath: nil, pids: [9], isPinned: false, widget: nil)
        var r = row(c)
        r.append(.app(bare))
        #expect(DockArrange.dropping(.row(1), at: .position(0), row: r, workspaceId: "work", in: c) == nil)
        #expect(DockArrange.dropping(.row(1), at: .onto(0), row: r, workspaceId: "work", in: c) == nil)
    }

    @Test("An unknown workspace or index changes nothing")
    func invalid() {
        let c = config([a("com.example.a"), a("com.example.b")])
        #expect(DockArrange.dropping(.row(0), at: .position(1), row: row(c), workspaceId: "missing", in: c) == nil)
        #expect(drop(.row(0), .position(5), c) == nil)
        #expect(drop(.row(7), .position(0), c) == nil)
        #expect(drop(.member(groupId: "none", app: .bundle("com.example.a")), .position(0), c) == nil)
    }

    @Test("Folders and links move among all items")
    func moveFoldersAndLinks() throws {
        let f = FolderEntry(path: "~/Example/One", label: "One")
        let l = LinkEntry(url: "https://example.com/a", label: "A")
        let c = config([a("com.example.a"), .folder(f), .link(l), w("calendar")])
        let moved = try #require(drop(.row(2), .position(0), c))
        #expect(moved == [.link(l), a("com.example.a"), .folder(f), w("calendar")])
    }

    // MARK: groups

    @Test("An app dropped onto an app makes a group at the target's place")
    func makeGroup() throws {
        let c = config([a("com.example.a"), w("calendar"), a("com.example.b"), a("com.example.c")])
        let made = try #require(drop(.row(3), .onto(0), c))
        #expect(made == [group("group-1", "Group 1", ["com.example.a", "com.example.c"]), w("calendar"), a("com.example.b")])
        #expect(ConfigValidator.validate(config(made)).isEmpty)
        // A widget does not drop onto an app.
        #expect(drop(.row(1), .onto(0), c) == nil)
        // An app does not drop onto a widget.
        #expect(drop(.row(0), .onto(1), c) == nil)
    }

    @Test("A running app that is not kept joins a group when dropped onto it")
    func runningOntoApp() throws {
        let c = config([a("com.example.a")])
        let made = try #require(drop(.row(1), .onto(0), c, running: ["com.example.r"]))
        #expect(made == [group("group-1", "Group 1", ["com.example.a", "com.example.r"])])
        // Dropped onto: the running app that is not kept.
        let onto = try #require(drop(.row(0), .onto(1), c, running: ["com.example.r"]))
        #expect(onto == [group("group-1", "Group 1", ["com.example.r", "com.example.a"])])
    }

    @Test("An app dropped onto a group joins it at the end; the next new group gets a free id")
    func joinGroup() throws {
        let c = config([group("group-1", "Chat", ["com.example.a", "com.example.b"]), a("com.example.c"), a("com.example.d")])
        let joined = try #require(drop(.row(1), .onto(0), c))
        #expect(joined == [group("group-1", "Chat", ["com.example.a", "com.example.b", "com.example.c"]), a("com.example.d")])
        let second = try #require(drop(.row(2), .onto(1), c))
        #expect(second == [group("group-1", "Chat", ["com.example.a", "com.example.b"]),
                           group("group-2", "Group 2", ["com.example.c", "com.example.d"])])
    }

    @Test("A grouped app shows only in its group; the group tile shows the first four apps")
    func groupedAppsOnlyInGroup() {
        let c = config([a("com.example.x"),
                        group("group-1", "Chat", ["com.example.a", "com.example.b", "com.example.c", "com.example.d",
                                                  "com.example.e"])])
        let r = row(c, running: ["com.example.b", "com.example.r"])
        #expect(r.map(\.id) == ["app:com.example.x", "group:group-1", "app:com.example.r"])
        let g = try? #require(r[1].groupEntry)
        #expect(g?.isRunning == true)
        #expect(g?.tileMembers.map(\.id) == ["app:com.example.a", "app:com.example.b", "app:com.example.c", "app:com.example.d"])
        #expect(g?.members.first { $0.id == "app:com.example.b" }?.isRunning == true)
        #expect(DockModel.build(workspace: c.workspaces[0], settings: c.dock, processes: running(["com.example.b"]))
            .apps.map(\.id).filter { $0 == "app:com.example.b" }.count == 1)
    }

    @Test("Dragging an app out of a group: onto the Dock, onto another app, into another group")
    func memberMoves() throws {
        let c = config([group("group-1", "Chat", ["com.example.a", "com.example.b", "com.example.c"]), a("com.example.x"),
                        group("group-2", "Work", ["com.example.y", "com.example.z"]), w("calendar")])
        let src = DockArrange.Source.member(groupId: "group-1", app: .bundle("com.example.b"))
        // Between items: it leaves the group at that place.
        #expect(try #require(drop(src, .position(3), c))
                == [group("group-1", "Chat", ["com.example.a", "com.example.c"]), a("com.example.x"),
                    group("group-2", "Work", ["com.example.y", "com.example.z"]), a("com.example.b"), w("calendar")])
        // Onto an app: a new group there.
        #expect(try #require(drop(src, .onto(1), c))
                == [group("group-1", "Chat", ["com.example.a", "com.example.c"]),
                    group("group-3", "Group 3", ["com.example.x", "com.example.b"]),
                    group("group-2", "Work", ["com.example.y", "com.example.z"]), w("calendar")])
        // Onto another group, and into it at a position (the panel's drop).
        #expect(try #require(drop(src, .onto(2), c))[2] == group("group-2", "Work", ["com.example.y", "com.example.z", "com.example.b"]))
        #expect(try #require(drop(src, .group(id: "group-2", at: 0), c))[2]
                == group("group-2", "Work", ["com.example.b", "com.example.y", "com.example.z"]))
    }

    @Test("A group left with one app becomes that app at the group's place")
    func groupDissolves() throws {
        let c = config([w("calendar"), group("group-1", "Chat", ["com.example.a", "com.example.b"]), a("com.example.x")])
        let src = DockArrange.Source.member(groupId: "group-1", app: .bundle("com.example.a"))
        #expect(try #require(drop(src, .position(3), c)) == [w("calendar"), a("com.example.b"), a("com.example.x"), a("com.example.a")])
        // Moved onto the other app: the old group dissolves, a new one forms.
        #expect(try #require(drop(src, .onto(2), c))
                == [w("calendar"), a("com.example.b"), group("group-2", "Group 2", ["com.example.x", "com.example.a"])])
    }

    @Test("Apps move inside their group; hidden members keep their place")
    func reorderInGroup() throws {
        let c = config([group("group-1", "Chat", ["com.example.a", "com.example.hidden", "com.example.b", "com.example.c"])])
        let hide = [HideRule(kind: .bundleId, value: "com.example.hidden")]
        let src = DockArrange.Source.member(groupId: "group-1", app: .bundle("com.example.c"))
        #expect(try #require(drop(src, .group(id: "group-1", at: 0), c, hide: hide))
                == [group("group-1", "Chat", ["com.example.c", "com.example.a", "com.example.hidden", "com.example.b"])])
        #expect(drop(src, .group(id: "group-1", at: 2), c, hide: hide) == nil)
    }

    @Test("The merge keeps hidden values, drops removed shown values and takes changed ones")
    func mergeKeepsValues() {
        let old = ["x", "a", "y", "b", "z", "c"]
        let merged = DockArrange.merge(old: old, shownBefore: ["a", "b", "c"], shownAfter: ["c", "a", "b"], same: ==)
        #expect(merged == ["x", "c", "a", "y", "b", "z"])
        #expect(merged.sorted() == old.sorted())
        let removed = DockArrange.merge(old: old, shownBefore: ["a", "b", "c"], shownAfter: ["c", "a"], same: ==)
        #expect(removed == ["x", "c", "a", "y", "z"])
    }
}

@Suite("App groups")
struct DockGroupTests {
    @Test("A group tile's badge adds up its apps' numbers")
    func badgeTotal() {
        #expect(DockGroups.badgeTotal(["2", nil, "5"]) == "7")
        #expect(DockGroups.badgeTotal([nil, "", " "]) == nil)
        #expect(DockGroups.badgeTotal(["!", nil]) == "!")
        #expect(DockGroups.badgeTotal(["•", "3"]) == "3")
        #expect(DockGroups.badgeTotal(["0"]) == nil)
        #expect(DockGroups.badgeTotal([]) == nil)
    }

    @Test("Rename trims spaces and refuses an empty name")
    func rename() throws {
        let c = config([group("group-1", "Chat", ["com.example.a", "com.example.b"])])
        let renamed = try #require(DockGroups.renaming(groupId: "group-1", to: "  Messages ", workspaceId: "work", in: c))
        #expect(renamed.workspaces[0].items == [group("group-1", "Messages", ["com.example.a", "com.example.b"])])
        #expect(DockGroups.renaming(groupId: "group-1", to: "  ", workspaceId: "work", in: c) == nil)
        #expect(DockGroups.renaming(groupId: "group-9", to: "X", workspaceId: "work", in: c) == nil)
    }

    @Test("Ungroup puts the apps at the group's place in group order")
    func ungroup() throws {
        let c = config([w("calendar"), group("group-1", "Chat", ["com.example.a", "com.example.b"]), w("focus")])
        let u = try #require(DockGroups.ungrouping(groupId: "group-1", workspaceId: "work", in: c))
        #expect(u.workspaces[0].items == [w("calendar"), a("com.example.a"), a("com.example.b"), w("focus")])
    }

    @Test("Settings edits: group with, add to group, take out of group")
    func workspaceEdits() {
        var ws = config([a("com.example.a"), a("com.example.b"), a("com.example.c"), w("calendar")]).workspaces[0]
        do { let changed = ws.group(.bundle("com.example.c"), with: .bundle("com.example.a")); #expect(changed) }
        #expect(ws.items == [group("group-1", "Group 1", ["com.example.a", "com.example.c"]), a("com.example.b"), w("calendar")])
        do { let changed = ws.add(.bundle("com.example.b"), toGroup: "group-1"); #expect(changed) }
        #expect(ws.items == [group("group-1", "Group 1", ["com.example.a", "com.example.c", "com.example.b"]), w("calendar")])
        do { let changed = ws.takeOutOfGroup(.bundle("com.example.a")); #expect(changed) }
        #expect(ws.items == [group("group-1", "Group 1", ["com.example.c", "com.example.b"]), a("com.example.a"), w("calendar")])
        do { let changed = ws.takeOutOfGroup(.bundle("com.example.c")); #expect(changed) }
        #expect(ws.items == [a("com.example.b"), a("com.example.c"), a("com.example.a"), w("calendar")])
        do { let changed = ws.takeOutOfGroup(.bundle("com.example.c")); #expect(!changed) }
    }

    @Test("Removing an app removes it from its group; a group of one becomes that app")
    func removeApp() {
        var ws = config([group("group-1", "Chat", ["com.example.a", "com.example.b"]), a("com.example.c")]).workspaces[0]
        ws.removeApp(.bundle("com.example.a"))
        #expect(ws.items == [a("com.example.b"), a("com.example.c")])
        #expect(ws.allApps == [.bundle("com.example.b"), .bundle("com.example.c")])
    }

    @Test("Keep in Dock adds after the last app or group; unpinning removes from a group")
    func pinning() {
        let c = config([a("com.example.a"), group("group-1", "Chat", ["com.example.b", "com.example.c"]), w("calendar")])
        let entry = DockAppEntry(id: "app:com.example.r", kind: .app(bundleId: "com.example.r"), label: "R",
                                 bundleId: "com.example.r", bundlePath: nil, iconPath: nil, pids: [1], isPinned: false, widget: nil)
        let pinned = DockConfigEdits.setPinned(true, entry: entry, workspaceId: "work", in: c)
        #expect(pinned.workspaces[0].items == [a("com.example.a"), group("group-1", "Chat", ["com.example.b", "com.example.c"]),
                                               a("com.example.r"), w("calendar")])
        let grouped = DockAppEntry(id: "app:com.example.b", kind: .app(bundleId: "com.example.b"), label: "B",
                                   bundleId: "com.example.b", bundlePath: nil, iconPath: nil, pids: [], isPinned: true, widget: nil)
        let unpinned = DockConfigEdits.setPinned(false, entry: grouped, workspaceId: "work", in: c)
        #expect(unpinned.workspaces[0].items == [a("com.example.a"), a("com.example.c"), w("calendar")])
        let out = DockConfigEdits.removeFromGroup(.bundle("com.example.b"), workspaceId: "work", in: c)
        #expect(out?.workspaces[0].items == [a("com.example.a"), a("com.example.c"), a("com.example.b"), w("calendar")])
    }

    @Test("The menu of a grouped app offers to take it out of the group")
    func menu() {
        let entry = DockAppEntry(id: "app:com.example.b", kind: .app(bundleId: "com.example.b"), label: "B",
                                 bundleId: "com.example.b", bundlePath: nil, iconPath: nil, pids: [], isPinned: true, widget: nil)
        #expect(DockMenuModel.items(for: entry, workspaceName: "Work", option: false, groupName: "Chat")
            .contains(.removeFromGroup(groupName: "Chat")))
        #expect(!DockMenuModel.items(for: entry, workspaceName: "Work", option: false)
            .contains { if case .removeFromGroup = $0 { true } else { false } })
    }

    @Test("Group rules: id, name, two apps, each app once per workspace")
    func validation() {
        let bad = config([group("Group 1", "", ["com.example.a"]), a("com.example.a"),
                          group("group-2", "B", ["com.example.b", "com.example.c"]),
                          group("group-2", "C", ["com.example.d", "com.example.e"])])
        let issues = ConfigValidator.validate(bad).map(\.description)
        #expect(issues.contains { $0.contains("workspaces[0].items[0].group") && $0.contains("may use only") })
        #expect(issues.contains { $0.contains("workspaces[0].items[0].name") && $0.contains("must not be empty") })
        #expect(issues.contains { $0.contains("workspaces[0].items[0].apps") && $0.contains("at least 2") })
        #expect(issues.contains { $0.contains("workspaces[0].items[1]") && $0.contains("already in this workspace") })
        #expect(issues.contains { $0.contains("workspaces[0].items[3].group") && $0.contains("already the id") })
    }
}

@Suite("Badge size")
struct DockBadgeTests {
    @Test("A one-digit badge is the macOS Dock's 23.5-point circle at the icon's top-right corner")
    func circle() {
        let f = DockBadgeMetrics.frame(textWidth: 7, itemWidth: 62, iconTop: 9)
        #expect(f == CGRect(x: 37, y: 9, width: 23.5, height: 23.5))
    }

    @Test("Longer text makes a capsule that grows to the left")
    func capsule() {
        let f = DockBadgeMetrics.frame(textWidth: 21, itemWidth: 62, iconTop: 9)
        #expect(f.width == 35)
        #expect(f.maxX == 60.5)
        #expect(f.height == 23.5)
    }
}

@Suite("Demo badges")
struct DemoBadgeTests {
    @Test("Demo mode gives the named apps their synthetic badges, by entry id")
    func demoBadges() {
        let apps = [("com.apple.notes", "app:com.apple.notes"), ("com.example.other", "app:com.example.other")].map { b, id in
            DockAppEntry(id: id, kind: .app(bundleId: b), label: b, bundleId: b, bundlePath: nil, iconPath: nil, pids: [],
                         isPinned: true, widget: nil)
        }
        #expect(DemoMode.badges(for: apps) == ["app:com.apple.notes": "3"])
    }
}
