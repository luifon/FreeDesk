import AppKit
import Combine
import FreeDeskCore

/// A built-in widget that does work only while a Dock shows it (for example
/// timers that read system values). The host calls `setInUse` when the first
/// tile of the widget enters a window and when the last one leaves.
@MainActor
protocol UsageAwareWidget: AnyObject {
    func setInUse(_ inUse: Bool)
}

/// The widget tiles of the Dock and their panels.
///
/// The Dock (P3) asks the host for one `WidgetTileView` per widget slot and
/// places it in its row; the host keeps the tile's content current, decides
/// what a click does (`TileClickMachine`), and opens the panel above the
/// tile. The panel follows the tile while the Dock row scrolls, and closes on
/// a click outside it or on Esc.
@MainActor
final class WidgetHost {
    private let library: WidgetLibrary
    private var machine = TileClickMachine()
    private var tiles: [ObjectIdentifier: WeakTile] = [:]
    private var panel: WidgetPanelWindow?
    private var subscription: AnyCancellable?
    private var workspaceObservers: [NSObjectProtocol] = []

    private struct WeakTile { weak var view: WidgetTileView? }
    /// How an app tile brings its app forward; set by the Dock. Without it
    /// the host uses `NSWorkspace`.
    private var activators: [ObjectIdentifier: () -> Void] = [:]
    /// Called when the width of a tile that is already in a Dock row
    /// changes (the Dock lays its row out again). A new tile gets its width
    /// before the Dock places it and does not trigger this.
    var onTileWidthChanged: (() -> Void)?
    /// One width notice per run loop pass, however many tiles changed.
    private var widthChangePending = false

    /// Built-in widgets (`WidgetRegistry`), made when a tile first asks for
    /// one, and their subscriptions.
    private var builtIns: [String: BuiltInWidgetProvider] = [:]
    private var builtInSubscriptions: [String: AnyCancellable] = [:]
    private var builtInConfig: (config: FreeDeskConfig, mock: Bool)?
    /// One use update per run loop pass, however many tiles moved.
    private var useUpdatePending = false

