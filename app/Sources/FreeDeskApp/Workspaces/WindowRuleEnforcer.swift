import AppKit
@preconcurrency import ApplicationServices
import FreeDeskCore

/// Minimizes windows that a window rule keeps out of the active workspace
/// as soon as macOS reports them (window rules, 2026-12-12).
///
/// The periodic scan (every 2 seconds) also finds such windows; this class
/// makes the reaction immediate. For every process that a rule names, and
/// only for those, FreeDesk registers an `AXObserver` for window created,
/// un-minimized (deminiaturized), moved, title changed, focused and main
/// window changed, and app shown or activated. On each notification it
/// reads that process's windows and minimizes every window that matches a
/// rule whose workspace is not active. A process is observed from the
/// moment macOS lists it (key-value observation of
/// `NSWorkspace.runningApplications`), and its windows are checked at once
/// when the observer is added, so a window that opened before that is
/// found too.
///
/// An app that un-minimizes its window again and again gets it minimized
/// again every time; after 3 times in a minute with a growing delay
/// (`RuleEnforcementPacer`). Accessibility calls run on the enforcer's own
/// serial queue, never on the main thread; each element gets a 0.3-second
/// messaging timeout (1 second for the minimize).
final class WindowRuleEnforcer: @unchecked Sendable {
    /// A process that a rule names.
    struct Target: Equatable, Sendable {
        var appKey: String
        /// When the process started, for the log.
        var launched: Date?
    }

    /// One minimize, for the manager and the log.
    struct Event: Sendable {
        var key: WindowKey
        var appKey: String
        var title: String?
        var ruleId: String
        var workspace: String
        /// The notification that led to it, or `check` for a check after
        /// the observer was added or the rules changed.
        var cause: String
        /// Seconds from the notification (or the check) to the end of the
        /// minimize call.
        var seconds: Double
        /// Seconds from the process start to the end of the minimize call.
        var sinceLaunch: Double?
    }

    static let readTimeout: Float = 0.3
    static let actionTimeout: Float = 1.0
    static let notifications = [
        kAXWindowCreatedNotification, kAXWindowDeminiaturizedNotification, kAXWindowMovedNotification,
        kAXTitleChangedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
        kAXApplicationShownNotification, kAXApplicationActivatedNotification,
    ]

    private let queue = DispatchQueue(label: "dev.freedesk.window-rules", qos: .userInteractive)
    /// Called on the main thread with the windows that were minimized.
    var onMinimized: (@MainActor ([Event]) -> Void)?

    // State below: only on `queue`.
    private var rules: [WindowRule] = []
    /// Workspaces whose windows are not minimized: the committed active
    /// workspace, and during a switch also its target.
    private var shown: Set<String> = []
    private var targets: [pid_t: Target] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    /// The one registration chain of each process that is not observed yet
    /// (its token), and the processes whose chain gave up.
    private var chains: [pid_t: UUID] = [:]
    private var gaveUp = Set<pid_t>()
    private var pacer = RuleEnforcementPacer<WindowKey>()
    private var delayed = Set<WindowKey>()
    private var pendingChecks = Set<PendingCheck>()

    /// Called on the main thread when the rules, the shown workspaces or
    /// the ruled processes change.
    func update(rules: [WindowRule], shownWorkspaces: Set<String>, targets: [pid_t: Target]) {
        queue.async { [self] in
            let recheck = rules != self.rules || shownWorkspaces != self.shown
            self.rules = rules
            self.shown = shownWorkspaces
            let old = self.targets
            self.targets = targets
            for pid in old.keys where targets[pid] == nil || targets[pid]?.appKey != old[pid]?.appKey {
                unobserve(pid)
                chains[pid] = nil
                gaveUp.remove(pid)
            }
            for (pid, _) in targets where observers[pid] == nil && chains[pid] == nil && !gaveUp.contains(pid) {
                let token = UUID()
                chains[pid] = token
                observe(pid, attempt: 0, token: token)
            }
            if recheck { for pid in targets.keys { checkProcess(pid, cause: "check", at: Date()) } }
            pacer.retain { targets[$0.pid] != nil }
        }
    }

    // MARK: observers (on `queue`)

