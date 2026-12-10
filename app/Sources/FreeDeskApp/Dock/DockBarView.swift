import AppKit
import FreeDeskCore

/// One element of a Dock row, ready to lay out. Elements are the items of
/// `DockContent.items`, in the same order.
struct DockRowElement {
    let id: String
    let view: NSView
    let width: CGFloat
    /// An app (it can be dropped onto an app or a group).
    var isApp = false
    /// An app or a group: an app dropped onto it makes or joins a group.
    var acceptsApps = false
}

/// The Dock bar: the rounded background and border, and the row of items
/// inside a horizontal scroll view.
///
/// When the row fits, the bar is exactly as wide as the row. When it does
/// not fit (the bar is at most the display width minus 16 points), the bar
/// is as wide as the display allows and the row scrolls sideways: a
/// two-finger sideways swipe, a vertical swipe or a mouse wheel all move it
/// (`DockScroll`). A fade shows on each edge past which items are.
///
/// At rest no item is cut at an edge and no end of the bar is empty. When
/// no scroll event came for `restDelay` (fingers lifted, momentum ended),
/// and after every relayout, the offset moves to the next item boundary in
/// the direction of travel since the last rest (`DockScroll.restingOffset`;
/// the row's two ends are rest positions, so every item, the last one
/// included, can be scrolled into full view). Then the items that are fully
/// inside the bar share the space left over in their gaps, and the items
/// past the edges are hidden (`DockScroll.restLayout`). The next scroll
/// event puts every item back at its normal place.
///
/// Drag to arrange: a press on an item that moves `DockArrange.dragThreshold`
/// points becomes a drag. The item follows the pointer along the whole row
/// (apps, groups, widget tiles, folders and links in one list), the other
/// items move aside to show where it will land, and near an edge the row
/// scrolls. A dragged app whose center is over the middle of another app
/// or a group (`DockArrange.ontoTarget`) drops onto it: that item shows
/// the drop border and the others stay. On release `onDrop` saves the
/// change. A press without movement stays a click.
///
/// An app dragged from a group's panel uses `externalDrag(at:)`: the bar
/// shows the drop border on an app or group, or a marker where the app
/// will be inserted.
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
    /// A drag started (the Dock closes window previews).
    var onDragBegan: (() -> Void)?
    /// A drag ended: element `id` at `source` dropped at `destination`
    /// (indices of the row's elements). Returns true when the change was
    /// saved; the bar then keeps a moved item at its new place until the
    /// new row arrives, otherwise it puts the item back.
    var onDrop: ((_ id: String, _ source: DockArrange.Source, _ destination: DockArrange.Destination) -> Bool)?
    private var hoverArea: NSTrackingArea?
    /// Fires when no scroll event came for `restDelay`.
    private var restTimer: Timer?
    private static let restDelay: TimeInterval = 0.25
    /// The offset of the last rest; the direction of travel is measured
    /// from it.
    private var restOffset: CGFloat = 0
    /// Scroll events came since the last rest; a relayout then does not
    /// move the row.
    private var isScrolling = false

    /// The elements of the row, in order, and each element's view.
    private var elements: [DockRowElement] = []
    private var elementViews: [NSView] = []
    /// The x of each row view without the rest layout.
    private var normalX: [ObjectIdentifier: CGFloat] = [:]
    /// The rest layout is applied (`applyRestLayout`).
    private var restLayoutApplied = false
    /// Elements that arrived during a drag; applied when it ends.
    private var deferredElements: [DockRowElement]?

    private struct Press {
        let element: Int
        let start: NSPoint
    }
    private struct Drag {
        let element: Int
        let widths: [CGFloat]
        let startX: CGFloat
        let grabOffset: CGFloat
        var target: Int
        /// The element the dragged app drops onto, if any.
        var onto: Int?
    }
    /// The element that shows the drop border during an external drag.
    private var externalOnto: Int?
    private let insertMarker = DockInsertMarker()
    private var press: Press?
    private var drag: Drag?
    private var mouseMonitor: Any?
    private var autoScrollTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = DockStyle.bar.cgColor
        layer?.cornerRadius = DockMetrics.cornerRadius
        // The bar sits on the display's bottom edge: rounded top corners,
        // square bottom corners (the view is not flipped, so max y is the
        // top).
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, mouseMonitor == nil {
            // A local monitor sees the press before the item does, so a
            // drag works the same over app items and widget tiles.
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.mouseEvent(event) ?? event }
            }
        } else if window == nil, let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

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

    /// A tile at the right end of the bar, outside the scrolling row and
    /// outside drag to arrange: the "+ widget" tile that opens the widget
    /// picker. It stays visible while the row scrolls.
    var trailing: NSView? {
        didSet {
            guard trailing !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let trailing { addSubview(trailing) }
            needsLayout = true
        }
    }

    /// The width the trailing tile adds to the bar: the tile and the
    /// padding after it (the row's own end padding separates it from the
    /// last item).
    private var trailingArea: CGFloat {
        trailing.map { $0.frame.width + DockMetrics.horizontalPadding } ?? 0
    }

    override func layout() {
        super.layout()
        let inset = DockMetrics.borderWidth
        var frame = bounds.insetBy(dx: inset, dy: inset)
        frame.size.width = max(0, frame.width - trailingArea)
        if let trailing {
            let innerHeight = DockMetrics.height - 2 * DockMetrics.borderWidth
            trailing.frame = NSRect(x: frame.maxX, y: inset + innerHeight - DockMetrics.itemTop - DockMetrics.itemSize,
                                    width: trailing.frame.width, height: DockMetrics.itemSize)
        }
        let resized = scrollView.frame.size != frame.size
        scrollView.frame = frame
        updateFade()
        if resized { settle(animated: false) }
    }

    /// Replaces the row's elements. Views that stay keep their state; the
    /// scroll position stays. During a drag the new elements wait until the
    /// drag ends.
    func setElements(_ elements: [DockRowElement]) {
        if drag != nil {
            deferredElements = elements
            return
        }
        let slots: [DockSlot] = elements.map { .item(id: $0.id, width: $0.width) }
        let (xs, width) = DockLayout.positions(slots)
        contentWidth = width + trailingArea
        let innerHeight = DockMetrics.height - 2 * DockMetrics.borderWidth
        let rowWidth = width - 2 * DockMetrics.borderWidth

        clearRestLayout(animated: false)
        var keep = Set<ObjectIdentifier>()
        var views: [NSView] = []
        normalX = [:]
        for (element, x) in zip(elements, xs) {
            let view = element.view
            keep.insert(ObjectIdentifier(view))
            views.append(view)
            let rowX = x - DockMetrics.borderWidth
            normalX[ObjectIdentifier(view)] = rowX
            view.frame = NSRect(origin: NSPoint(x: rowX, y: Self.rowY(of: view, innerHeight: innerHeight)),
                                size: NSSize(width: element.width, height: Self.rowHeight(of: view)))
            if view.superview !== row { row.addSubview(view) }
        }
        for v in row.subviews where !keep.contains(ObjectIdentifier(v)) { v.removeFromSuperview() }
        self.elements = elements
        elementViews = views
        let offset = scrollView.contentView.bounds.origin.x
        row.frame = NSRect(x: 0, y: 0, width: rowWidth, height: innerHeight)
        scrollTo(offset)
        settle(animated: false)
        updateFade()
        syncItemHover()
    }

    /// Height of a row view: an app, folder or link item spans the inner
    /// height (icon and running dot), a widget tile is `itemSize` high.
    private static func rowHeight(of view: NSView) -> CGFloat {
        if view is DockItemView { return DockMetrics.appItemHeight }
        return DockMetrics.itemSize
    }

    /// The y position in the (not flipped) row: icons and tiles share the
    /// top `DockMetrics.itemTop`; separators are centered.
    private static func rowY(of view: NSView, innerHeight: CGFloat) -> CGFloat {
        if view is DockItemView { return 0 }
        return innerHeight - DockMetrics.itemTop - DockMetrics.itemSize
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
        guard drag == nil else { return }
        let minX = normalX[ObjectIdentifier(view)] ?? view.frame.minX
        let target = DockScroll.reveal(itemMinX: minX, itemMaxX: minX + view.frame.width, current: scrollOffset,
                                       viewWidth: scrollView.contentView.bounds.width, contentWidth: row.frame.width)
        if target != scrollOffset {
            clearRestLayout(animated: false)
            scrollTo(target)
        }
        restOffset = scrollOffset
        applyRestLayout(animated: false)
    }

    /// The left edges of the items without the rest layout, left to right.
    private var itemMinXs: [CGFloat] {
        elementViews.compactMap { normalX[ObjectIdentifier($0)] }.sorted()
    }

    // MARK: scrolling and rest

    /// A scroll event arrived: every item goes back to its normal place
    /// while the row moves, and the row settles when no scroll event came
    /// for `restDelay`. While fingers are on the trackpad (`.mayBegin`,
    /// `.began`, `.changed`, `.stationary`) no rest is scheduled; the lift
    /// (`.ended`), every momentum event and every mouse-wheel step schedule
    /// it again.
    private func scrollEvent(_ event: NSEvent) {
        clearRestLayout(animated: true)
        isScrolling = true
        restTimer?.invalidate()
        restTimer = nil
        let fingersDown: NSEvent.Phase = [.mayBegin, .began, .changed, .stationary]
        if event.momentumPhase == [] && !event.phase.intersection(fingersDown).isEmpty { return }
        restTimer = Timer.scheduledTimer(withTimeInterval: Self.restDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle(animated: true) }
        }
    }

    /// Moves the offset to the rest position (`DockScroll.restingOffset`)
    /// and applies the rest layout. A relayout during a scroll does not
    /// settle; the rest timer does. Nothing settles during a drag.
    private func settle(animated: Bool) {
        guard drag == nil else { return }
        if !animated && isScrolling { return }
        restTimer?.invalidate()
        restTimer = nil
        isScrolling = false
        let viewWidth = scrollView.contentView.bounds.width
        guard viewWidth > 0 else { return }
        let target = DockScroll.restingOffset(current: scrollOffset, previous: restOffset, itemMinXs: itemMinXs,
                                              contentWidth: row.frame.width, viewWidth: viewWidth)
        restOffset = target
        if abs(target - scrollOffset) > 0.5 {
            if animated {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.15
                    scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: target, y: 0))
                }, completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.isScrolling else { return }
                        self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
                        self.applyRestLayout(animated: true)
                    }
                })
                return
            }
            scrollTo(target)
        }
        applyRestLayout(animated: animated)
    }

    /// Spreads the fully visible views over the bar and hides the views
    /// past the edges (`DockScroll.restLayout`).
    private func applyRestLayout(animated: Bool) {
        guard drag == nil, !elementViews.isEmpty else { return }
        let viewWidth = scrollView.contentView.bounds.width
        guard viewWidth > 0 else { return }
        let slots = elementViews.map { (minX: normalX[ObjectIdentifier($0)] ?? $0.frame.minX, width: $0.frame.width) }
        let layout = DockScroll.restLayout(slots: slots, offset: scrollOffset, viewWidth: viewWidth)
        restLayoutApplied = true
        move(elementViews, to: layout.minXs, animated: animated)
        for (view, shown) in zip(elementViews, layout.shown) { view.isHidden = !shown }
        NotificationCenter.default.post(name: DockWidgetSlots.dockDidScroll, object: row)
        syncItemHover()
    }

    /// Puts every view back at its normal place and shows it.
    private func clearRestLayout(animated: Bool) {
        guard restLayoutApplied else { return }
        restLayoutApplied = false
        for view in elementViews { view.isHidden = false }
        move(elementViews, to: elementViews.map { normalX[ObjectIdentifier($0)] ?? $0.frame.minX }, animated: animated)
        NotificationCenter.default.post(name: DockWidgetSlots.dockDidScroll, object: row)
    }

    private func move(_ views: [NSView], to xs: [CGFloat], animated: Bool) {
        let changes = zip(views, xs).filter { abs($0.0.frame.minX - $0.1) > 0.25 }
        guard !changes.isEmpty else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                for (view, x) in changes { view.animator().setFrameOrigin(NSPoint(x: x, y: view.frame.minY)) }
            }
        } else {
            for (view, x) in changes { view.setFrameOrigin(NSPoint(x: x, y: view.frame.minY)) }
        }
    }

    @objc private func scrolled() {
        updateFade()
        onScroll?()
        NotificationCenter.default.post(name: DockWidgetSlots.dockDidScroll, object: row)
        if drag != nil, let window { updateDrag(pointer: window.mouseLocationOutsideOfEventStream) }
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

    // MARK: drag to arrange

    /// Returns the event to deliver it, or `nil` to keep it from the items
    /// (the moves and the release of a drag).
    private func mouseEvent(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window else { return event }
        switch event.type {
        case .leftMouseDown:
            press = nil
            guard drag == nil, !event.modifierFlags.contains(.control) else { return event }
            let p = row.convert(event.locationInWindow, from: nil)
            if let i = elements.indices.first(where: { !elementViews[$0].isHidden && elementViews[$0].frame.contains(p) }) {
                press = Press(element: i, start: event.locationInWindow)
            }
            return event
        case .leftMouseDragged:
            if drag != nil {
                updateDrag(pointer: event.locationInWindow)
                return nil
            }
            guard let press else { return event }
            guard DockArrange.isDrag(from: press.start, to: event.locationInWindow) else { return event }
            beginDrag(press, pointer: event.locationInWindow)
            return nil
        case .leftMouseUp:
            press = nil
            guard drag != nil else { return event }
            endDrag()
            return nil
        default:
            return event
        }
    }

    private func beginDrag(_ press: Press, pointer: NSPoint) {
        self.press = nil
        guard elements.indices.contains(press.element), let first = elementViews.first else { return }
        restTimer?.invalidate()
        restTimer = nil
        isScrolling = false
        clearRestLayout(animated: false)
        let view = elementViews[press.element]
        let startRowX = row.convert(press.start, from: nil).x
        drag = Drag(element: press.element, widths: elementViews.map { $0.frame.width },
                    startX: normalX[ObjectIdentifier(first)] ?? first.frame.minX,
                    grabOffset: startRowX - view.frame.minX, target: press.element)
        (view as? DockControlView)?.cancelPress()
        (view as? WidgetTileView)?.cancelPress()
        (view as? DockItemView)?.isDragging = true
        // Draw the dragged view above its neighbors: last in the subview
        // order (a sort keeps the view in its window, so no view sees a
        // window change).
        row.sortSubviews({ a, b, context in
            let dragged = Unmanaged<NSView>.fromOpaque(context!).takeUnretainedValue()
            if a === dragged { return .orderedDescending }
            if b === dragged { return .orderedAscending }
            return .orderedSame
        }, context: Unmanaged.passUnretained(view).toOpaque())
        onDragBegan?()
        NSCursor.closedHand.set()
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoScroll() }
        }
        updateDrag(pointer: pointer)
    }

    /// Moves the dragged view under the pointer (inside the row) and the
    /// other views to the places they take if the item lands at the current
    /// target. A dragged app over the middle of an app or a group drops onto
    /// it; the other views then stay where they are.
    private func updateDrag(pointer: NSPoint) {
        guard var d = drag else { return }
        let view = elementViews[d.element]
        let rowX = row.convert(pointer, from: nil).x
        let range = DockArrange.dragRange(widths: d.widths, dragged: d.element, startX: d.startX)
        let minX = min(range.upperBound, max(range.lowerBound, rowX - d.grabOffset))
        view.setFrameOrigin(NSPoint(x: minX, y: view.frame.minY))
        let centerX = minX + view.frame.width / 2
        NSCursor.closedHand.set()
        let candidates = elements[d.element].isApp ? Set(elements.indices.filter { elements[$0].acceptsApps }) : []
        let step = DockArrange.dragStep(widths: d.widths, dragged: d.element, target: d.target, centerX: centerX,
                                        startX: d.startX, candidates: candidates)
        if step.onto != d.onto {
            if let old = d.onto { (elementViews[old] as? DockItemView)?.isDropTarget = false }
            if let new = step.onto { (elementViews[new] as? DockItemView)?.isDropTarget = true }
            d.onto = step.onto
            drag = d
        }
        let target = step.target
        guard target != d.target else { return }
        d.target = target
        drag = d
        let xs = DockArrange.positions(widths: d.widths, order: DockArrange.order(count: d.widths.count, moving: d.element, to: target),
                                       startX: d.startX)
        let others = elementViews.indices.filter { $0 != d.element }
        move(others.map { elementViews[$0] }, to: others.map { xs[$0] }, animated: true)
    }

    /// Scrolls the row while the pointer is within the fade width of an
    /// edge of the bar, faster nearer the edge.
    private func autoScroll() {
        guard drag != nil, let window else { autoScrollTimer?.invalidate(); return }
        let x = convert(window.mouseLocationOutsideOfEventStream, from: nil).x
        let zone = DockMetrics.fadeWidth, maxStep: CGFloat = 12
        var step: CGFloat = 0
        if x < zone { step = -maxStep * min(1, (zone - x) / zone) }
        else if x > bounds.width - zone { step = maxStep * min(1, (x - (bounds.width - zone)) / zone) }
        guard step != 0 else { return }
        let before = scrollOffset
        scrollTo(before + step)
    }

    private func endDrag() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        guard let d = drag else { return }
        let view = elementViews[d.element]
        drag = nil
        (view as? DockItemView)?.isDragging = false
        var reordered = elements
        var saved = false
        if let onto = d.onto {
            (elementViews[onto] as? DockItemView)?.isDropTarget = false
            saved = onDrop?(elements[d.element].id, .row(d.element), .onto(onto)) ?? false
            // The dropped app leaves the row with the next row from the
            // configuration; until then it shows at its old place.
        } else if d.target != d.element {
            saved = onDrop?(elements[d.element].id, .row(d.element), .position(d.target)) ?? false
            if saved {
                let order = DockArrange.order(count: elements.count, moving: d.element, to: d.target)
                reordered = order.map { elements[$0] }
            }
        }
        // Elements that arrived during the drag: without a saved change they
        // are the current row. After a save the configuration change brings
        // a new row soon; until then the row shows the saved order.
        if let deferred = deferredElements {
            deferredElements = nil
            if !saved { reordered = deferred }
        }
        restOffset = scrollOffset
        setElements(reordered)
        settle(animated: true)
        syncItemHover()
        (view.isPointerInside ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    // MARK: drag from a group's panel

    /// The drop at a screen point for an app dragged from a group's panel:
    /// onto the app or group under the point's middle zone, or a position
    /// in the row; `nil` when the point is not over the bar. Shows the drop
    /// border or the insert marker.
    func externalDrag(at screenPoint: NSPoint) -> DockArrange.Destination? {
        guard let window, drag == nil, window.frame.insetBy(dx: 0, dy: -8).contains(screenPoint) else {
            endExternalDrag()
            return nil
        }
        let x = row.convert(window.convertPoint(fromScreen: screenPoint), from: nil).x
        var onto: Int?
        for i in elements.indices where elements[i].acceptsApps && !elementViews[i].isHidden {
            let f = elementViews[i].frame
            if abs(x - f.midX) <= f.width * DockArrange.ontoZone / 2 { onto = i; break }
        }
        if onto != externalOnto {
            if let old = externalOnto, elementViews.indices.contains(old) { (elementViews[old] as? DockItemView)?.isDropTarget = false }
            if let new = onto { (elementViews[new] as? DockItemView)?.isDropTarget = true }
            externalOnto = onto
        }
        if let onto {
            insertMarker.removeFromSuperview()
            return .onto(onto)
        }
        let index = elementViews.filter { !$0.isHidden && $0.frame.midX < x }.count
        let visible = elementViews.filter { !$0.isHidden }
        let markerX: CGFloat
        if index == 0 { markerX = (visible.first?.frame.minX ?? 0) - DockMetrics.gap / 2 }
        else if index >= visible.count { markerX = (visible.last?.frame.maxX ?? 0) + DockMetrics.gap / 2 }
        else { markerX = (visible[index - 1].frame.maxX + visible[index].frame.minX) / 2 }
        let h = DockMetrics.separatorHeight
        insertMarker.frame = NSRect(x: markerX - 1, y: ((row.bounds.height - h) / 2).rounded(), width: 2, height: h)
        if insertMarker.superview !== row { row.addSubview(insertMarker) }
        // Row positions count hidden items too.
        let rowIndex = index < visible.count ? (elementViews.firstIndex(of: visible[index]) ?? elementViews.count) : elementViews.count
        return .position(rowIndex)
    }

    /// Removes the drop border and the insert marker.
    func endExternalDrag() {
        if let old = externalOnto, elementViews.indices.contains(old) { (elementViews[old] as? DockItemView)?.isDropTarget = false }
        externalOnto = nil
        insertMarker.removeFromSuperview()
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