    init(library: WidgetLibrary) {
        self.library = library
        subscription = library.changes.sink { [weak self] id in
            MainActor.assumeIsolated { self?.widgetChanged(id) }
        }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRunningDots() }
            })
        }
    }

    /// Gives the configuration to every built-in widget, now and to the ones
    /// made later. The first call also makes the widgets that work without a
    /// tile (`WidgetRegistry.background`).
    func configureBuiltIns(_ config: FreeDeskConfig, mock: Bool) {
        builtInConfig = (config, mock)
        for w in builtIns.values { w.configure(config, mock: mock && RunMode.usesSyntheticData(widget: w.id)) }
        for id in WidgetRegistry.background where builtIns[id] == nil { _ = builtIn(id) }
    }

    /// The built-in widget with `id`, made on first use; `nil` when no W
    /// part registered it.
    func builtIn(_ id: String) -> BuiltInWidgetProvider? {
        if let w = builtIns[id] { return w }
        guard let make = WidgetRegistry.factories[id] else { return nil }
        let w = make()
        (w as? HostAwareWidget)?.host = self
        if let c = builtInConfig { w.configure(c.config, mock: c.mock && RunMode.usesSyntheticData(widget: id)) }
        builtIns[id] = w
        builtInSubscriptions[id] = w.tileChanged.sink { [weak self] in
            MainActor.assumeIsolated { self?.builtInChanged(id) }
        }
        return w
    }

    /// Tells each built-in widget that adopts `UsageAwareWidget` whether a
    /// tile of it is in a window, once, after the current run loop pass.
    private func scheduleUseUpdate() {
        guard !useUpdatePending else { return }
        useUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.useUpdatePending = false
                let shown = Set(self.liveTiles.filter { $0.window != nil }.map(\.widgetId))
                for (id, w) in self.builtIns {
                    (w as? UsageAwareWidget)?.setInUse(shown.contains(id))
                }
            }
        }
    }

    private func builtInChanged(_ id: String) {
        for t in liveTiles where t.widgetId == id { update(t) }
    }

    /// A tile for `widgetId`. `appBundleId` makes it an app tile: a double
    /// click brings that app forward (and starts it when it is not running).
    /// `displayId` is the display of the Dock that shows the tile; tiles of
    /// the same widget on different displays are different tiles.
    func makeTile(widgetId: String, appBundleId: String? = nil, displayId: UInt32? = nil,
                  activate: (() -> Void)? = nil,
                  showMenu: ((NSEvent, NSView, [NSMenuItem]) -> Void)? = nil) -> WidgetTileView {
        let t = WidgetTileView(widgetId: widgetId, appBundleId: appBundleId)
        t.displayId = displayId
        t.onClick = { [weak self] tile, time in self?.clicked(tile, at: time) }
        t.onRightClick = rightClickHandler(widgetId: widgetId, appMenu: showMenu)
        // A tile that leaves its window takes its open panel with it; the
        // tile stays registered in case the Dock adds it again.
        t.onRemoved = { [weak self] tile in
            guard let self, self.panel?.anchor === tile else { return }
            // The Dock can rebuild its row and ask for new tiles; the panel
            // then moves to the new tile of the same widget.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.reanchorOrClose(leaving: tile) }
            }
        }
        t.onWindowChanged = { [weak self] _ in self?.scheduleUseUpdate() }
        tiles[ObjectIdentifier(t)] = WeakTile(view: t)
        activators[ObjectIdentifier(t)] = activate
        t.face = builtIn(widgetId)?.tileFace
        update(t)   // also sets the width; the tile is not in a window yet
        return t
    }

    /// The right click of a tile: the app's menu of an app tile, with the
    /// widget's own items (`TileMenuWidget`) first; a widget tile without an
    /// app shows only the widget's items. `nil` (no menu of its own) when
    /// there is neither, so the Dock's background menu shows.
    private func rightClickHandler(widgetId: String,
                                   appMenu: ((NSEvent, NSView, [NSMenuItem]) -> Void)?) -> ((NSEvent, NSView) -> Void)? {
        let hasItems = builtIn(widgetId) is TileMenuWidget
        guard appMenu != nil || hasItems else { return nil }
        return { [weak self] event, view in
            let items = (self?.builtIn(widgetId) as? TileMenuWidget)?.tileMenuItems() ?? []
            if let appMenu {
                appMenu(event, view, items)
            } else if !items.isEmpty {
                let menu = NSMenu()
                menu.autoenablesItems = false
                for item in items { menu.addItem(item) }
                NSMenu.popUpContextMenu(menu, with: event, for: view)
            }
        }
    }

    /// Writes a change to `config.json` through the app's merging save
    /// (`AppConfig.save`); set by the app delegate. A built-in widget calls
    /// it for a switch of its own (the Spotify lyrics mode).
    var editConfig: ((_ change: (FreeDeskConfig) -> FreeDeskConfig) -> Void)?

    private func reanchorOrClose(leaving old: WidgetTileView) {
        guard let p = panel, p.anchor === old || p.anchor == nil else { return }
        if old.window != nil { return }   // added again
        if let replacement = liveTiles.first(where: { $0 !== old && key($0) == key(old) && $0.window != nil }) {
            replacement.isOpen = true
            p.moveAnchor(to: replacement)
        } else {
            freedeskLog("widgets: the tile of the open panel left the Dock; panel closed")
            closePanel()
        }
    }

    /// True for a configured file-fed widget whose surfaces include the
    /// Dock, and for a registered built-in widget.
    func servesDock(_ widgetId: String) -> Bool {
        library.widget(widgetId)?.surfaces.contains(.dock) == true || WidgetRegistry.has(widgetId)
    }

    /// The Dock removed `tile` from its row.
    func tileRemoved(_ tile: WidgetTileView) {
        scheduleUseUpdate()
        tiles[ObjectIdentifier(tile)] = nil
        activators[ObjectIdentifier(tile)] = nil
        if panel?.anchor === tile { closePanel() }
    }

    private var liveTiles: [WidgetTileView] {
        tiles = tiles.filter { $0.value.view != nil }
        activators = activators.filter { tiles[$0.key] != nil }
        return tiles.values.compactMap(\.view)
    }

    private func update(_ t: WidgetTileView) {
        if let face = t.face {
            t.toolTip = face.toolTip
            t.needsDisplay = true
        } else {
            updateFileTile(t)
        }
        if let bundle = t.appBundleId {
            t.isAppRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
        }
        t.isOpen = machine.openTile == key(t)
        if abs(t.frame.width - t.preferredWidth) > 0.5 {
            t.setFrameSize(NSSize(width: t.preferredWidth, height: WidgetTileView.height))
            // Only a tile that is already in a Dock row needs a new layout.
            if t.window != nil { widthChanged() }
        }
    }

    /// Tells the Dock once, after the current run loop pass, that tile widths
    /// changed. The Dock then asks for new tiles, which are created with
    /// their final width and do not notify again.
    private func widthChanged() {
        guard !widthChangePending else { return }
        widthChangePending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.widthChangePending = false
                self.onTileWidthChanged?()
            }
        }
    }

    private func updateFileTile(_ t: WidgetTileView) {
        let state = library.states[t.widgetId]
        t.content = TileContent.of(state, widgetId: t.widgetId)
        if let d = state?.document, WidgetFreshness.isStale(d, now: Date()), let asOf = d.asOf {
            t.staleAge = WidgetFreshness.ageText(Date().timeIntervalSince(asOf))
        } else {
            t.staleAge = nil
        }
        if case .invalid(let errors)? = state {
            t.toolTip = errors.prefix(3).map(\.description).joined(separator: "\n")
        } else if case .metrics? = state?.document?.tile {
            // The tile sets its own tool tip with the cell labels.
        } else if case .item(_, let title, let detail, _)? = state?.document?.tile {
            // The tile shortens the title; the tool tip has all of it.
            t.toolTip = WidgetTileView.itemValue(title: title, detail: detail)
        } else {
            t.toolTip = nil
        }
    }

    private func updateRunningDots() {
        for t in liveTiles { update(t) }
    }

    private func widgetChanged(_ id: String) {
        for t in liveTiles where t.widgetId == id && t.face == nil { update(t) }
        if let p = panel, p.binder.widgetId == id, !WidgetRegistry.has(id) { p.refresh() }
    }

    // MARK: Clicks

    /// The machine's key for a tile: its display and its slot (app tiles by
    /// bundle id, so a widget shown both as an app tile and as a plain tile
    /// counts as two tiles; the same widget on two displays is two tiles).
    /// A tile that replaces another (the Dock rebuilt its row) has the same
    /// key, so the open panel moves to it.
    private func key(_ t: WidgetTileView) -> String {
        let slot = t.appBundleId.map { "app:\($0)" } ?? t.widgetId
        return t.displayId.map { "\($0)/\(slot)" } ?? slot
    }

    /// `time` is the mouse event's timestamp (the same clock as
    /// `systemUptime`).
    private func clicked(_ t: WidgetTileView, at time: TimeInterval) {
        (builtIns[t.widgetId] as? TileClickAware)?.tileClicked()
        let effects = machine.click(tile: key(t), hasApp: t.appBundleId != nil,
                                    at: time,
                                    doubleClickInterval: NSEvent.doubleClickInterval)
        for e in effects {
            switch e {
            case .closePanel: closePanel(notifyMachine: false)
            case .openPanel: openPanel(for: t)
            case .activateApp:
                if let a = activators[ObjectIdentifier(t)] { a() }
                else if let bundle = t.appBundleId { activateApp(bundle) }
            }
        }
        for tile in liveTiles { tile.isOpen = machine.openTile == key(tile) }
    }

    /// Opens the panel of the first tile of `widgetId`, as a click does
    /// (`FREEDESK_OPEN_WIDGET`, for screenshots). False when no tile
    /// of that widget is on screen.
    @discardableResult
    func openPanel(widgetId: String) -> Bool {
        guard let t = liveTiles.first(where: { $0.widgetId == widgetId && $0.window != nil }) else { return false }
        clicked(t, at: ProcessInfo.processInfo.systemUptime)
        return true
    }

    private func openPanel(for tile: WidgetTileView) {
        closePanel(notifyMachine: false)
        let source: WidgetPanelSource = builtIn(tile.widgetId)?.makePanel()
            ?? WidgetPanelBinder(widgetId: tile.widgetId, surface: .dock, library: library)
        let p = WidgetPanelWindow(binder: source, anchor: tile)
        p.onClose = { [weak self] in self?.panelClosedFromOutside() }
        panel = p
        p.show()
        if let delay = source.autoDismissAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak p] in
                guard let self, let p, self.panel === p else { return }
                self.closePanel()
            }
        }
    }

    private func panelClosedFromOutside() {
        panel = nil
        machine.panelClosed()
        for t in liveTiles { t.isOpen = false }
    }

    /// Closes the open panel (for example when the workspace changes).
    func closePanel() { closePanel(notifyMachine: true) }

    private func closePanel(notifyMachine: Bool) {
        let p = panel
        panel = nil
        p?.onClose = nil
        p?.dismiss()
        if notifyMachine {
            machine.panelClosed()
            for t in liveTiles { t.isOpen = false }
        }
    }

    /// Brings the app forward; starts it when it is not running.
    private func activateApp(_ bundleId: String) {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
            app.unhide()
            app.activate()
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            freedeskLog("widgets: no app with bundle id \(bundleId)")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { freedeskLog("widgets: cannot start \(bundleId): \(error.localizedDescription)") }
        }
    }
}

