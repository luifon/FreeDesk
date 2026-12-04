import AppKit
import ApplicationServices
import FreeDeskCore

/// Keeps other apps' windows above FreeDesk's Dock (`dock.keepWindowsOffDock`).
///
/// macOS has no public API that reserves screen space for a third-party
/// window, and with the macOS Dock hidden a zoomed or tiled window reaches
/// the bottom of the display. FreeDesk observes every app's windows with an
/// `AXObserver` (moved, resized, created) and, when a window on a display
/// with a Dock reaches into the Dock band, moves it up or makes it shorter
/// (`WindowOverlap`). A window that refuses the size is moved up as far as it
/// fits and then left alone (`OverlapTracker`), so there is no loop of
/// repeated resizes. Needs Accessibility.
///
/// Every accessibility call to another app runs on the keeper's own serial
/// queue, never on the main thread: an app that answers slowly delays only
/// window corrections, not the Dock's clicks, menus or quit handling. The
/// observers' run-loop sources are on the main run loop; their callback only
/// passes the window to the queue.
final class WindowKeeper: @unchecked Sendable {
    /// A display as the keeper needs it (AppKit coordinates).
    struct Screen: Equatable, Sendable {
        var frame: CGRect
        var visibleFrame: CGRect
    }

    private let queue = DispatchQueue(label: "dev.freedesk.window-keeper")
    // State below: only on `queue`.
    private var enabled = false
    private var docks: [CGRect] = []
    private var screens: [Screen] = []
    private var mainHeight: CGFloat = 0
    private var observers: [pid_t: AXObserver] = [:]
    private var tracker = OverlapTracker()
    private var pending: [UInt64: (AXUIElement, pid_t)] = [:]
    private var debounce: DispatchWorkItem?
    private let ownPid = getpid()
    // Main thread only.
    private var workspaceTokens: [NSObjectProtocol] = []
    private var isEnabledOnMain = false

