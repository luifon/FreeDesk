import AppKit
import FreeDeskCore

/// The panel of an app group: a small window above the Dock, over the
/// group's tile, with the group's name and all its apps.
///
/// The apps behave as in the Dock: the same item views with click, the
/// window picker, hover previews and the right-click menu; an app with a
/// widget tile (`dock.appWidgets`) shows its tile, with the tile's click and
/// double click. The name is a text field; Return or leaving the field
/// renames the group.
///
/// Drag: a press on an app that moves `DockArrange.dragThreshold` points
/// lifts it. Released in the panel, the app moves inside the group;
/// released on the Dock, it goes onto an app (a new group), onto a group
/// (it joins that group) or between items (it leaves the group, at that
/// place); released anywhere else, it leaves the group and follows the
/// group in the Dock. A group left with one app becomes that app and the
/// panel closes.
///
/// A click outside the panel and its tile, Escape, or a workspace switch
/// closes it.
@MainActor
final class DockGroupPanel: NSObject, NSTextFieldDelegate {
    private weak var controller: DockController?
    private let window = GroupPanelWindow()
    private let content = GroupPanelContentView()
    private let nameField = GroupNameField()
    private var groupId: String?
    private weak var anchor: NSView?
    private var memberViews: [(id: String, ref: AppRef?, view: NSView)] = []
    private var localMonitor: Any?
    private var globalMonitor: Any?

    private struct Press { let index: Int; let start: NSPoint }
    private struct Drag {
        let index: Int
        let image: DragImageWindow
        let grabOffset: NSPoint
    }
    private var press: Press?
    private var drag: Drag?

    static let padding: CGFloat = 10
    static let headerHeight: CGFloat = 22
    static let columns = 5
    /// Space between the panel's bottom edge and the Dock's top edge.
    static let dockGap: CGFloat = 8

    init(controller: DockController) {
        self.controller = controller
        super.init()
        window.contentView = content
        window.initialFirstResponder = nil
        window.autorecalculatesKeyViewLoop = false
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.focusRingType = .none
        nameField.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        nameField.textColor = DockStyle.ink
        nameField.alignment = .center
        nameField.isEditable = true
        nameField.isSelectable = true
        nameField.delegate = self
        nameField.toolTip = "Click to rename the group"
        nameField.cell?.lineBreakMode = .byTruncatingTail
        content.addSubview(nameField)
    }

    var isOpen: Bool { window.isVisible }

    /// Opens the group's panel, or closes it when it is open for that group.
    func toggle(groupId: String, anchor: NSView) {
        if isOpen, self.groupId == groupId { close() } else { show(groupId: groupId, anchor: anchor) }
    }

    func show(groupId: String, anchor: NSView, editName: Bool = false) {
        guard controller?.groupEntry(groupId) != nil else { return }
        if self.groupId != groupId { close() }
        self.groupId = groupId
        self.anchor = anchor
        if let w = anchor.window { controller?.previews.dismiss(anchoredIn: w) }
        rebuild()
        window.orderFrontRegardless()
        // The name field is edited only on a click or "Rename…"; it is not
        // focused when the panel opens.
        if !editName { window.makeFirstResponder(nil) }
        startMonitors()
        if editName {
            window.makeKey()
            window.makeFirstResponder(nameField)
            nameField.currentEditor()?.selectAll(nil)
        }
    }

    func close() {
        guard groupId != nil || window.isVisible else { return }
        cancelDrag()
        if let editor = nameField.currentEditor(), window.firstResponder === editor { commitName() }
        window.orderOut(nil)
        for m in memberViews where m.view.superview === content { m.view.removeFromSuperview() }
        memberViews = []
        groupId = nil
        anchor = nil
        stopMonitors()
    }

    /// The Dock's content changed: show the group's new apps, or close when
    /// the group is gone.
    func contentChanged() {
        guard isOpen, drag == nil else { return }
        rebuild()
    }

    // MARK: layout

