import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

// Synthetic data only: example bundle ids and widget ids.

private func app(_ bundleId: String, pinned: Bool, running: Bool = true) -> DockAppEntry {
    DockAppEntry(id: DockModel.appKey(bundleId), kind: .app(bundleId: bundleId), label: bundleId, bundleId: bundleId,
                 bundlePath: nil, iconPath: nil, pids: running ? [1] : [], isPinned: pinned, widget: nil)
}

private func config(apps: [String] = [], widgets: [String] = [], folders: [FolderEntry] = [],
                    links: [LinkEntry] = []) -> FreeDeskConfig {
    var c = FreeDeskConfig.defaults
    c.workspaces[0].apps = apps
    c.workspaces[0].widgets = widgets
    c.workspaces[0].folders = folders
    c.workspaces[0].links = links
    return c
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

    @Test("Moving a pinned app saves the new pinned order")
    func movePinned() throws {
        let apps = [app("com.example.a", pinned: true), app("com.example.b", pinned: true), app("com.example.c", pinned: true)]
        let c = config(apps: ["com.example.a", "com.example.b", "com.example.c"])
        let moved = try #require(DockArrange.movingApp(from: 0, to: 2, apps: apps, workspaceId: "work", in: c))
        #expect(moved.workspaces[0].apps == ["com.example.b", "com.example.c", "com.example.a"])
        #expect(moved.workspaces[1] == c.workspaces[1])
        #expect(ConfigValidator.validate(moved).isEmpty)
        #expect(DockArrange.movingApp(from: 1, to: 1, apps: apps, workspaceId: "work", in: c) == nil)
    }

    @Test("A running app that is not pinned is pinned where it is dropped")
    func moveRunning() throws {
        let apps = [app("com.example.a", pinned: true), app("com.example.b", pinned: true),
                    app("com.example.r", pinned: false), app("com.example.s", pinned: false)]
        let c = config(apps: ["com.example.a", "com.example.b"])
        let first = try #require(DockArrange.movingApp(from: 3, to: 0, apps: apps, workspaceId: "work", in: c))
        #expect(first.workspaces[0].apps == ["com.example.s", "com.example.a", "com.example.b"])
        // Dropped among the running apps: the last pinned place.
        let after = try #require(DockArrange.movingApp(from: 2, to: 3, apps: apps, workspaceId: "work", in: c))
        #expect(after.workspaces[0].apps == ["com.example.a", "com.example.b", "com.example.r"])
    }

    @Test("A pinned app dropped among the running apps stays pinned, last")
    func pinnedToEnd() throws {
        let apps = [app("com.example.a", pinned: true), app("com.example.b", pinned: true),
                    app("com.example.r", pinned: false)]
        let c = config(apps: ["com.example.a", "com.example.b"])
        let moved = try #require(DockArrange.movingApp(from: 0, to: 2, apps: apps, workspaceId: "work", in: c))
        #expect(moved.workspaces[0].apps == ["com.example.b", "com.example.a"])
    }

    @Test("Pinned entries the Dock does not show keep their place after the entry before them")
    func hiddenEntriesKeepPlace() throws {
        // "instance:gone" has no rule and "com.example.hidden" matches a
        // hide rule: neither is shown.
        let apps = [app("com.example.a", pinned: true), app("com.example.b", pinned: true), app("com.example.c", pinned: true)]
        let c = config(apps: ["instance:gone", "com.example.a", "com.example.hidden", "com.example.b", "com.example.c"])
        let moved = try #require(DockArrange.movingApp(from: 0, to: 2, apps: apps, workspaceId: "work", in: c))
        #expect(moved.workspaces[0].apps == ["instance:gone", "com.example.b", "com.example.c", "com.example.a", "com.example.hidden"])
    }

    @Test("A pinned value in another case is matched to its Dock entry")
    func caseInsensitive() throws {
        let apps = [app("com.example.a", pinned: true), app("com.example.b", pinned: true)]
        let c = config(apps: ["COM.EXAMPLE.A", "com.example.b"])
        let moved = try #require(DockArrange.movingApp(from: 1, to: 0, apps: apps, workspaceId: "work", in: c))
        #expect(moved.workspaces[0].apps == ["com.example.b", "com.example.a"])
    }

    @Test("A process without a bundle id does not move")
    func processDoesNotMove() {
        let bare = DockAppEntry(id: "pid:9", kind: .process(pid: 9), label: "tool", bundleId: nil, bundlePath: nil,
                                iconPath: nil, pids: [9], isPinned: false, widget: nil)
        let apps = [app("com.example.a", pinned: true), bare]
        #expect(DockArrange.movingApp(from: 1, to: 0, apps: apps, workspaceId: "work", in: config(apps: ["com.example.a"])) == nil)
    }

    @Test("An unknown workspace or index changes nothing")
    func invalid() {
        let apps = [app("com.example.a", pinned: true), app("com.example.b", pinned: true)]
        let c = config(apps: ["com.example.a", "com.example.b"])
        #expect(DockArrange.movingApp(from: 0, to: 1, apps: apps, workspaceId: "missing", in: c) == nil)
        #expect(DockArrange.movingApp(from: 0, to: 5, apps: apps, workspaceId: "work", in: c) == nil)
        #expect(DockArrange.movingWidget(from: 0, to: 3, shown: ["clock"], workspaceId: "work", in: c) == nil)
    }

    @Test("Moving a widget tile saves the widget order; turned-off widgets keep their place")
    func moveWidget() throws {
        let c = config(widgets: ["calendar", "spotify", "focus", "workspace"])
        // "spotify" is turned off in Settings, so the Dock shows three tiles.
        let shown = ["calendar", "focus", "workspace"]
        let moved = try #require(DockArrange.movingWidget(from: 2, to: 0, shown: shown, workspaceId: "work", in: c))
        #expect(moved.workspaces[0].widgets == ["workspace", "calendar", "spotify", "focus"])
        #expect(DockArrange.movingWidget(from: 1, to: 1, shown: shown, workspaceId: "work", in: c) == nil)
    }

    @Test("Folders and links move inside their own lists")
    func moveFoldersAndLinks() throws {
        let f = [FolderEntry(path: "~/Example/One", label: "One"), FolderEntry(path: "~/Example/Two", label: "Two")]
        let l = [LinkEntry(url: "https://example.com/a", label: "A"), LinkEntry(url: "https://example.com/b", label: "B"),
                 LinkEntry(url: "https://example.com/c", label: "C")]
        let c = config(folders: f, links: l)
        let folders = try #require(DockArrange.movingFolder(from: 0, to: 1, workspaceId: "work", in: c))
        #expect(folders.workspaces[0].folders == [f[1], f[0]])
        let links = try #require(DockArrange.movingLink(from: 2, to: 0, workspaceId: "work", in: c))
        #expect(links.workspaces[0].links == [l[2], l[0], l[1]])
    }

    @Test("The merge keeps every value of the old list exactly once")
    func mergeKeepsValues() {
        let old = ["x", "a", "y", "b", "z", "c"]
        let merged = DockArrange.merge(old: old, shownInNewOrder: ["c", "a", "b"], same: ==)
        #expect(merged == ["x", "c", "a", "y", "b", "z"])
        #expect(merged.sorted() == old.sorted())
    }
}
