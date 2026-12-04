import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

// Synthetic data only: invented titles, process ids and display names.

private func ax(_ pid: Int32, _ index: Int, id: UInt32?, title: String?, frame: CGRect?,
                minimized: Bool = false, subrole: String? = "AXStandardWindow") -> AXWindowRecord {
    AXWindowRecord(pid: pid, index: index, windowId: id, subrole: subrole, title: title, frame: frame, isMinimized: minimized)
}

private func cg(_ id: UInt32, _ pid: Int32, _ frame: CGRect, onScreen: Bool = true, title: String? = nil,
                layer: Int = 0) -> CGWindowRecord {
    CGWindowRecord(windowId: id, pid: pid, layer: layer, bounds: frame, isOnScreen: onScreen, title: title)
}

private let a = CGRect(x: 0, y: 40, width: 800, height: 600)
private let b = CGRect(x: 820, y: 40, width: 600, height: 500)
private let c = CGRect(x: 100, y: 100, width: 900, height: 700)

@Suite("Window pairing")
struct WindowPairingTests {
    @Test("Windows with an id pair by id; the accessibility title wins")
    func pairById() {
        let w = WindowPairing.previewWindows(
            pids: [10],
            axWindows: [10: [ax(10, 0, id: 501, title: "Board — Example", frame: a),
                             ax(10, 1, id: 502, title: "Docs — Example", frame: b)]],
            cgWindows: [cg(502, 10, b, title: "server title"), cg(501, 10, a)],
            fallbackTitle: "Browser")
        #expect(w.map(\.windowId) == [501, 502])
        #expect(w.map(\.title) == ["Board — Example", "Docs — Example"])
        #expect(w.map(\.axIndex) == [0, 1])
        #expect(w.allSatisfy { $0.isOnScreen })
    }

    @Test("Without an id, a window pairs by frame and title with an unused entry")
    func pairByFrame() {
        let w = WindowPairing.previewWindows(
            pids: [10],
            axWindows: [10: [ax(10, 0, id: nil, title: "Two", frame: b),
                             ax(10, 1, id: nil, title: "One", frame: a)]],
            cgWindows: [cg(601, 10, a, title: "One"), cg(602, 10, b, title: "Two"),
                        cg(603, 10, b, title: "Other")],
            fallbackTitle: "App")
        #expect(w.map(\.windowId) == [602, 601])
    }

    @Test("A fallback never takes an id that another window names exactly (snapped windows)")
    func exactIdsReserved() {
        // Two windows snapped to the same bounds; the first has no id, the
        // second names 501 exactly.
        let w = WindowPairing.previewWindows(
            pids: [10],
            axWindows: [10: [ax(10, 0, id: nil, title: nil, frame: a), ax(10, 1, id: 501, title: nil, frame: a)]],
            cgWindows: [cg(501, 10, a), cg(502, 10, a)],
            fallbackTitle: "App")
        #expect(w.map(\.windowId) == [502, 501])
        // With no other server window, the first gets no id (no image) rather than 501.
        let alone = WindowPairing.previewWindows(
            pids: [10],
            axWindows: [10: [ax(10, 0, id: nil, title: nil, frame: a), ax(10, 1, id: 501, title: nil, frame: a)]],
            cgWindows: [cg(501, 10, a)],
            fallbackTitle: "App")
        #expect(alone.map(\.windowId) == [nil, 501])
    }

    @Test("Two windows with the same frame and no titles each get their own entry")
    func sameFrameNoReuse() {
        let w = WindowPairing.previewWindows(
            pids: [10],
            axWindows: [10: [ax(10, 0, id: nil, title: nil, frame: a), ax(10, 1, id: nil, title: nil, frame: a)]],
            cgWindows: [cg(701, 10, a), cg(702, 10, a)],
            fallbackTitle: "App")
        #expect(w.map(\.windowId) == [701, 702])
        #expect(w.map(\.title) == ["App", "App"])
    }

    @Test("Minimized windows come last, are not on screen, keep their id")
    func minimizedLast() {
        let w = WindowPairing.previewWindows(
            pids: [10],
            axWindows: [10: [ax(10, 0, id: 801, title: "Hidden", frame: a, minimized: true),
                             ax(10, 1, id: 802, title: "Shown", frame: b)]],
            cgWindows: [cg(801, 10, a, onScreen: false), cg(802, 10, b)],
            fallbackTitle: "App")
        #expect(w.map(\.title) == ["Shown", "Hidden"])
        #expect(w[1].isMinimized && !w[1].isOnScreen && w[1].windowId == 801)
    }