/// The panel above a Dock tile: the mock's header (`┌── TITLE` and the
/// header text), the content view below it.
@MainActor
final class WidgetPanelWindow: NSPanel {
    let binder: WidgetPanelSource
    weak var anchor: WidgetTileView?
    var onClose: (() -> Void)?

    private let chrome = PanelChromeView()
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var editingFreeText = false

    /// Panel width per content kind, from the approved mocks (the cards
    /// style of a list: 520).
    static func width(for view: NSView) -> CGFloat {
        switch view {
        case is RankedListPanelView: return 470
        case let list as ListPanelView: return list.style == .cards ? 520 : 460
        default: return 360
        }
    }

    static let maxHeight: CGFloat = 560

    /// The highest panel for a widget: the approved mock's panel height for
    /// the list panels (needs-me 420, agents 380), `maxHeight` for others.
    /// A longer list scrolls inside the panel.
    /// A list in the cards style is limited only by the screen: it grows
    /// with expanded cards and scrolls when it reaches the screen's top.
    static func maxHeight(widgetId: String, view: NSView) -> CGFloat {
        if let list = view as? ListPanelView, list.style == .cards { return .greatestFiniteMagnitude }
        // More rows of filter badges do not take height from the list.
        let badges = (view as? ListPanelView)?.extraFilterHeight(width: width(for: view) - PanelChromeView.padX * 2) ?? 0
        switch widgetId {
        case "needs-me": return 420 + badges
        case "agents": return 380 + badges
        default: return maxHeight + badges
        }
    }
    static let gapAboveDock: CGFloat = 12

