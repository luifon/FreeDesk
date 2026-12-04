import AppKit
@preconcurrency import ApplicationServices
import FreeDeskCore

/// Splits an app's windows between the current workspace and the other
/// workspaces. The workspaces part (P5) sets
/// `WindowPreviewSources.workspaces`; until then every window is shown and
/// there is no "other workspace" entry.
@MainActor
protocol WindowPreviewWorkspaceProvider: AnyObject {
    func previewSplit(app: DockAppEntry, windows: [PreviewWindow]) -> (shown: [PreviewWindow], other: OtherWorkspaceWindows?)
    /// The other workspaces (id, name) for a card's "Move to" menu.
    func moveTargets() -> [(id: String, name: String)]
    /// Moves one window to another workspace.
    func move(window: WindowKey, to workspace: String)
}

@MainActor
enum WindowPreviewSources {
    static weak var workspaces: WindowPreviewWorkspaceProvider?
}

/// Window previews on hover over a Dock app item (plan part P4).
///
/// - The pointer rests on a running app's item for 300 ms: the panel opens
///   above it with one card per window of the app (current Space and
///   minimized windows). Moving to another item while the panel is open
///   switches after 120 ms.
/// - A click on an item whose app has several windows opens the panel at
///   once (or keeps it open) instead of bringing every window forward; with
///   one window or none, the click brings the app forward and closes the
///   panel (`PreviewClick`).
/// - The pointer leaves the item and the panel: the panel closes after
///   250 ms.
/// - Images: captured when the panel opens, only for the cards inside the
///   panel's visible width (more when the row scrolls), only when the
///   stored image is older than 2 seconds, at most 4 at a time. One capture
///   batch runs at a time: a new opening, a change of item or closing the
///   panel cancels the running batch, and a cancelled or older batch writes
///   nothing.
/// - Screen Recording (`ScreenRecordingGate`): read on every opening. While
///   it is off, no stored image is shown and the stored images are deleted;
///   a capture that finishes after it went off is dropped. After macOS
///   refuses a capture, images are off for 60 seconds, then tried again.
/// - Accessibility listing runs on its own queue with a 1-second budget;
///   card actions (raise, close, minimize) run on another queue, so a slow
///   listing does not delay them.
/// - A click anywhere else in FreeDesk, a sideways scroll of the Dock, or the
///   Dock that holds the panel's item hiding (full screen, auto-hide,
///   display removed) closes the panel. After a click that brought an app
///   forward, its preview opens again only after the pointer leaves and
///   comes back.
@MainActor
final class WindowPreviewController {
    /// Returns the current Dock entry for an id.
    var entry: (String) -> DockAppEntry? = { _ in nil }