    private func rebuild() {
        guard let controller, let groupId, let group = controller.groupEntry(groupId), let anchor,
              let dock = controller.dock(containing: anchor) else {
            close()
            return
        }
        if nameField.currentEditor() == nil { nameField.stringValue = group.group.name }
        let views = group.members.map { member -> (String, AppRef?, NSView) in
            (member.id, DockConfigEdits.appRef(for: member), controller.appView(member, in: dock, workspaceId: controller.activeWorkspaceId))
        }
        let keep = Set(views.map { ObjectIdentifier($0.2) })
        for m in memberViews where !keep.contains(ObjectIdentifier(m.view)) && m.view.superview === content {
            m.view.removeFromSuperview()
        }
        memberViews = views.map { (id: $0.0, ref: $0.1, view: $0.2) }

        // Rows of up to `columns` items, left to right, top to bottom.
        let gap = DockMetrics.gap, pad = Self.padding
        let rowHeight = DockMetrics.appItemHeight
        var rows: [[Int]] = [[]]
        var rowWidth: CGFloat = 0
        let maxRowWidth = CGFloat(Self.columns) * DockMetrics.appItemWidth + CGFloat(Self.columns - 1) * gap
        for (i, m) in memberViews.enumerated() {
            let w = width(of: m.view)
            if !rows[rows.count - 1].isEmpty, rowWidth + gap + w > maxRowWidth + 0.5 {
                rows.append([])
                rowWidth = 0
            }
            rowWidth += (rows[rows.count - 1].isEmpty ? 0 : gap) + w
            rows[rows.count - 1].append(i)
        }
        let widths = rows.map { r in r.map { width(of: memberViews[$0].view) }.reduce(0, +) + gap * CGFloat(max(0, r.count - 1)) }
        let innerWidth = max(widths.max() ?? 0, 2 * DockMetrics.appItemWidth + gap)
        let size = NSSize(width: innerWidth + 2 * pad,
                          height: pad + Self.headerHeight + 4 + CGFloat(rows.count) * rowHeight + pad)
        for (r, row) in rows.enumerated() {
            var x = pad + (innerWidth - widths[r]) / 2
            let top = pad + Self.headerHeight + 4 + CGFloat(r) * rowHeight
            for i in row {
                let view = memberViews[i].view
                let w = width(of: view)
                let h = view is DockItemView ? DockMetrics.appItemHeight : DockMetrics.itemSize
                let yOffset = view is DockItemView ? 0 : DockMetrics.itemTop
                // `content` is flipped: y grows downward.
                view.frame = NSRect(x: x, y: top + yOffset, width: w, height: h)
                if view.superview !== content { content.addSubview(view) }
                x += w + gap
            }
        }
        nameField.frame = NSRect(x: pad, y: pad, width: innerWidth, height: Self.headerHeight)

        // Above the tile, centered on it, inside the display.
        let tile = anchor.window?.convertToScreen(anchor.convert(anchor.bounds, to: nil)) ?? .zero
        let dockTop = anchor.window?.frame.maxY ?? tile.maxY
        let screen = anchor.window?.screen?.frame ?? NSScreen.main?.frame ?? .zero
        var x = (tile.midX - size.width / 2).rounded()
        x = min(max(x, screen.minX + DockMetrics.sideMargin), screen.maxX - DockMetrics.sideMargin - size.width)
        window.setFrame(NSRect(x: x, y: dockTop + Self.dockGap, width: size.width, height: size.height), display: true)
        for case let item as PointerHoverSyncing in content.subviews { item.syncHoverWithPointer() }
    }

    private func width(of view: NSView) -> CGFloat {
        view is DockItemView ? DockMetrics.appItemWidth : view.frame.width
    }

    // MARK: name