    init(binder: WidgetPanelSource, anchor: WidgetTileView) {
        self.binder = binder
        self.anchor = anchor
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        if binder is SpotifyPanelSource { allowsToolTipsWhenApplicationIsInactive = true }
        // The panel takes keyboard focus when it opens (Esc, text fields).
        becomesKeyOnlyIfNeeded = false
        contentView = chrome
        binder.onViewReplaced = { [weak self] in self?.installContent() }
        binder.onOpenedURL = { [weak self] in self?.dismissFromInside() }
        binder.onFreeTextEditing = { [weak self] editing in self?.editingFreeText = editing }
        // A list card was expanded or collapsed.
        (binder as? WidgetPanelBinder)?.onContentHeightChanged = { [weak self] in self?.layoutPanel() }
        binder.surfaceFrame = { [weak self] in self?.frame ?? .zero }
        installContent()
    }

    override var canBecomeKey: Bool { true }

    /// Esc when the panel is the key window.
    override func cancelOperation(_ sender: Any?) {
        guard !editingFreeText else { return }
        if binder.view.handleCancel() { return }
        dismissFromInside()
    }

    /// Places the panel above another tile (the Dock replaced the tile).
    func moveAnchor(to tile: WidgetTileView) {
        anchor = tile
        stopFollowing()
        follow(tile)
        layoutPanel()
    }