    /// Called on the main thread.
    @MainActor
    func update(enabled wanted: Bool, docks: [CGRect]) {
        let screens = NSScreen.screens.map { Screen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let mainHeight = ScreenCoordinates.mainHeight
        var turnOn = false
        if wanted && !isEnabledOnMain {
            guard AXIsProcessTrusted() else {
                freedeskLog("keep windows off the Dock: needs Accessibility; not active")
                return
            }
            isEnabledOnMain = true
            turnOn = true
            let nc = NSWorkspace.shared.notificationCenter
            workspaceTokens = [
                nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
                    guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.activationPolicy == .regular else { return }
                    let pid = app.processIdentifier
                    self?.queue.async { self?.observe(pid) }
                },
                nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
                    guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    let pid = app.processIdentifier
                    self?.queue.async { self?.unobserve(pid) }
                },
            ]
        } else if !wanted && isEnabledOnMain {
            isEnabledOnMain = false
            for t in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
            workspaceTokens = []
        }
        let pids = turnOn ? NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier) : []
        queue.async { [self] in
            let geometryChanged = self.docks != docks || self.screens != screens
            self.docks = docks
            self.screens = screens
            self.mainHeight = mainHeight
            if turnOn {
                self.enabled = true
                for pid in pids { self.observe(pid) }
                freedeskLog("keep windows off the Dock: active for \(self.observers.count) apps")
                self.scanAll()
            } else if !wanted && self.enabled {
                self.enabled = false
                for pid in Array(self.observers.keys) { self.unobserve(pid) }
                self.pending = [:]
                self.tracker = OverlapTracker()
            } else if geometryChanged && self.enabled {
                self.scanAll()
            }
        }
    }

    // MARK: observers (on `queue`)

    private func observe(_ pid: pid_t) {
        guard enabled, pid != ownPid, observers[pid] == nil else { return }
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, _, refcon in
            guard let refcon else { return }
            let keeper = Unmanaged<WindowKeeper>.fromOpaque(refcon).takeUnretainedValue()
            keeper.queue.async { keeper.windowChanged(element) }
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowCreatedNotification] {
            AXObserverAddNotification(observer, app, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
        // An app that just started can open its first window before the
        // observer exists; check its windows a few times while it starts.
        for delay in [1.0, 3.0, 6.0] {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.scan(pid) }
        }
    }

    private func unobserve(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    // MARK: corrections (on `queue`)

    private func windowChanged(_ element: AXUIElement) {
        guard enabled else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        pending[UInt64(CFHash(element))] = (element, pid)
        scheduleCheck(after: 0.25)
    }

    private func scanAll() {
        for pid in observers.keys { scan(pid) }
    }

    private func scan(_ pid: pid_t) {
        guard enabled, observers[pid] != nil else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let windows: [AXUIElement] = AX.value(app, kAXWindowsAttribute) else { return }
        for w in windows { pending[UInt64(CFHash(w))] = (w, pid) }
        scheduleCheck(after: 0)
    }

    private func scheduleCheck(after delay: TimeInterval) {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.processPending() }
        debounce = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func processPending() {
        // Wait until the user lets go of a window being dragged or resized.
        let buttons: [CGMouseButton] = [.left, .right, .center]
        if buttons.contains(where: { CGEventSource.buttonState(.combinedSessionState, button: $0) }) {
            scheduleCheck(after: 0.25)
            return
        }
        // At most 40 windows per pass; the rest follow in the next pass.
        let batch = Array(pending.prefix(40))
        for (id, _) in batch { pending[id] = nil }
        for (id, (element, pid)) in batch { check(element, id: id, pid: pid) }
        if !pending.isEmpty { scheduleCheck(after: 0.05) }
    }

    private func check(_ window: AXUIElement, id: UInt64, pid: pid_t) {
        AXUIElementSetMessagingTimeout(window, 0.5)
        guard AX.string(window, kAXRoleAttribute) == kAXWindowRole,
              AX.string(window, kAXSubroleAttribute) == kAXStandardWindowSubrole,
              (AX.value(window, "AXFullScreen") as Bool?) != true,
              (AX.value(window, kAXMinimizedAttribute) as Bool?) != true,
              let frame = AX.frame(window),
              let band = band(for: frame)
        else { return }

        var correction = tracker.correction(for: id, frame: frame, band: band)
        var rounds = 0
        while correction != .none && rounds < OverlapTracker.maxAttempts {
            rounds += 1
            apply(correction, to: window)
            guard let actual = AX.frame(window) else { return }
            tracker.observedResult(for: id, frame: actual)
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
            freedeskLog("keep windows off the Dock: \(name): \(Self.describe(correction)) → \(Self.describe(actual))\(band.overlaps(actual) ? " (still over the Dock)" : "")")
            correction = tracker.correction(for: id, frame: actual, band: band)
        }
    }

    private func apply(_ correction: OverlapCorrection, to window: AXUIElement) {
        switch correction {
        case .none: break
        case .move(let p):
            AX.setPosition(window, p)
        case .resize(let r):
            // Position first so the new size fits on the display, then size,
            // then position again for apps that move a window while they
            // resize it.
            AX.setPosition(window, r.origin)
            AX.setSize(window, r.size)
            AX.setPosition(window, r.origin)
        }
    }

    /// The Dock band for the display that holds most of the window.
    private func band(for axFrame: CGRect) -> DockBand? {
        func toAX(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height) }
        let frame = CGRect(x: axFrame.minX, y: mainHeight - axFrame.maxY, width: axFrame.width, height: axFrame.height)
        guard let screen = screens.max(by: { area($0.frame.intersection(frame)) < area($1.frame.intersection(frame)) }),
              area(screen.frame.intersection(frame)) > 0,
              let dock = docks.first(where: { screen.frame.intersects($0) })
        else { return nil }
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        return DockBand(dock: toAX(dock), usableTop: toAX(screen.frame).minY + menuBar, gap: 4)
    }

    private func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    private static func describe(_ c: OverlapCorrection) -> String {
        switch c {
        case .none: return "none"
        case .move(let p): return "move to (\(Int(p.x)), \(Int(p.y)))"
        case .resize(let r): return "resize to \(describe(r))"
        }
    }

    private static func describe(_ r: CGRect) -> String {
        "(\(Int(r.minX)), \(Int(r.minY)), \(Int(r.width))×\(Int(r.height)))"
    }
}