    private let panel = WindowPreviewPanel()
    /// Accessibility listing (with a total budget per listing).
    private let listQueue = DispatchQueue(label: "dev.freedesk.previews.list")
    /// Card actions on other apps' windows.
    private let actionQueue = DispatchQueue(label: "dev.freedesk.previews.actions")
    private var cache = ThumbnailCache<CGImage>()
    private var gate = ScreenRecordingGate()
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var visibleWork: DispatchWorkItem?
    /// The item under the pointer.
    private var hovered: (id: String, anchor: NSView)?
    /// The item whose panel is shown.
    private var shownId: String?
    private weak var shownAnchor: NSView?
    private var panelHovered = false
    /// An item that was clicked: no preview until the pointer leaves it.
    private var suppressedId: String?
    /// Increases with every listing and every close; older answers and
    /// captures are dropped.
    private var generation = 0
    private var listed: [ListedWindow] = []
    private var content = PreviewContent(cards: [], other: nil, notes: [])
    private var layout: WindowPreviewLayout.Result?
    private var captureTask: Task<Void, Never>?
    /// Card clicks are ignored until this time: the cards under the pointer
    /// just changed (a window closed or was minimized), so a second click
    /// of the same gesture must not act on another window.
    private var actionsBlockedUntil = Date.distantPast
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    init() {
        panel.root.onPointerEnter = { [weak self] in
            self?.panelHovered = true
            self?.closeWork?.cancel()
        }
        panel.root.onPointerExit = { [weak self] in
            self?.panelHovered = false
            self?.scheduleClose()
        }
        panel.root.onRowScroll = { [weak self] in self?.scheduleVisibleCapture() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window !== self.panel else { return }
                // A left click on the item whose panel is open is decided by
                // the click itself (keep the picker or bring the app forward).
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
                   let anchor = self.shownAnchor, self.panel.isVisible, event.window === anchor.window,
                   anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) { return }
                self.dismiss(suppressHovered: true)
            }
            return event
        }
        observers.append(NotificationCenter.default.addObserver(forName: DockWidgetSlots.dockDidScroll, object: nil, queue: .main) { [weak self] note in
            let row = note.object as? NSView
            MainActor.assumeIsolated {
                guard let self else { return }
                // Only the Dock that holds the panel's item.
                if let row, let anchorWindow = self.shownAnchor?.window, row.window !== anchorWindow { return }
                self.dismiss(suppressHovered: false)
            }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.cache.removeAll(pid: pid) }
        })
    }

    // MARK: hover

    /// Called by the Dock item (or app widget tile) when the pointer enters
    /// or leaves it.
    func pointer(inside: Bool, entryId: String, anchor: NSView) {
        if inside {
            hovered = (entryId, anchor)
            closeWork?.cancel()
            guard suppressedId != entryId else { return }
            if panel.isVisible && shownId == entryId && shownAnchor === anchor { return }
            scheduleOpen(entryId: entryId, anchor: anchor, delay: panel.isVisible ? 0.12 : 0.3)
        } else {
            if hovered?.id == entryId && hovered?.anchor === anchor { hovered = nil }
            if suppressedId == entryId { suppressedId = nil }
            openWork?.cancel()
            scheduleClose()
        }
    }

    private func scheduleOpen(entryId: String, anchor: NSView, delay: TimeInterval, onFewWindows: (() -> Void)? = nil) {
        openWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.open(entryId: entryId, anchor: anchor, onFewWindows: onFewWindows) }
        }
        openWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// A left click on a running app's item. `activate` brings the app
    /// forward; it runs when the app has one window or none.
    func click(entryId: String, anchor: NSView, activate: @escaping () -> Void) {
        let open = panel.isVisible && shownId == entryId && shownAnchor === anchor
        if open {
            switch PreviewClick.decide(pickerOpenForItem: true, windowCount: content.cards.count) {
            case .keepPicker: return
            default:
                dismiss(suppressHovered: true)
                activate()
            }
            return
        }
        // Not open: list now; the listing decides.
        suppressedId = nil
        hovered = (entryId, anchor)
        closeWork?.cancel()
        scheduleOpen(entryId: entryId, anchor: anchor, delay: 0) { [weak self] in
            self?.dismiss(suppressHovered: true)
            activate()
        }
    }

    private func scheduleClose() {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.panelHovered else { return }
                if let h = self.hovered, h.id == self.shownId, h.anchor === self.shownAnchor { return }
                self.hide()
            }
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// The pointer is on the open panel (an auto-hidden Dock stays shown).
    var isPointerInPanel: Bool { panel.isVisible && panel.frame.contains(NSEvent.mouseLocation) }

    /// Closes the panel now.
    func dismiss(suppressHovered: Bool) {
        openWork?.cancel()
        closeWork?.cancel()
        if suppressHovered, let h = hovered { suppressedId = h.id }
        hide()
    }

    /// Closes the panel when its item is in `window` (a Dock that hides or
    /// goes away), and forgets a hovered item there.
    func dismiss(anchoredIn window: NSWindow) {
        if hovered?.anchor.window === window {
            hovered = nil
            openWork?.cancel()
        }
        if let anchor = shownAnchor, anchor.window === window || anchor.window == nil { dismiss(suppressHovered: false) }
    }

    /// The Dock rebuilt its content: close the panel when its entry is gone
    /// or stopped, and forget images of quit apps.
    func dockChanged(runningPids: Set<pid_t>) {
        cache.retain(pids: runningPids)
        if let id = shownId, entry(id)?.isRunning != true { hide() }
    }

    private func hide() {
        generation += 1
        captureTask?.cancel()
        captureTask = nil
        visibleWork?.cancel()
        shownId = nil
        shownAnchor = nil
        panelHovered = false
        listed = []
        content = PreviewContent(cards: [], other: nil, notes: [])
        layout = nil
        if panel.isVisible { panel.orderOut(nil) }
        // Drop the cards' image layers with the panel.
        panel.root.clear()
    }

    // MARK: listing and showing

    private func open(entryId: String, anchor: NSView, onFewWindows: (() -> Void)?) {
        guard hovered?.id == entryId, hovered?.anchor === anchor, let app = entry(entryId), app.isRunning,
              anchor.window?.isVisible == true else { return }
        generation += 1
        let g = generation
        let pids = app.pids
        let label = app.label
        listQueue.async {
            let listing = WindowLister.list(pids: pids, fallbackTitle: label)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, g == self.generation else { return }
                    if let onFewWindows {
                        // A click: several windows → picker; otherwise bring the app forward.
                        let count = self.shownWindows(app: app, listing: listing).windows.count
                        if PreviewClick.decide(pickerOpenForItem: false, windowCount: count) == .activate {
                            onFewWindows()
                            return
                        }
                    } else {
                        // The pointer left before the list was ready.
                        guard self.hovered?.id == entryId || (self.shownId == entryId && self.panelHovered) else { return }
                    }
                    self.present(app: app, anchor: anchor, listing: listing)
                }
            }
        }
    }

    /// Lists the shown entry's windows again (after close or minimize) and
    /// updates the panel in place.
    private func relist(after delay: TimeInterval) {
        guard let id = shownId, let anchor = shownAnchor else { return }
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, g == self.generation, self.shownId == id, let app = self.entry(id), app.isRunning else { return }
            self.generation += 1
            let g2 = self.generation
            let pids = app.pids
            let label = app.label
            self.listQueue.async {
                let listing = WindowLister.list(pids: pids, fallbackTitle: label)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, g2 == self.generation, self.shownId == id else { return }
                        self.present(app: app, anchor: anchor, listing: listing)
                    }
                }
            }
        }
    }

    /// Current permission. When it is off, every stored image is deleted.
    private func screenRecordingNow() -> Bool {
        let allowed = gate.allows(preflight: WindowThumbnailer.screenRecordingGranted, now: Date())
        if !allowed, cache.count > 0 {
            cache.removeAll()
            freedeskLog("previews: Screen Recording is off; stored window images deleted")
        }
        return allowed
    }

    /// The windows the panel shows (the workspace split applied) and the
    /// other-workspace count.
    private func shownWindows(app: DockAppEntry, listing: WindowLister.Listing) -> (windows: [ListedWindow], other: OtherWorkspaceWindows?) {
        guard let provider = WindowPreviewSources.workspaces else { return (listing.windows, nil) }
        let split = provider.previewSplit(app: app, windows: listing.windows.map(\.window))
        return (listing.windows.filter { split.shown.contains($0.window) }, split.other)
    }

    private func present(app: DockAppEntry, anchor: NSView, listing: WindowLister.Listing) {
        guard let dockWindow = anchor.window, dockWindow.isVisible, let screen = dockWindow.screen else { hide(); return }
        let now = Date()
        for pid in app.pids {
            cache.update(pid: pid, windows: listing.windows.map(\.window).filter { $0.pid == pid }, now: now)
        }
        let (listedWindows, other) = shownWindows(app: app, listing: listing)
        let recording = screenRecordingNow()
        let built = PreviewContent.build(windows: listedWindows.map(\.window), displays: Self.displays(), other: other,
                                         screenRecording: recording, accessibility: listing.accessibility)
        guard !built.isEmpty else { hide(); return }

        let cardCount = built.cards.count + (built.other == nil ? 0 : 1)
        let newLayout = WindowPreviewLayout.layout(cards: cardCount, notes: built.notes.count, screenWidth: screen.frame.width)
        let images = built.cards.map { imageState(for: $0.window, recording: recording, now: now) }
        // Same panel updated in place under the pointer.
        let updateUnderPointer = panel.isVisible && shownId == app.id && shownAnchor === anchor && isPointerInPanel
        if shownId != app.id || shownAnchor !== anchor {
            // Another item: its capture batch replaces the old one.
            captureTask?.cancel()
            captureTask = nil
        }
        listed = listedWindows
        content = built
        layout = newLayout
        shownId = app.id
        shownAnchor = anchor
        panel.root.show(built, images: images, layout: newLayout, actions: PreviewActions(
            select: { [weak self] i in self?.select(i) },
            close: { [weak self] i in self?.close(i) },
            minimize: { [weak self] i in self?.minimize(i) },
            openSettings: { note in
                let permission: Permission = note == .screenRecordingNeeded ? .screenRecording : .accessibility
                NSWorkspace.shared.open(permission.settingsURL)
            },
            menu: { [weak self] i, event, view in self?.showCardMenu(i, event: event, view: view) }))

        let anchorRect = dockWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        // The item's name label (`DockHoverLabel`) stays visible below the
        // panel.
        var origin = WindowPreviewLayout.origin(panelSize: newLayout.panelSize, anchorMidX: anchorRect.midX,
                                                dockTop: dockWindow.frame.maxY + DockHoverLabel.shared.reservedHeight,
                                                screen: screen.frame)
        if updateUnderPointer {
            // Keep the left edge, so the cards before the changed one stay
            // where the pointer is.
            origin.x = min(max(panel.frame.minX, screen.frame.minX + WindowPreviewLayout.screenMargin),
                           screen.frame.maxX - newLayout.panelSize.width - WindowPreviewLayout.screenMargin)
            actionsBlockedUntil = Date().addingTimeInterval(0.5)
        }
        panel.setFrame(NSRect(origin: origin, size: newLayout.panelSize), display: true)
        panel.orderFrontRegardless()

        if recording { captureVisible() }
    }

    private func imageState(for w: PreviewWindow, recording: Bool, now: Date) -> PreviewImageState {
        if !recording { return .text("no image: Screen Recording off") }
        if let key = w.cacheKey, let image = cache.image(for: key, now: now) { return .image(image) }
        if w.isMinimized { return .text("no image saved before it was minimized") }
        if w.windowId == nil || !w.isOnScreen { return .text("no image") }
        return .text("capturing")
    }

    private func scheduleVisibleCapture() {
        visibleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.captureVisible() } }
        visibleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Captures the visible cards' windows that are on screen and have no
    /// image newer than the cache's `freshFor`. Replaces a running batch.
    private func captureVisible() {
        guard panel.isVisible, let layout, let screen = panel.screen ?? shownAnchor?.window?.screen,
              screenRecordingNow() else { return }
        let now = Date()
        let box = CGSize(width: layout.cardWidth - 2, height: layout.imageHeight - 2)
        let scale = screen.backingScaleFactor
        let visible = WindowPreviewLayout.visibleCards(count: content.cards.count, cardWidth: layout.cardWidth,
                                                       offset: panel.root.rowOffset, viewWidth: panel.root.rowViewWidth)
        var requests: [WindowThumbnailer.Request] = []
        for i in visible {
            let w = content.cards[i].window
            guard let key = w.cacheKey, w.isOnScreen, !w.isMinimized, !cache.isFresh(key, now: now) else { continue }
            requests.append(.init(windowId: key.windowId,
                                  pixelSize: WindowPreviewLayout.captureSize(window: w.frame?.size ?? box, box: box, scale: scale)))
        }
        guard !requests.isEmpty else { return }
        captureTask?.cancel()
        let g = generation
        let pidById = Dictionary(content.cards.compactMap { c in c.window.windowId.map { ($0, c.window.pid) } },
                                 uniquingKeysWith: { a, _ in a })
        captureTask = Task { [weak self] in
            let result = await WindowThumbnailer.capture(requests)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self, !Task.isCancelled, g == self.generation else { return }
                self.captureFinished(result, requests: requests, pidById: pidById)
            }
        }
    }

    /// Applies a capture batch that is still current.
    private func captureFinished(_ result: Result<[UInt32: CGImage], WindowThumbnailer.Failure>,
                                 requests: [WindowThumbnailer.Request], pidById: [UInt32: Int32]) {
        captureTask = nil
        switch result {
        case .success(let images):
            // Screen Recording may have gone off while the batch ran.
            guard screenRecordingNow() else { relist(after: 0); return }
            if !images.isEmpty { gate.captured() }
            let now = Date()
            for (id, image) in images {
                guard let pid = pidById[id] else { continue }
                cache.store(image, for: WindowKey(pid: pid, windowId: id), now: now)
            }
            for (i, card) in content.cards.enumerated() {
                guard let id = card.window.windowId, requests.contains(where: { $0.windowId == id }) else { continue }
                if let image = images[id] {
                    panel.root.setImage(.image(image), at: i)
                } else if card.window.cacheKey.flatMap({ cache.entries[$0] }) == nil {
                    panel.root.setImage(.text("no image"), at: i)
                }
            }
        case .failure(.permission):
            freedeskLog("previews: macOS refused the window capture (Screen Recording); images off for 60 seconds")
            gate.refused(at: Date())
            cache.removeAll()
            relist(after: 0)
        case .failure(.other(let message)):
            freedeskLog("previews: capture failed: \(message)")
            for (i, card) in content.cards.enumerated()
            where card.window.cacheKey.flatMap({ cache.entries[$0] }) == nil {
                panel.root.setImage(.text("no image"), at: i)
            }
        }
    }

    private static func displays() -> [PreviewDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = DockController.displayId(screen) else { return nil }
            return PreviewDisplay(id: id, name: screen.localizedName, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                  frame: ScreenCoordinates.toAX(screen.frame))
        }
    }

    // MARK: card actions

    private func listedWindow(_ i: Int) -> ListedWindow? {
        guard Date() >= actionsBlockedUntil, content.cards.indices.contains(i) else { return nil }
        let w = content.cards[i].window
        return listed.first { $0.window == w }
    }

    private func select(_ i: Int) {
        guard let l = listedWindow(i) else { return }
        dismiss(suppressHovered: true)
        let pid = l.window.pid
        if let element = l.element {
            actionQueue.async { WindowActions.bringForward(element, pid: pid) }
        } else {
            DockController.bringForward(pid)
        }
    }

    private func close(_ i: Int) {
        guard let l = listedWindow(i), let element = l.element else { return }
        actionQueue.async {
            if !WindowActions.close(element) { freedeskLog("previews: the window has no close button that answers") }
        }
        relist(after: 0.4)
    }

    /// Right-click on a card: "Move to <workspace>" for each other
    /// workspace (P5). The moved window is minimized and the panel updates.
    private func showCardMenu(_ i: Int, event: NSEvent, view: NSView) {
        guard let provider = WindowPreviewSources.workspaces, content.cards.indices.contains(i),
              let id = content.cards[i].window.windowId else { return }
        let key = WindowKey(pid: content.cards[i].window.pid, windowId: id)
        let targets = provider.moveTargets()
        guard !targets.isEmpty else { return }
        let menu = NSMenu()
        for target in targets {
            menu.addItem(ClosureMenuItem(title: "Move to \(target.name)") { [weak self] in
                provider.move(window: key, to: target.id)
                self?.relist(after: 0.7)
            })
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func minimize(_ i: Int) {
        guard let l = listedWindow(i), let element = l.element else { return }
        if let key = l.window.cacheKey { cache.markMinimized(key) }
        actionQueue.async {
            if !WindowActions.setMinimized(element, true) { freedeskLog("previews: the app refused to minimize the window") }
        }
        // The minimize animation takes about half a second.
        relist(after: 0.7)
    }
}

/// Reports pointer entry and exit over a view that FreeDesk does not own
/// (an app widget tile from the widget host), through a tracking area added
/// to that view.
final class HoverRelay: NSResponder {
    private let onChange: (Bool) -> Void
    private weak var view: NSView?
    private var area: NSTrackingArea?

    init(view: NSView, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        self.view = view
        super.init()
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        view.addTrackingArea(area)
        self.area = area
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let area { view?.removeTrackingArea(area) }
    }

    override func mouseEntered(with event: NSEvent) { onChange(true) }
    override func mouseExited(with event: NSEvent) { onChange(false) }
}