    private func installContent() {
        chrome.setContent(binder.view)
        layoutPanel()
    }

    func refresh() {
        binder.refresh()
        layoutPanel()
    }

    /// The app that had keyboard focus before the panel opened.
    private var previousApp: NSRunningApplication?

    /// Shows the panel with keyboard focus, so Esc closes it and text fields
    /// (W parts) take typing. A global key monitor would need the Input
    /// Monitoring permission; taking focus needs none. The app that had focus
    /// gets it back when the panel closes.
    func show() {
        layoutPanel()
        if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current {
            previousApp = front
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        startMonitors()
    }

    /// Sizes the panel to its content and places it above the tile, inside
    /// the tile's screen.
    func layoutPanel() {
        chrome.title = binder.title
        chrome.headerRight = binder.headerRight
        chrome.drawsHeader = !binder.drawsOwnHeader
        let w: CGFloat, wanted: CGFloat
        if let size = binder.fixedSize {
            (w, wanted) = (size.width, size.height)
        } else {
            w = Self.width(for: binder.view)
            let bodyW = w - PanelChromeView.padX * 2
            wanted = PanelDrawing.dockHeaderHeight + PanelChromeView.padTop + binder.view.preferredHeight(width: bodyW) + PanelChromeView.padBottom
        }
        guard let anchor, let tileWindow = anchor.window else {
            freedeskLog("widgets: panel \(binder.widgetId): its tile is not in a window")
            return
        }
        let tileRect = tileWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = tileWindow.screen ?? NSScreen.main
        let visible = screen?.frame ?? tileRect
        let bottom = max(tileWindow.frame.maxY, tileRect.maxY) + Self.gapAboveDock
        let h = min(max(120, wanted), binder.fixedSize?.height ?? Self.maxHeight(widgetId: binder.widgetId, view: binder.view), visible.maxY - bottom - 40)
        var x = tileRect.midX - w / 2
        x = max(visible.minX + 8, min(visible.maxX - w - 8, x))
        let frame = NSRect(x: x, y: bottom, width: w, height: h)
        setFrame(frame, display: true)
        chrome.needsLayout = true
        chrome.needsDisplay = true
    }

    // MARK: Closing

    private func startMonitors() {
        // A click in another app.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // While the calendar of a date input is open, AppKit reports
                // the next click as one for another app, also when it lands
                // on the panel (it closes the calendar). A click on the panel
                // or on a window attached to it is not outside.
                if self.containsOnScreen(NSEvent.mouseLocation) { return }
                self.outsideClick(from: "another app")
            }
        }) { monitors.append(m) }
        // A click in another FreeDesk window (not the tile: the tile's own
        // click goes through the click machine).
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                if event.window === self { return event }
                if let anchor = self.anchor, event.window === anchor.window,
                   anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) { return event }
                if event.window is FeedbackPanel { return event }
                // The calendar of a date input in an inline editor is its
                // own window that AppKit attaches to the panel.
                if let w = event.window, Self.belongsToPanel(w, panel: self) { return event }
                self.outsideClick(from: event.window.map { String(describing: type(of: $0)) } ?? "no window")
                return event
            }
        }) { monitors.append(m) }
        // Esc.
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.keyCode == 53, !self.editingFreeText else { return event }
                if self.binder.view.handleCancel() { return nil }
                self.dismissFromInside()
                return nil
            }
        }) { monitors.append(m) }

        if let anchor { follow(anchor) }
    }

    /// Follows `tile` when the Dock row scrolls or the Dock moves.
    private func follow(_ tile: WidgetTileView) {
        let anchor = tile
        tile.postsFrameChangedNotifications = true
        let nc = NotificationCenter.default
        var objects: [Any] = [anchor]
        if let clip = anchor.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            objects.append(clip)
        }
        for o in objects {
            for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
                observers.append(nc.addObserver(forName: name, object: o, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.layoutPanel() }
                })
            }
        }
        observers.append(nc.addObserver(forName: Notification.Name("FreeDeskDockDidScroll"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutPanel() }
        })
        if let w = anchor.window {
            observers.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.layoutPanel() }
            })
        }
    }

    private func stopFollowing() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
    }

    /// True for a window that AppKit opened for a control of `panel` (the
    /// calendar of a date picker): a child window of the panel, or a window
    /// of a date-picker class.
    static func belongsToPanel(_ w: NSWindow, panel: NSWindow) -> Bool {
        var parent = w.parent
        while let p = parent {
            if p === panel { return true }
            parent = p.parent
        }
        return String(describing: type(of: w)).contains("DatePicker")
    }

    /// True when the screen point is on the visible panel or on a visible
    /// window attached to it (the calendar of a date input).
    private func containsOnScreen(_ p: NSPoint) -> Bool {
        guard isVisible else { return false }
        if frame.contains(p) { return true }
        return NSApp.windows.contains { w in
            w !== self && w.isVisible && w.frame.contains(p) && Self.belongsToPanel(w, panel: self)
        }
    }

    /// `source`: "another app", or the class of the FreeDesk window that got
    /// the click (in the log, to find a window that should not close it).
    private func outsideClick(from source: String) {
        guard !editingFreeText else { return }
        freedeskLog("widgets: panel \(binder.widgetId) closed by a click outside it (\(source))")
        dismissFromInside()
    }

    /// Closed by the panel itself (outside click, Esc, a URL opened).
    private func dismissFromInside() {
        let close = onClose
        dismiss()
        close?()
    }

    /// Removes the panel and its monitors.
    func dismiss() {
        binder.endReasonMode()
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        stopFollowing()
        onClose = nil
        orderOut(nil)
        // Give focus back only when FreeDesk still has it (a click in another
        // app or an opened URL already moved it).
        if NSApp.isActive, NSApp.keyWindow == nil || NSApp.keyWindow === self, let app = previousApp {
            app.activate()
        }
        previousApp = nil
    }
}