    func controlTextDidEndEditing(_ obj: Notification) { commitName() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            if let groupId, let g = controller?.groupEntry(groupId) { nameField.stringValue = g.group.name }
            window.makeFirstResponder(nil)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            window.makeFirstResponder(nil)
            return true
        }
        return false
    }

    private func commitName() {
        guard let groupId, let controller else { return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            nameField.stringValue = controller.groupEntry(groupId)?.group.name ?? ""
            return
        }
        controller.renameGroup(groupId, to: name)
    }

    // MARK: events

    private func startMonitors() {
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                                                       .rightMouseDown, .keyDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.localEvent(event) ?? event }
            }
        }
        if globalMonitor == nil {
            // A click in another app closes the panel.
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
    }

    private func stopMonitors() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    /// Returns the event to deliver it, or `nil` to keep it from the views
    /// (the moves and the release of a drag).
    private func localEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown:
            if event.keyCode == 53, nameField.currentEditor() == nil { close(); return nil }
            return event
        case .leftMouseDown, .rightMouseDown:
            press = nil
            if event.window !== window {
                // A click on the group's own tile toggles the panel there; a
                // click anywhere else in FreeDesk closes it.
                let onTile = anchor.map { a in event.window === a.window
                    && a.bounds.contains(a.convert(event.locationInWindow, from: nil)) } ?? false
                if !onTile { close() }
                return event
            }
            if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
                let p = content.convert(event.locationInWindow, from: nil)
                if let i = memberViews.firstIndex(where: { $0.view.frame.contains(p) }) {
                    press = Press(index: i, start: event.locationInWindow)
                }
            }
            return event
        case .leftMouseDragged:
            if drag != nil {
                updateDrag()
                return nil
            }
            guard let press, event.window === window else { return event }
            guard DockArrange.isDrag(from: press.start, to: event.locationInWindow) else { return event }
            beginDrag(press)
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

    private func beginDrag(_ press: Press) {
        self.press = nil
        guard memberViews.indices.contains(press.index) else { return }
        let view = memberViews[press.index].view
        (view as? DockControlView)?.cancelPress()
        (view as? WidgetTileView)?.cancelPress()
        (view as? DockItemView)?.isDragging = true
        controller?.previews.dismiss(anchoredIn: window)
        let image = DragImageWindow(view: view)
        let viewScreen = window.convertToScreen(view.convert(view.bounds, to: nil))
        let start = window.convertPoint(toScreen: press.start)
        drag = Drag(index: press.index, image: image,
                    grabOffset: NSPoint(x: start.x - viewScreen.minX, y: start.y - viewScreen.minY))
        view.alphaValue = 0.3
        image.orderFrontRegardless()
        NSCursor.closedHand.set()
        updateDrag()
    }

    private func updateDrag() {
        guard let d = drag else { return }
        let p = NSEvent.mouseLocation
        d.image.setFrameOrigin(NSPoint(x: p.x - d.grabOffset.x, y: p.y - d.grabOffset.y))
        NSCursor.closedHand.set()
        for bar in controller?.bars ?? [] { _ = bar.externalDrag(at: p) }
    }

    private func endDrag() {
        guard let d = drag, let groupId, let controller else { cancelDrag(); return }
        let p = NSEvent.mouseLocation
        var destination: DockArrange.Destination?
        if window.frame.contains(p) {
            destination = .group(id: groupId, at: insertIndex(at: window.convertPoint(fromScreen: p), moving: d.index))
        } else {
            for bar in controller.bars {
                if let dest = bar.externalDrag(at: p) { destination = dest; break }
            }
            if destination == nil, let index = controller.rowIndex(ofGroup: groupId) {
                destination = .position(index + 1)
            }
        }
        let member = memberViews.indices.contains(d.index) ? memberViews[d.index] : nil
        cancelDrag()
        guard let destination, let ref = member?.ref else { return }
        _ = controller.drop(id: member?.id ?? "", source: .member(groupId: groupId, app: ref), destination: destination)
    }

    private func cancelDrag() {
        guard let d = drag else { return }
        drag = nil
        d.image.orderOut(nil)
        for bar in controller?.bars ?? [] { bar.endExternalDrag() }
        if memberViews.indices.contains(d.index) {
            let view = memberViews[d.index].view
            view.alphaValue = 1
            (view as? DockItemView)?.isDragging = false
        }
        NSCursor.arrow.set()
    }

    /// The position among the other apps of the panel at which a dragged
    /// app lands: the number of other apps whose middle comes before the
    /// point in reading order (rows top to bottom, left to right).
    private func insertIndex(at windowPoint: NSPoint, moving index: Int) -> Int {
        let p = content.convert(windowPoint, from: nil)
        var n = 0
        for (i, m) in memberViews.enumerated() where i != index {
            let f = m.view.frame
            let rowAbove = f.maxY <= p.y
            let sameRowBefore = f.minY <= p.y && p.y < f.maxY && f.midX < p.x
            if rowAbove || sameRowBefore { n += 1 }
        }
        return n
    }
}

extension DockController {
    /// The row index of a group's tile in the current content.
    func rowIndex(ofGroup groupId: String) -> Int? {
        groupEntry(groupId).flatMap { g in currentItems.firstIndex { $0.id == g.id } }
    }
}

/// The group panel's window: borderless, above the Dock, on every Space.
/// It becomes key only for the name field and never activates FreeDesk.
final class GroupPanelWindow: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// FreeDesk is not the active app, so its menu bar does not handle ⌘A,
    /// ⌘C, ⌘V, ⌘X and ⌘Z for the name field; the panel sends them to the
    /// field's editor itself.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        let action: Selector?
        switch key {
        case "a": action = #selector(NSText.selectAll(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "v": action = #selector(NSText.paste(_:))
        case "x": action = #selector(NSText.cut(_:))
        case "z": action = Selector(("undo:"))
        default: action = nil
        }
        if let action, NSApp.sendAction(action, to: firstResponder, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// The group's name in the panel. Editing starts with the whole name
/// selected, so typing replaces it (as renaming in Finder).
final class GroupNameField: NSTextField {
    /// Set when the field became first responder; the window does that for
    /// the clicked view before it sends the click.
    private var justFocused = false

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { justFocused = true }
        return became
    }

    /// The click that starts editing selects the whole name; later clicks
    /// place the caret as usual.
    override func mouseDown(with event: NSEvent) {
        if justFocused, let editor = currentEditor() {
            justFocused = false
            editor.selectAll(nil)
            return
        }
        justFocused = false
        super.mouseDown(with: event)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
}

/// The panel's background: the Dock bar's color and border, rounded.
final class GroupPanelContentView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = DockStyle.bar.cgColor
        layer?.cornerRadius = 14
        layer?.borderWidth = DockMetrics.borderWidth
        layer?.borderColor = DockStyle.barBorder.cgColor
        layer?.masksToBounds = false
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A picture of a dragged view that follows the pointer.
final class DragImageWindow: NSPanel {
    init(view: NSView) {
        let size = view.bounds.size
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        let imageView = NSImageView(frame: NSRect(origin: .zero, size: size))
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: size)
            image.addRepresentation(rep)
            imageView.image = image
        }
        contentView = imageView
    }
}