    @Test("Palettes, sheets and tiny windows do not count; unpaired server windows are left out")
    func filters() {
        let w = WindowPairing.previewWindows(
            pids: [10],
            axWindows: [10: [ax(10, 0, id: 901, title: "Main", frame: a),
                             ax(10, 1, id: 902, title: "Palette", frame: b, subrole: "AXFloatingWindow"),
                             ax(10, 2, id: 903, title: "Tiny", frame: CGRect(x: 0, y: 0, width: 20, height: 20)),
                             ax(10, 3, id: 904, title: "Save?", frame: c, subrole: "AXDialog")]],
            cgWindows: [cg(901, 10, a), cg(902, 10, b), cg(903, 10, .zero), cg(904, 10, c),
                        cg(999, 10, c)],
            fallbackTitle: "App")
        #expect(w.map(\.windowId) == [901, 904])
    }

    @Test("A process without an accessibility answer uses its on-screen layer-0 server windows")
    func noAccessibility() {
        let w = WindowPairing.previewWindows(
            pids: [10, 11],
            axWindows: [10: [ax(10, 0, id: 1001, title: "Main", frame: a)]],
            cgWindows: [cg(1001, 10, a),
                        cg(1101, 11, b, title: "From server"),
                        cg(1102, 11, c, onScreen: false),
                        cg(1103, 11, c, layer: 25),
                        cg(1104, 11, c)],
            fallbackTitle: "App")
        #expect(w.map(\.windowId) == [1001, 1101, 1104])
        #expect(w[1].axIndex == nil && w[1].title == "From server")
        #expect(w[2].title == "App")
    }

    @Test("An app that answered with no windows shows nothing")
    func noWindows() {
        let w = WindowPairing.previewWindows(pids: [10], axWindows: [10: []],
                                             cgWindows: [cg(1, 10, a)], fallbackTitle: "App")
        #expect(w.isEmpty)
    }
}

@Suite("Thumbnail cache")
struct ThumbnailCacheTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private func key(_ id: UInt32, pid: Int32 = 10) -> WindowKey { WindowKey(pid: pid, windowId: id) }
    private func window(_ id: UInt32, pid: Int32 = 10, minimized: Bool = false) -> PreviewWindow {
        PreviewWindow(pid: pid, windowId: id, axIndex: 0, title: "W", frame: a, isMinimized: minimized, isOnScreen: !minimized)
    }

    @Test("An image is fresh for 2 seconds")
    func freshness() {
        var cache = ThumbnailCache<String>()
        cache.store("img", for: key(1), now: t0)
        #expect(cache.isFresh(key(1), now: t0.addingTimeInterval(1.9)))
        #expect(!cache.isFresh(key(1), now: t0.addingTimeInterval(2.1)))
        #expect(cache.image(for: key(1), now: t0.addingTimeInterval(30)) == "img")
    }

    @Test("Images not shown for 2 minutes are removed; minimized windows' images stay")
    func timeEviction() {
        var cache = ThumbnailCache<String>()
        cache.store("open", for: key(1), now: t0)
        cache.store("min", for: key(2), now: t0)
        cache.update(pid: 10, windows: [window(1), window(2, minimized: true)], now: t0)
        cache.evict(now: t0.addingTimeInterval(121))
        #expect(cache.entries[key(1)] == nil)
        #expect(cache.entries[key(2)]?.image == "min")
    }

    @Test("Showing an image keeps it")
    func useKeeps() {
        var cache = ThumbnailCache<String>()
        cache.store("open", for: key(1), now: t0)
        _ = cache.image(for: key(1), now: t0.addingTimeInterval(100))
        cache.evict(now: t0.addingTimeInterval(200))
        #expect(cache.entries[key(1)] != nil)
    }

    @Test("Closed windows lose their image; other processes are not touched")
    func closedWindows() {
        var cache = ThumbnailCache<String>()
        cache.store("a", for: key(1), now: t0)
        cache.store("b", for: key(2), now: t0)
        cache.store("c", for: key(3, pid: 11), now: t0)
        cache.update(pid: 10, windows: [window(2)], now: t0)
        #expect(cache.entries.keys.sorted { $0.windowId < $1.windowId } == [key(2), key(3, pid: 11)])
    }

    @Test("A quit app's images are removed")
    func quitApp() {
        var cache = ThumbnailCache<String>()
        cache.store("a", for: key(1), now: t0)
        cache.store("c", for: key(3, pid: 11), now: t0)
        cache.removeAll(pid: 10)
        #expect(Array(cache.entries.keys) == [key(3, pid: 11)])
        cache.retain(pids: [12])
        #expect(cache.count == 0)
    }

    @Test("Over the limit, open windows' least recently shown images go first, then minimized ones")
    func sizeEviction() {
        var cache = ThumbnailCache<String>(maxEntries: 3)
        cache.store("m", for: key(1), now: t0)
        cache.markMinimized(key(1))
        cache.store("o2", for: key(2), now: t0.addingTimeInterval(1))
        cache.store("o3", for: key(3), now: t0.addingTimeInterval(2))
        _ = cache.image(for: key(2), now: t0.addingTimeInterval(3))
        cache.store("o4", for: key(4), now: t0.addingTimeInterval(4))
        #expect(Set(cache.entries.keys) == [key(1), key(2), key(4)])
        cache.markMinimized(key(2))
        cache.markMinimized(key(4))
        cache.store("o5", for: key(5), now: t0.addingTimeInterval(5))
        // All the others are minimized: the oldest minimized one goes.
        #expect(Set(cache.entries.keys) == [key(2), key(4), key(5)])
    }

    @Test("Minimizing from a card keeps the image until the window is listed again")
    func minimizeFromCard() {
        var cache = ThumbnailCache<String>()
        cache.store("img", for: key(1), now: t0)
        cache.markMinimized(key(1))
        cache.evict(now: t0.addingTimeInterval(600))
        #expect(cache.entries[key(1)]?.image == "img")
        // Restored and shown again: an open window's image, removed after
        // 2 minutes without use.
        _ = cache.image(for: key(1), now: t0.addingTimeInterval(600))
        cache.update(pid: 10, windows: [window(1)], now: t0.addingTimeInterval(601))
        #expect(cache.entries[key(1)]?.isMinimized == false)
        cache.evict(now: t0.addingTimeInterval(721))
        #expect(cache.entries[key(1)] == nil)
    }
}