/// The panel background, border, header and content area.
final class PanelChromeView: NSView {
    static let padX: CGFloat = 10
    static let padTop: CGFloat = 8
    static let padBottom: CGFloat = 8

    var title = "" { didSet { needsDisplay = true } }
    var headerRight: String? { didSet { needsDisplay = true } }
    /// False when the content draws its own header (it then fills the
    /// panel inside the border).
    var drawsHeader = true { didSet { if drawsHeader != oldValue { needsLayout = true; needsDisplay = true } } }
    private weak var content: NSView?

    override var isFlipped: Bool { false }

    func setContent(_ view: NSView) {
        if content === view { return }
        content?.removeFromSuperview()
        addSubview(view)
        content = view
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard drawsHeader else {
            content?.frame = bounds.insetBy(dx: 1, dy: 1)
            return
        }
        content?.frame = NSRect(x: Self.padX, y: Self.padBottom, width: bounds.width - Self.padX * 2,
                                height: bounds.height - PanelDrawing.dockHeaderHeight - Self.padTop - Self.padBottom)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        Theme.bg.setFill(); path.fill()
        path.lineWidth = 1
        Theme.border2.setStroke(); path.stroke()
        if drawsHeader { PanelDrawing.dockHeader(title, right: headerRight, in: bounds) }
    }
}
