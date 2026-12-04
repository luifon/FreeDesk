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
@MainActor
final class WindowKeeper {
    /// Dock frames per display (AppKit coordinates), set by the Dock.
    var dockFrames: [CGRect] = [] {
        didSet { if dockFrames != oldValue && isEnabled { scheduleFullScan() } }
    }
    private(set) var isEnabled = false

    private var observers: [pid_t: AXObserver] = [:]
    private var tracker = OverlapTracker()
    private var pending: [UInt64: (AXUIElement, pid_t)] = [:]
    private var debounce: DispatchWorkItem?
    private var workspaceTokens: [NSObjectProtocol] = []
    private let ownPid = getpid()

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        if enabled {
            guard AXIsProcessTrusted() else {
                freedeskLog("keep windows off the Dock: needs Accessibility; not active")
                return
            }
            isEnabled = true
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                observe(app.processIdentifier)
            }
            let nc = NSWorkspace.shared.notificationCenter
            workspaceTokens = [
                nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
                    guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    MainActor.assumeIsolated { self?.observe(app.processIdentifier) }
                },
                nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
                    guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    MainActor.assumeIsolated { self?.unobserve(app.processIdentifier) }
                },
            ]
            scheduleFullScan()
            freedeskLog("keep windows off the Dock: active for \(observers.count) apps")
        } else {
            isEnabled = false
            for pid in Array(observers.keys) { unobserve(pid) }
            for t in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
            workspaceTokens = []
            pending = [:]
            tracker = OverlapTracker()
        }
    }

    // MARK: observers

    private func observe(_ pid: pid_t) {
        guard isEnabled, pid != ownPid, observers[pid] == nil else { return }
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, _, refcon in
            guard let refcon else { return }
            let keeper = Unmanaged<WindowKeeper>.fromOpaque(refcon).takeUnretainedValue()
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            MainActor.assumeIsolated { keeper.windowChanged(element, pid: pid) }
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
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.scan(pid) }
            }
        }
    }

    private func scan(_ pid: pid_t) {
        guard isEnabled, observers[pid] != nil else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let windows: [AXUIElement] = AX.value(app, kAXWindowsAttribute) else { return }
        for w in windows { pending[UInt64(CFHash(w))] = (w, pid) }
        scheduleCheck(after: 0)
    }

    private func unobserve(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    // MARK: corrections

    private func windowChanged(_ element: AXUIElement, pid: pid_t) {
        guard isEnabled else { return }
        pending[UInt64(CFHash(element))] = (element, pid)
        scheduleCheck(after: 0.25)
    }

    private func scheduleFullScan() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.fullScan() }
        }
    }

    private func fullScan() {
        guard isEnabled else { return }
        for pid in observers.keys { scan(pid) }
    }

    private func scheduleCheck(after delay: TimeInterval) {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.processPending() } }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func processPending() {
        // Wait until the user lets go of a window being dragged or resized.
        if NSEvent.pressedMouseButtons != 0 { scheduleCheck(after: 0.25); return }
        let batch = pending
        pending = [:]
        for (id, (element, pid)) in batch { check(element, id: id, pid: pid) }
    }

    private func check(_ window: AXUIElement, id: UInt64, pid: pid_t) {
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
        let frame = ScreenCoordinates.fromAX(axFrame)
        guard let screen = NSScreen.screens.max(by: { area($0.frame.intersection(frame)) < area($1.frame.intersection(frame)) }),
              area(screen.frame.intersection(frame)) > 0,
              let dock = dockFrames.first(where: { screen.frame.intersects($0) })
        else { return nil }
        let screenAX = ScreenCoordinates.toAX(screen.frame)
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        return DockBand(dock: ScreenCoordinates.toAX(dock), usableTop: screenAX.minY + menuBar, gap: 4)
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