@Suite("Preview content and layout")
struct PreviewContentTests {
    private let builtIn = PreviewDisplay(id: 1, name: "Built-in Retina Display", isBuiltIn: true,
                                         frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
    private let left = PreviewDisplay(id: 2, name: "Example 24", isBuiltIn: false,
                                      frame: CGRect(x: -1920, y: -98, width: 1920, height: 1080))
    private let right = PreviewDisplay(id: 3, name: "Example 24", isBuiltIn: false,
                                       frame: CGRect(x: 1512, y: -98, width: 1920, height: 1080))
    private let wide = PreviewDisplay(id: 4, name: "Example Wide", isBuiltIn: false,
                                      frame: CGRect(x: 0, y: -1080, width: 2560, height: 1080))

    @Test("Display names: built-in, product name, left and right for twins")
    func names() {
        let n = DisplayNames.names([builtIn, right, left, wide])
        #expect(n == [1: "built-in", 2: "Example 24 left", 3: "Example 24 right", 4: "Example Wide"])
    }

    @Test("macOS's (1)/(2) suffix on twin monitors becomes left and right")
    func macSuffix() {
        var l = left, r = right
        l.name = "Example 24 (1)"
        r.name = "Example 24 (2)"
        var other = wide
        other.name = "Example Wide (Office)"
        let n = DisplayNames.names([r, l, other])
        #expect(n == [2: "Example 24 left", 3: "Example 24 right", 4: "Example Wide (Office)"])
    }

    @Test("A window belongs to the display with the largest part of it")
    func displayForWindow() {
        let all = [builtIn, left, right, wide]
        #expect(DisplayNames.display(for: CGRect(x: 1400, y: 100, width: 400, height: 300), in: all)?.id == 3)
        #expect(DisplayNames.display(for: CGRect(x: 100, y: -500, width: 400, height: 300), in: all)?.id == 4)
        #expect(DisplayNames.display(for: CGRect(x: 9000, y: 9000, width: 10, height: 10), in: all) == nil)
    }

    @Test("Cards carry title, display and minimized state; notes follow the permissions")
    func content() {
        let windows = [
            PreviewWindow(pid: 1, windowId: 5, axIndex: 0, title: "Inbox", frame: CGRect(x: 10, y: 40, width: 600, height: 400),
                          isMinimized: false, isOnScreen: true),
            PreviewWindow(pid: 1, windowId: 6, axIndex: nil, title: "Draft", frame: CGRect(x: 1600, y: 0, width: 600, height: 400),
                          isMinimized: true, isOnScreen: false),
        ]
        let c = PreviewContent.build(windows: windows, displays: [builtIn, left, right], other: nil,
                                     screenRecording: false, accessibility: true)
        #expect(c.cards.map(\.detail) == ["built-in", "Example 24 right · minimized"])
        #expect(c.cards.map(\.hasActions) == [true, false])
        #expect(c.notes == [.screenRecordingNeeded])
        #expect(!c.isEmpty)
    }

    @Test("The other-workspace entry shows only with a count; it alone keeps the panel")
    func otherWorkspace() {
        let none = PreviewContent.build(windows: [], displays: [], other: OtherWorkspaceWindows(count: 0, workspaceName: "Personal"),
                                        screenRecording: true, accessibility: true)
        #expect(none.isEmpty)
        let two = PreviewContent.build(windows: [], displays: [], other: OtherWorkspaceWindows(count: 2, workspaceName: "Personal"),
                                       screenRecording: true, accessibility: true)
        #expect(two.other?.count == 2 && !two.isEmpty)
    }

    @Test("Layout: mock sizes for few cards, smaller cards then scrolling for many")
    func layout() {
        let three = WindowPreviewLayout.layout(cards: 3, notes: 0, screenWidth: 1512)
        #expect(three.cardWidth == 150 && three.imageHeight == 86)
        let expected: CGFloat = 3 * 150 + 2 * 8 + 16
        #expect(three.panelSize.width == expected)
        let ten = WindowPreviewLayout.layout(cards: 10, notes: 1, screenWidth: 1512)
        #expect(ten.cardWidth < 150 && ten.cardWidth >= WindowPreviewLayout.minCardWidth)
        #expect(ten.panelSize.width <= 1512 - 16)
        #expect(ten.contentWidth <= ten.panelSize.width - 16)
        #expect(ten.panelSize.height == three.panelSize.height - (86 - ten.imageHeight) + WindowPreviewLayout.noteHeight)
        let twenty = WindowPreviewLayout.layout(cards: 20, notes: 0, screenWidth: 1512)
        #expect(twenty.cardWidth == WindowPreviewLayout.minCardWidth)
        #expect(twenty.contentWidth > twenty.panelSize.width - 16)
    }

    @Test("The panel is centered over the item and kept inside the display")
    func origin() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let size = CGSize(width: 500, height: 140)
        #expect(WindowPreviewLayout.origin(panelSize: size, anchorMidX: 700, dockTop: 70, screen: screen) == CGPoint(x: 450, y: 78))
        #expect(WindowPreviewLayout.origin(panelSize: size, anchorMidX: 30, dockTop: 70, screen: screen).x == 8)
        let rightmost: CGFloat = 1512 - 500 - 8
        #expect(WindowPreviewLayout.origin(panelSize: size, anchorMidX: 1500, dockTop: 70, screen: screen).x == rightmost)
    }

