import AppKit
import FreeDeskCore

/// One element of a Dock row, ready to lay out.
struct DockRowElement {
    enum Kind { case view(NSView), separator }
    let id: String
    let kind: Kind
    let width: CGFloat
}

/// The Dock bar: the rounded background and border, and the row of items
/// inside a horizontal scroll view.
///
/// When the row is wider than the bar (the bar is at most the display width
/// minus 16 points), the row scrolls sideways: a two-finger sideways swipe,
/// a vertical swipe or a mouse wheel all move it (`DockScroll`). A fade
/// shows on each edge past which items are hidden.
///
/// At rest the Dock never shows an item cut at an edge: when the scrolling
/// stops (and after every relayout) the offset snaps to the nearest item
/// boundary (`DockScroll.restingOffset`) and an item that still crosses an
/// edge is hidden until the next scroll (`DockScroll.cutItems`).
final class DockBarView: NSView {
    let scrollView = DockScrollView()
    private let row = DockRowDocumentView()
    private let fadeMask = CAGradientLayer()
    private(set) var contentWidth: CGFloat = 0
    /// Right-click on the bar outside every item.
    var onBackgroundRightClick: ((NSEvent) -> Void)?
    var onScroll: (() -> Void)?
    /// The pointer entered or left the bar (auto-hide).
    var onPointerEnter: (() -> Void)?
    var onPointerExit: (() -> Void)?
    private var hoverArea: NSTrackingArea?
    /// Fires when no scroll event came for `restDelay` (mouse wheels send no
    /// end phase).
    private var restTimer: Timer?
    private static let restDelay: TimeInterval = 0.25
    /// Items hidden because they cross an edge at rest.
    private var cutViews: [NSView] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = DockStyle.bar.cgColor
        layer?.cornerRadius = DockMetrics.cornerRadius
        layer?.borderWidth = DockMetrics.borderWidth
        layer?.borderColor = DockStyle.barBorder.cgColor
        layer?.masksToBounds = true

        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = row
        scrollView.wantsLayer = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.onScrollEvent = { [weak self] event in self?.scrollEvent(event) }
        addSubview(scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { onPointerEnter?() }
    override func mouseExited(with event: NSEvent) { onPointerExit?() }

    override func layout() {
        super.layout()
        let inset = DockMetrics.borderWidth
        let frame = bounds.insetBy(dx: inset, dy: inset)
        let resized = scrollView.frame.size != frame.size
        scrollView.frame = frame
        updateFade()
        if resized { settle(animated: false) }
    }

    /// Replaces the row's elements. Views that stay keep their state; the
    /// scroll position stays.
    func setElements(_ elements: [DockRowElement]) {
        let slots: [DockSlot] = elements.map {
            switch $0.kind {
            case .view: return .item(id: $0.id, width: $0.width)
            case .separator: return .separator
            }
        }
        let (xs, width) = DockLayout.positions(slots)
        contentWidth = width
        let innerHeight = DockMetrics.height - 2 * DockMetrics.borderWidth
        let rowWidth = width - 2 * DockMetrics.borderWidth

        var keep = Set<ObjectIdentifier>()
        var separators = row.subviews.compactMap { $0 as? DockSeparatorView }
        for (element, x) in zip(elements, xs) {
            let view: NSView
            switch element.kind {
            case .view(let v):
                view = v
            case .separator:
                view = separators.popLast() ?? DockSeparatorView()
            }
            keep.insert(ObjectIdentifier(view))
            let height = view is DockSeparatorView ? 42 : DockMetricsApp.itemSize
            view.frame = NSRect(x: x - DockMetrics.borderWidth, y: ((innerHeight - height) / 2).rounded(),
                                width: element.width, height: height)
            if view.superview !== row { row.addSubview(view) }
        }
        for v in row.subviews where !keep.contains(ObjectIdentifier(v)) { v.removeFromSuperview() }
        let offset = scrollView.contentView.bounds.origin.x
        row.frame = NSRect(x: 0, y: 0, width: rowWidth, height: innerHeight)
        scrollTo(offset)
        settle(animated: false)
        updateFade()
        syncItemHover()
    }

    var scrollOffset: CGFloat { scrollView.contentView.bounds.origin.x }

    func scrollTo(_ x: CGFloat) {
        let maxOffset = max(0, row.frame.width - scrollView.contentView.bounds.width)
        scrollView.contentView.scroll(to: NSPoint(x: min(maxOffset, max(0, x)), y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Scrolls so the view is fully visible (for example a tile whose panel
    /// opens).
    func reveal(_ view: NSView) {
        let target = DockScroll.reveal(itemMinX: view.frame.minX, itemMaxX: view.frame.maxX, current: scrollOffset,
                                       viewWidth: scrollView.contentView.bounds.width, contentWidth: row.frame.width)
        if target != scrollOffset { scrollTo(target) }
        hideCutItems()
    }

    /// The items of the row (separators excluded), left to right.
    private var itemViews: [NSView] {
        row.subviews.filter { !($0 is DockSeparatorView) }.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// A scroll event arrived: show every item while the row moves, and
    /// settle when the gesture (with its momentum) ends or, for a mouse
    /// wheel, when no event came for `restDelay`.
    private func scrollEvent(_ event: NSEvent) {
        showCutItems()
        restTimer?.invalidate()
        restTimer = nil
        let gestureEnded = event.momentumPhase == .ended || event.momentumPhase == .cancelled
            || (event.momentumPhase == [] && (event.phase == .ended || event.phase == .cancelled))
        if gestureEnded { settle(animated: true); return }
        // Fingers on the trackpad (`.began`, `.changed`, `.stationary`) or a
        // momentum in progress: the end phase settles. A mouse wheel has no
        // phase: settle after the pause.
        if event.phase == [] && event.momentumPhase == [] {
            restTimer = Timer.scheduledTimer(withTimeInterval: Self.restDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.settle(animated: true) }
            }
        }
    }

    /// Snaps the offset to the nearest item boundary and hides an item that
    /// still crosses an edge.
    private func settle(animated: Bool) {
        restTimer?.invalidate()
        restTimer = nil
        let viewWidth = scrollView.contentView.bounds.width
        guard viewWidth > 0 else { return }
        let target = DockScroll.restingOffset(current: scrollOffset, itemMinXs: itemViews.map(\.frame.minX),
                                              contentWidth: row.frame.width, viewWidth: viewWidth)
        if abs(target - scrollOffset) > 0.5 {
            if animated {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.15
                    scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: target, y: 0))
                }, completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
                        self.hideCutItems()
                    }
                })
                return
            }
            scrollTo(target)
        }
        hideCutItems()
    }

    private func hideCutItems() {
        showCutItems()
        let views = itemViews
        let cut = DockScroll.cutItems(views.map { (minX: $0.frame.minX, maxX: $0.frame.maxX) }, offset: scrollOffset,
                                      viewWidth: scrollView.contentView.bounds.width)
        cutViews = zip(views, cut).filter(\.1).map(\.0)
        for v in cutViews { v.isHidden = true }
        syncItemHover()
    }

    private func showCutItems() {
        for v in cutViews { v.isHidden = false }
        cutViews = []
    }

    @objc private func scrolled() {
        updateFade()
        onScroll?()
        NotificationCenter.default.post(name: DockWidgetSlots.dockDidScroll, object: row)
        syncItemHover()
    }

    /// The items moved under a pointer that may not have moved; AppKit sends
    /// no enter or exit events for that (`PointerHoverSyncing`).
    private func syncItemHover() {
        for case let item as PointerHoverSyncing in row.subviews { item.syncHoverWithPointer() }
    }

    private func updateFade() {
        let width = scrollView.bounds.width
        let edges = DockScroll.fadedEdges(offset: scrollOffset, contentWidth: row.frame.width, viewWidth: width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guard (edges.left || edges.right), width > 0 else {
            scrollView.layer?.mask = nil
            CATransaction.commit()
            return
        }
        let f = DockMetrics.fadeWidth / width
        let clear = NSColor.clear.cgColor, solid = NSColor.black.cgColor
        fadeMask.frame = scrollView.bounds
        fadeMask.colors = [edges.left ? clear : solid, solid, solid, edges.right ? clear : solid]
        fadeMask.locations = [0, NSNumber(value: Double(f)), NSNumber(value: Double(1 - f)), 1]
        scrollView.layer?.mask = fadeMask
        CATransaction.commit()
    }

    override func rightMouseDown(with event: NSEvent) { onBackgroundRightClick?(event) }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { onBackgroundRightClick?(event) }
    }
}

/// The row inside the scroll view.
final class DockRowDocumentView: NSView {
    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) { superview?.superview?.superview?.rightMouseDown(with: event) }
}

/// A scroll view that turns every scroll gesture into sideways movement.
final class DockScrollView: NSScrollView {
    /// Every scroll event, also one that does not move the row (the bar
    /// uses the phases to find when scrolling stops).
    var onScrollEvent: ((NSEvent) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onScrollEvent?(event)
        guard let row = documentView else { return }
        let current = contentView.bounds.origin.x
        let next = DockScroll.offset(current: current, contentWidth: row.frame.width,
                                     viewWidth: contentView.bounds.width,
                                     deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                                     precise: event.hasPreciseScrollingDeltas)
        guard next != current else { return }
        contentView.scroll(to: NSPoint(x: next, y: 0))
        reflectScrolledClipView(contentView)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
