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
/// - The pointer leaves the item and the panel: the panel closes after
///   250 ms.
/// - Images: captured once when the panel opens (ScreenCaptureKit), for the
///   windows whose cached image is older than 2 seconds; kept in
///   `ThumbnailCache`. Minimized windows show their last image.
/// - A click on a card brings that window forward; the close and minimize
///   buttons act on that window and the panel updates.
/// - A click anywhere in FreeDesk's Dock, a sideways scroll of the Dock, or
///   the Dock hiding closes the panel. After a click on an item, its
///   preview opens again only after the pointer leaves and comes back.
@MainActor
final class WindowPreviewController {
    /// Returns the current Dock entry for an id.
    var entry: (String) -> DockAppEntry? = { _ in nil }

    private let panel = WindowPreviewPanel()
    private let queue = DispatchQueue(label: "dev.freedesk.previews")
    private var cache = ThumbnailCache<CGImage>()
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    /// The item under the pointer.
    private var hovered: (id: String, anchor: NSView)?
    /// The item whose panel is shown.
    private var shownId: String?
    private weak var shownAnchor: NSView?
    private var panelHovered = false
    /// An item that was clicked: no preview until the pointer leaves it.
    private var suppressedId: String?
    /// Increases with every listing; an older answer is dropped.
    private var generation = 0
    private var listed: [ListedWindow] = []
    private var content = PreviewContent(cards: [], other: nil, notes: [])
    /// macOS refused a capture although the preflight said yes; treated as
    /// "no Screen Recording" until FreeDesk restarts or the preflight
    /// changes.
    private var captureRefused = false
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
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window !== self.panel else { return }
                self.dismiss(suppressHovered: true)
            }
            return event
        }
        observers.append(NotificationCenter.default.addObserver(forName: DockWidgetSlots.dockDidScroll, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss(suppressHovered: false) }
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
            if panel.isVisible && shownId == entryId { return }
            openWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.open(entryId: entryId, anchor: anchor) }
            }
            openWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (panel.isVisible ? 0.12 : 0.3), execute: work)
        } else {
            if hovered?.id == entryId { hovered = nil }
            if suppressedId == entryId { suppressedId = nil }
            openWork?.cancel()
            scheduleClose()
        }
    }

    private func scheduleClose() {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.panelHovered else { return }
                if let h = self.hovered, h.id == self.shownId { return }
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

    /// The Dock rebuilt its content: close the panel when its entry is gone
    /// or stopped, and forget images of quit apps.
    func dockChanged(runningPids: Set<pid_t>) {
        cache.retain(pids: runningPids)
        if let id = shownId, entry(id)?.isRunning != true { hide() }
    }

    private func hide() {
        generation += 1
        shownId = nil
        shownAnchor = nil
        panelHovered = false
        listed = []
        if panel.isVisible { panel.orderOut(nil) }
    }

    // MARK: listing and showing

    private func open(entryId: String, anchor: NSView) {
        guard hovered?.id == entryId, let app = entry(entryId), app.isRunning, anchor.window != nil else { return }
        generation += 1
        let g = generation
        let pids = app.pids
        let label = app.label
        queue.async {
            let listing = WindowLister.list(pids: pids, fallbackTitle: label)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, g == self.generation else { return }
                    // The pointer left before the list was ready.
                    guard self.hovered?.id == entryId || (self.shownId == entryId && self.panelHovered) else { return }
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
            self.queue.async {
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

    private var screenRecording: Bool { !captureRefused && WindowThumbnailer.screenRecordingGranted }

    private func present(app: DockAppEntry, anchor: NSView, listing: WindowLister.Listing) {
        guard let dockWindow = anchor.window, let screen = dockWindow.screen else { hide(); return }
        let now = Date()
        var windows = listing.windows.map(\.window)
        var listedWindows = listing.windows
        for pid in app.pids {
            cache.update(pid: pid, windows: windows.filter { $0.pid == pid }, now: now)
        }
        var other: OtherWorkspaceWindows?
        if let provider = WindowPreviewSources.workspaces {
            let split = provider.previewSplit(app: app, windows: windows)
            listedWindows = listedWindows.filter { l in split.shown.contains(l.window) }
            windows = listedWindows.map(\.window)
            other = split.other
        }
        let recording = screenRecording
        let built = PreviewContent.build(windows: windows, displays: Self.displays(), other: other,
                                         screenRecording: recording, accessibility: listing.accessibility)
        guard !built.isEmpty else { hide(); return }

        let cardCount = built.cards.count + (built.other == nil ? 0 : 1)
        let layout = WindowPreviewLayout.layout(cards: cardCount, notes: built.notes.count, screenWidth: screen.frame.width)
        let images = built.cards.map { imageState(for: $0.window, recording: recording, now: now) }
        // Same panel updated in place under the pointer.
        let updateUnderPointer = panel.isVisible && shownId == app.id && isPointerInPanel
        listed = listedWindows
        content = built
        shownId = app.id
        shownAnchor = anchor
        panel.root.show(built, images: images, layout: layout, actions: PreviewActions(
            select: { [weak self] i in self?.select(i) },
            close: { [weak self] i in self?.close(i) },
            minimize: { [weak self] i in self?.minimize(i) },
            openSettings: { note in
                let permission: Permission = note == .screenRecordingNeeded ? .screenRecording : .accessibility
                NSWorkspace.shared.open(permission.settingsURL)
            }))

        let anchorRect = dockWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        var origin = WindowPreviewLayout.origin(panelSize: layout.panelSize, anchorMidX: anchorRect.midX,
                                          dockTop: dockWindow.frame.maxY, screen: screen.frame)
        if updateUnderPointer {
            // Keep the left edge, so the cards before the changed one stay
            // where the pointer is.
            origin.x = min(max(panel.frame.minX, screen.frame.minX + WindowPreviewLayout.screenMargin),
                           screen.frame.maxX - layout.panelSize.width - WindowPreviewLayout.screenMargin)
            actionsBlockedUntil = Date().addingTimeInterval(0.5)
        }
        panel.setFrame(NSRect(origin: origin, size: layout.panelSize), display: true)
        panel.orderFrontRegardless()

        if recording { captureMissing(screen: screen, layout: layout) }
    }

    private func imageState(for w: PreviewWindow, recording: Bool, now: Date) -> PreviewImageState {
        if let key = w.cacheKey, let image = cache.image(for: key, now: now) { return .image(image) }
        if !recording { return .text("no image: Screen Recording off") }
        if w.isMinimized { return .text("no image saved before it was minimized") }
        if w.windowId == nil || !w.isOnScreen { return .text("no image") }
        return .text("capturing")
    }

    /// Captures the cards' windows that are on screen and have no image
    /// newer than the cache's `freshFor`.
    private func captureMissing(screen: NSScreen, layout: WindowPreviewLayout.Result) {
        let now = Date()
        let box = CGSize(width: layout.cardWidth - 2, height: layout.imageHeight - 2)
        let scale = screen.backingScaleFactor
        var requests: [WindowThumbnailer.Request] = []
        for card in content.cards {
            let w = card.window
            guard let key = w.cacheKey, w.isOnScreen, !w.isMinimized, !cache.isFresh(key, now: now) else { continue }
            requests.append(.init(windowId: key.windowId,
                                  pixelSize: WindowPreviewLayout.captureSize(window: w.frame?.size ?? box, box: box, scale: scale)))
        }
        guard !requests.isEmpty else { return }
        let g = generation
        Task { [weak self] in
            let result = await WindowThumbnailer.capture(requests)
            await MainActor.run {
                guard let self else { return }
                switch result {
                case .success(let images):
                    let now = Date()
                    for card in self.content.cards {
                        guard let key = card.window.cacheKey, let image = images[key.windowId] else { continue }
                        self.cache.store(image, for: key, now: now)
                    }
                    guard g == self.generation else { return }
                    for (i, card) in self.content.cards.enumerated() {
                        guard let id = card.window.windowId, requests.contains(where: { $0.windowId == id }) else { continue }
                        if let image = images[id] {
                            self.panel.root.setImage(.image(image), at: i)
                        } else if card.window.cacheKey.flatMap({ self.cache.entries[$0] }) == nil {
                            self.panel.root.setImage(.text("no image"), at: i)
                        }
                    }
                case .failure(.permission):
                    freedeskLog("previews: macOS refused the window capture (Screen Recording)")
                    self.captureRefused = true
                    if g == self.generation { self.relist(after: 0) }
                case .failure(.other(let message)):
                    freedeskLog("previews: capture failed: \(message)")
                    guard g == self.generation else { return }
                    for (i, card) in self.content.cards.enumerated()
                    where card.window.cacheKey.flatMap({ self.cache.entries[$0] }) == nil {
                        self.panel.root.setImage(.text("no image"), at: i)
                    }
                }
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
            queue.async { WindowActions.bringForward(element, pid: pid) }
        } else {
            DockController.bringForward(pid)
        }
    }

    private func close(_ i: Int) {
        guard let l = listedWindow(i), let element = l.element else { return }
        queue.async {
            if !WindowActions.close(element) { freedeskLog("previews: the window has no close button that answers") }
        }
        relist(after: 0.4)
    }

    private func minimize(_ i: Int) {
        guard let l = listedWindow(i), let element = l.element else { return }
        if let key = l.window.cacheKey { cache.markMinimized(key) }
        queue.async {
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