    @Test("Capture size keeps the window's aspect inside the image box")
    func captureSize() {
        let box = CGSize(width: 148, height: 84)
        #expect(WindowPreviewLayout.captureSize(window: CGSize(width: 1600, height: 900), box: box, scale: 2)
                == CGSize(width: 296, height: 167))
        #expect(WindowPreviewLayout.captureSize(window: CGSize(width: 400, height: 800), box: box, scale: 2)
                == CGSize(width: 84, height: 168))
    }
}

@Suite("Preview gate, click and visible cards")
struct PreviewDecisionTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 2_000_000)

    @Test("Images follow the preflight; a refusal turns them off for 60 s, then one retry")
    func gate() {
        var g = ScreenRecordingGate()
        #expect(g.allows(preflight: true, now: t0))
        #expect(!g.allows(preflight: false, now: t0))
        g.refused(at: t0)
        #expect(!g.allows(preflight: true, now: t0.addingTimeInterval(59)))
        #expect(g.allows(preflight: true, now: t0.addingTimeInterval(60)))
        #expect(!g.allows(preflight: false, now: t0.addingTimeInterval(60)))
        g.captured()
        #expect(g.allows(preflight: true, now: t0.addingTimeInterval(61)))
    }

    @Test("A click shows or keeps the picker for several windows, activates for one or none")
    func click() {
        #expect(PreviewClick.decide(pickerOpenForItem: false, windowCount: 3) == .showPicker)
        #expect(PreviewClick.decide(pickerOpenForItem: true, windowCount: 3) == .keepPicker)
        #expect(PreviewClick.decide(pickerOpenForItem: true, windowCount: 1) == .activate)
        #expect(PreviewClick.decide(pickerOpenForItem: false, windowCount: 0) == .activate)
    }

    @Test("Only cards inside the visible width are captured")
    func visible() {
        #expect(WindowPreviewLayout.visibleCards(count: 20, cardWidth: 110, offset: 0, viewWidth: 1480) == 0..<13)
        #expect(WindowPreviewLayout.visibleCards(count: 20, cardWidth: 110, offset: 118, viewWidth: 236) == 1..<3)
        #expect(WindowPreviewLayout.visibleCards(count: 20, cardWidth: 110, offset: 111, viewWidth: 236) == 1..<3)
        #expect(WindowPreviewLayout.visibleCards(count: 3, cardWidth: 150, offset: 0, viewWidth: 466) == 0..<3)
        #expect(WindowPreviewLayout.visibleCards(count: 0, cardWidth: 150, offset: 0, viewWidth: 466).isEmpty)
    }
}