    private func observe(_ pid: pid_t, attempt: Int, token: UUID) {
        guard chains[pid] == token, targets[pid] != nil, observers[pid] == nil else { return }
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let enforcer = Unmanaged<WindowRuleEnforcer>.fromOpaque(refcon).takeUnretainedValue()
            let received = Date()
            let name = notification as String
            enforcer.queue.async { enforcer.handle(element, notification: name, at: received) }
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else {
            retryObserve(pid, attempt: attempt, token: token)
            return
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.readTimeout)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var added = 0
        for name in Self.notifications where AXObserverAddNotification(observer, app, name as CFString, refcon) == .success {
            added += 1
        }
        // A process that has just started may not answer Accessibility yet.
        guard added > 0 else {
            retryObserve(pid, attempt: attempt, token: token)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
        chains[pid] = nil
        checkProcess(pid, cause: "check", at: Date())
    }

    /// A process answers Accessibility only once its main loop runs, which
    /// can be after it opened its first window: tried again every 20 ms for
    /// 2 seconds, then after 0.25, 0.5, 1, 2 and 3 seconds. One chain per
    /// process; a target refresh does not start another one. After the last
    /// try the process is left to the periodic scan until it quits.
    private func retryObserve(_ pid: pid_t, attempt: Int, token: UUID) {
        let fast = 100
        guard attempt < fast + 5, targets[pid] != nil else {
            if targets[pid] != nil {
                gaveUp.insert(pid)
                freedeskLog("window rules: cannot observe pid \(pid); the periodic scan still applies its rules")
            }
            chains[pid] = nil
            return
        }
        let delay = attempt < fast ? 0.02 : min(0.25 * pow(2, Double(attempt - fast)), 3)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.observe(pid, attempt: attempt + 1, token: token) }
    }

    private func unobserve(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    // MARK: enforcement (on `queue`)

    private func handle(_ element: AXUIElement, notification: String, at received: Date) {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard targets[pid] != nil else { return }
        // The window itself first (the fast case: a window was created or
        // un-minimized), then every window of the process, coalesced.
        if notification == kAXWindowCreatedNotification || notification == kAXWindowDeminiaturizedNotification {
            var events: [Event] = []
            if let e = check(element, pid: pid, cause: notification, at: received) { events.append(e) }
            report(events)
        }
        // A window that is being un-minimized still reports itself minimized
        // during the animation (about half a second): checked again after it.
        for delay in [0.0, 0.15, 0.5] {
            let slot = PendingCheck(pid: pid, delay: delay)
            guard pendingChecks.insert(slot).inserted else { continue }
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.pendingChecks.remove(slot)
                self.checkProcess(pid, cause: notification, at: received)
            }
        }
    }

    private struct PendingCheck: Hashable {
        var pid: pid_t
        var delay: Double
    }

    private func checkProcess(_ pid: pid_t, cause: String, at received: Date) {
        guard targets[pid] != nil else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.readTimeout)
        guard let windows: [AXUIElement] = AX.value(app, kAXWindowsAttribute) else { return }
        report(windows.compactMap { check($0, pid: pid, cause: cause, at: received) })
    }

    /// Minimizes `element` when it is an on-screen window that a rule keeps
    /// out of the active workspace.
    private func check(_ element: AXUIElement, pid: pid_t, cause: String, at received: Date) -> Event? {
        guard let target = targets[pid], !rules.isEmpty else { return nil }
        AXUIElementSetMessagingTimeout(element, Self.readTimeout)
        guard AX.string(element, kAXRoleAttribute) == kAXWindowRole,
              WindowScanner.takesPart(subrole: AX.string(element, kAXSubroleAttribute), minimized: false),
              (AX.value(element, kAXMinimizedAttribute) as Bool?) != true,
              (AX.value(element, "AXFullScreen") as Bool?) != true,
              let id = WindowScanner.windowId(element) else { return nil }
        let title = AX.string(element, kAXTitleAttribute)
        guard let rule = WindowRuleMatcher.rule(appKey: target.appKey, title: title, rules: rules),
              !shown.contains(rule.workspace) else { return nil }
        let key = WindowKey(pid: pid, windowId: id)
        let wait = pacer.delay(key, now: Date())
        if wait > 0 {
            // The app keeps bringing it back: minimized again after the
            // delay, once.
            if delayed.insert(key).inserted {
                queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self else { return }
                    self.delayed.remove(key)
                    if let e = self.check(element, pid: pid, cause: "delayed", at: Date()) { self.report([e]) }
                }
            }
            return nil
        }
        AXUIElementSetMessagingTimeout(element, Self.actionTimeout)
        var err = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        if err != .success && err != .cannotComplete {
            // A window that is still appearing can refuse once.
            usleep(100_000)
            err = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        }
        let done = Date()
        guard err == .success else {
            freedeskLog("window rules: minimizing window \(id) of \(target.appKey) failed (AX error \(err.rawValue)); the next scan tries again")
            return nil
        }
        pacer.minimized(key, now: done)
        return Event(key: key, appKey: target.appKey, title: title, ruleId: rule.id, workspace: rule.workspace,
                     cause: cause, seconds: done.timeIntervalSince(received),
                     sinceLaunch: target.launched.map { done.timeIntervalSince($0) })
    }

    /// When the process started, from the kernel (`kinfo_proc.p_starttime`):
    /// macOS gives no launch date for a process that LaunchServices did not
    /// start (a helper that its app starts itself).
    static func processStart(_ pid: pid_t) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }

    private func report(_ events: [Event]) {
        guard !events.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onMinimized?(events) }
        }
    }
}
