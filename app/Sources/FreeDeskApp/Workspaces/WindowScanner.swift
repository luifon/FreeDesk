import AppKit
@preconcurrency import ApplicationServices
import FreeDeskCore
import FreeDeskPrivateApi

/// A display as workspaces need it: its UUID, its frame and its usable frame
/// (without the menu bar), both in accessibility coordinates.
struct WorkspaceDisplay: Sendable {
    var uuid: String
    var frame: CGRect
    var usable: CGRect

    /// The connected displays, read on the main thread.
    @MainActor
    static func current() -> [WorkspaceDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = DockController.displayId(screen),
                  let cf = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
            return WorkspaceDisplay(uuid: CFUUIDCreateString(nil, cf) as String, frame: ScreenCoordinates.toAX(screen.frame),
                                    usable: ScreenCoordinates.toAX(screen.visibleFrame))
        }
    }

    /// The display that holds the largest part of `frame`.
    static func display(for frame: CGRect, in displays: [WorkspaceDisplay]) -> String? {
        var best: (String, CGFloat)?
        for d in displays {
            let i = d.frame.intersection(frame)
            guard !i.isNull, i.width > 0, i.height > 0 else { continue }
            let area = i.width * i.height
            if best == nil || area > best!.1 { best = (d.uuid, area) }
        }
        return best?.0
    }

    static func usableFrames(_ displays: [WorkspaceDisplay]) -> [String: CGRect] {
        Dictionary(displays.map { ($0.uuid, $0.usable) }, uniquingKeysWith: { a, _ in a })
    }
}

/// The result of one scan: the windows and their accessibility elements.
struct WindowScanOutput: @unchecked Sendable {
    var scan: WindowScan
    /// The accessibility element of each observed window; valid while the
    /// window exists.
    var elements: [WindowKey: AXUIElement]
    var duration: TimeInterval
    /// Processes for which the other discovery paths ran in this scan.
    var discoveryTried: Set<Int32>
}

/// Reads the standard windows of the apps that take part in workspaces.
///
/// - The window server's list gives every live window id, on every Space,
///   and the on-screen windows in front-to-back order.
/// - For each process, at the same time for all processes: the
///   accessibility windows (`kAXWindowsAttribute`, current Space and
///   minimized), each with its window-server id (`_AXUIElementGetWindow`).
///   Every element gets the 0.3-second messaging timeout, and one process
///   gets at most 1 second in total; a process that does not answer is
///   reported as unresponsive.
/// - Coverage: when on-screen windows of a process are missing from its
///   accessibility answer (`WindowCoverage`; seen on macOS 27.2 as a
///   successful empty list), and the process is in `discover`, FreeDesk
///   tries the other paths: window-valued children, the main and focused
///   window, and the element at the center of each missing window (checked
///   by process id and window id). Windows still missing make the process
///   degraded (`WindowScan.degradedPids`).
enum WindowScanner {
    static let messagingTimeout: Float = 0.3
    static let processBudget: TimeInterval = 1.0

    private struct ProcessResult {
        var observed: [ObservedWindow] = []
        var elements: [WindowKey: AXUIElement] = [:]
        var unresponsive = false
        var degraded = false
        var discoveryTried = false
    }

    static func scan(processes: [Int32: String], displays: [WorkspaceDisplay], frontmost: Int32?,
                     discover: Set<Int32>, now: Date = Date()) -> WindowScanOutput {
        let start = Date()
        var alive = Set<UInt32>()
        var zIndex: [UInt32: Int] = [:]
        var onScreen: [Int32: [(id: UInt32, bounds: CGRect)]] = [:]
        if let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in list {
                guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                      let number = info[kCGWindowNumber as String] as? UInt32,
                      let pid = info[kCGWindowOwnerPID as String] as? Int32, processes[pid] != nil else { continue }
                alive.insert(number)
            }
        }
        // Only the on-screen list is in front-to-back order.
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            var z = 0
            for info in list {
                guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                      let number = info[kCGWindowNumber as String] as? UInt32,
                      let pid = info[kCGWindowOwnerPID as String] as? Int32, processes[pid] != nil else { continue }
                zIndex[number] = z
                z += 1
                let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
                if alpha > 0, let b = info[kCGWindowBounds as String] as? [String: Any],
                   let bounds = CGRect(dictionaryRepresentation: b as CFDictionary) {
                    onScreen[pid, default: []].append((number, bounds))
                }
            }
        }

        let list = processes.sorted { $0.key < $1.key }
        var results = [ProcessResult](repeating: ProcessResult(), count: list.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            let (pid, app) = list[i]
            let r = scanProcess(pid: pid, app: app, displays: displays, zIndex: zIndex, focusable: pid == frontmost,
                                onScreen: onScreen[pid] ?? [], discover: discover.contains(pid))
            lock.lock()
            results[i] = r
            lock.unlock()
        }

        var observed: [ObservedWindow] = []
        var elements: [WindowKey: AXUIElement] = [:]
        var unresponsive = Set<Int32>()
        var degraded = Set<Int32>()
        var tried = Set<Int32>()
        for (i, r) in results.enumerated() {
            let pid = list[i].key
            observed += r.observed
            elements.merge(r.elements) { a, _ in a }
            if r.unresponsive { unresponsive.insert(pid) }
            if r.degraded { degraded.insert(pid) }
            if r.discoveryTried { tried.insert(pid) }
            for w in r.observed { alive.insert(w.windowId) }
        }
        let scan = WindowScan(observed: observed, aliveWindowIds: alive, unresponsivePids: unresponsive,
                              runningApps: processes, connectedDisplays: Set(displays.map(\.uuid)),
                              displayFrames: WorkspaceDisplay.usableFrames(displays), degradedPids: degraded, now: now)
        return WindowScanOutput(scan: scan, elements: elements, duration: Date().timeIntervalSince(start), discoveryTried: tried)
    }

    private static func scanProcess(pid: Int32, app: String, displays: [WorkspaceDisplay], zIndex: [UInt32: Int],
                                    focusable: Bool, onScreen: [(id: UInt32, bounds: CGRect)], discover: Bool) -> ProcessResult {
        var out = ProcessResult()
        let deadline = Date().addingTimeInterval(processBudget)
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        var raw: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &raw)
        var windows: [AXUIElement] = []
        if err == .success, let list = raw as? [AXUIElement] {
            windows = list
        } else if err != .noValue && err != .attributeUnsupported {
            out.unresponsive = true
            return out
        }
        var focusedId: UInt32?
        if focusable, let focused: AXUIElement = AX.value(appElement, kAXFocusedWindowAttribute) {
            AXUIElementSetMessagingTimeout(focused, messagingTimeout)
            focusedId = windowId(focused)
        }

        var seen = Set<UInt32>()
        func add(_ element: AXUIElement) {
            guard Date() < deadline else { return }
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            guard AX.string(element, kAXRoleAttribute) == kAXWindowRole else { return }
            let subrole = AX.string(element, kAXSubroleAttribute)
            let minimized = (AX.value(element, kAXMinimizedAttribute) as Bool?) ?? false
            guard takesPart(subrole: subrole, minimized: minimized),
                  let id = windowId(element), !seen.contains(id), let frame = AX.frame(element) else { return }
            seen.insert(id)
            out.observed.append(ObservedWindow(
                windowId: id, pid: pid, app: app,
                title: AX.string(element, kAXTitleAttribute),
                document: AX.string(element, kAXDocumentAttribute),
                subrole: kAXStandardWindowSubrole,
                frame: frame,
                display: WorkspaceDisplay.display(for: frame, in: displays),
                isMinimized: minimized,
                isFullScreen: (AX.value(element, "AXFullScreen") as Bool?) ?? false,
                zIndex: minimized ? nil : zIndex[id],
                isFocused: !minimized && focusedId == id))
            out.elements[WindowKey(pid: pid, windowId: id)] = element
        }
        for element in windows { add(element) }

        var missing = WindowCoverage.missing(accessibility: seen, onScreen: onScreen)
        guard !missing.isEmpty else { return out }
        if discover && Date() < deadline {
            out.discoveryTried = true
            var candidates: [AXUIElement] = []
            if let children: [AXUIElement] = AX.value(appElement, kAXChildrenAttribute) { candidates += children }
            for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
                if let w: AXUIElement = AX.value(appElement, attribute) { candidates.append(w) }
            }
            for element in candidates { add(element) }
            missing = WindowCoverage.missing(accessibility: seen, onScreen: onScreen)
            // The element at the center of the visible part of each missing
            // window, checked by process and window id.
            let systemWide = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(systemWide, messagingTimeout)
            for id in missing where Date() < deadline {
                guard let bounds = onScreen.first(where: { $0.id == id })?.bounds else { continue }
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(systemWide, Float(bounds.midX), Float(bounds.midY), &hit) == .success,
                      let hit else { continue }
                var hitPid: pid_t = 0
                AXUIElementGetPid(hit, &hitPid)
                guard hitPid == pid else { continue }
                AXUIElementSetMessagingTimeout(hit, messagingTimeout)
                if let window: AXUIElement = AX.value(hit, kAXWindowAttribute), windowId(window) == id { add(window) }
            }
            missing = WindowCoverage.missing(accessibility: seen, onScreen: onScreen)
        }
        out.degraded = !missing.isEmpty
        return out
    }

    /// Only standard windows take part in workspaces. macOS 27 reports some
    /// apps' minimized standard windows (Mail, Finder) with the subrole
    /// AXDialog; a minimized dialog is taken as a standard window.
    static func takesPart(subrole: String?, minimized: Bool) -> Bool {
        subrole == kAXStandardWindowSubrole || (minimized && subrole == kAXDialogSubrole)
    }

    /// The window-server id of an accessibility window (private
    /// `_AXUIElementGetWindow`, declared in `FreeDeskPrivateApi`).
    static func windowId(_ element: AXUIElement) -> UInt32? {
        var id: UInt32 = 0
        guard _AXUIElementGetWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }
}

/// Which processes stopped answering during one run of window actions,
/// shared by all phases and threads of the run: a process that does not
/// answer two calls (`kAXErrorCannotComplete`) gets no further calls, and
/// nothing is called after the deadline.
final class ActionHealth: @unchecked Sendable {
    let deadline: Date
    private let lock = NSLock()
    private var timeouts: [Int32: Int] = [:]
    private var hung = Set<Int32>()
    private var skipped = 0

    init(deadline: Date) { self.deadline = deadline }

    func usable(_ pid: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if hung.contains(pid) { return false }
        if Date() > deadline { skipped += 1; return false }
        return true
    }

    func note(_ err: AXError, _ pid: Int32) {
        guard err == .cannotComplete else { return }
        lock.lock(); defer { lock.unlock() }
        timeouts[pid, default: 0] += 1
        if timeouts[pid]! >= 2 { hung.insert(pid) }
    }

    var hungPids: Set<Int32> { lock.lock(); defer { lock.unlock() }; return hung }
    var skippedCount: Int { lock.lock(); defer { lock.unlock() }; return skipped }
}

/// Minimizes, restores, moves and raises windows through Accessibility.
/// Never called on the main thread. Every element gets `actionTimeout`
/// before the call (an app that is animating a restore can take longer than
/// the scan's 0.3 seconds).
final class WindowActuator: @unchecked Sendable {
    struct Report: Sendable {
        var minimized = 0
        var restored = 0
        /// The windows whose un-minimize call succeeded.
        var restoredWindows: [WindowKey] = []
        var framesSet = 0
        /// Windows that refused to minimize.
        var refusedMinimize: [WindowKey] = []
        /// Windows whose size the app refused (fixed size or a minimum):
        /// position corrected for the actual size, size left.
        var refusedSize: [WindowKey] = []
        /// Processes that stopped answering.
        var hung = Set<Int32>()
        var skippedAfterDeadline = 0
        /// Seconds per phase: minimize, un-minimize, frames.
        var phases: [Double] = []

        mutating func merge(_ o: Report) {
            minimized += o.minimized
            restored += o.restored
            restoredWindows += o.restoredWindows
            framesSet += o.framesSet
            refusedMinimize += o.refusedMinimize
            refusedSize += o.refusedSize
            hung.formUnion(o.hung)
            skippedAfterDeadline += o.skippedAfterDeadline
        }
    }

    static let actionTimeout: Float = 1.0
    let health: ActionHealth
    private(set) var report = Report()

    init(health: ActionHealth) { self.health = health }

    /// Runs `work` for each process's items at the same time (calls to one
    /// app stay in order; different apps answer in parallel), each with its
    /// own actuator and the shared health, and merges the reports. Returns
    /// the elapsed seconds.
    static func perProcess<T>(_ items: [T], pid: (T) -> Int32, health: ActionHealth, into report: inout Report,
                              _ work: (WindowActuator, T) -> Void) -> Double {
        let start = Date()
        let groups = Array(Dictionary(grouping: items, by: pid).values)
        guard !groups.isEmpty else { return 0 }
        let lock = NSLock()
        var merged = Report()
        DispatchQueue.concurrentPerform(iterations: groups.count) { i in
            let actuator = WindowActuator(health: health)
            for item in groups[i] { work(actuator, item) }
            lock.lock()
            merged.merge(actuator.report)
            lock.unlock()
        }
        report.merge(merged)
        report.hung = health.hungPids
        report.skippedAfterDeadline = health.skippedCount
        return Date().timeIntervalSince(start)
    }

    private func prepare(_ element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, Self.actionTimeout)
    }

    func minimize(_ ref: WindowKey, _ element: AXUIElement?) {
        guard let element, health.usable(ref.pid) else { return }
        prepare(element)
        var err = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        if err != .success && err != .cannotComplete {
            // A window that is still in a restore animation can refuse; one
            // more try after the animation.
            usleep(300_000)
            err = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        }
        health.note(err, ref.pid)
        // A timeout is a slow app, not a refusal: the window's goal stays
        // and a later scan minimizes it again if needed.
        if err == .success { report.minimized += 1 } else if err != .cannotComplete { report.refusedMinimize.append(ref) }
    }

    func unminimize(_ ref: WindowKey, _ element: AXUIElement?) {
        guard let element, health.usable(ref.pid) else { return }
        prepare(element)
        let err = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        health.note(err, ref.pid)
        if err == .success {
            report.restored += 1
            report.restoredWindows.append(ref)
        }
    }

    /// Position, size, then position again: a window that moves to a smaller
    /// display can be clamped by its size, and a size change can move it.
    /// When the app keeps another size, the position is corrected so the
    /// actual size stays inside `display`.
    func setFrame(_ frame: CGRect, _ element: AXUIElement, _ ref: WindowKey, display: CGRect?) {
        guard health.usable(ref.pid) else { return }
        prepare(element)
        if let now = AX.frame(element), WindowRegistry.sameFrame(now, frame) { return }
        var err = AX.setPosition(element, frame.origin)
        health.note(err, ref.pid)
        guard err != .cannotComplete else { return }
        err = AX.setSize(element, frame.size)
        health.note(err, ref.pid)
        var origin = frame.origin
        if let size = AX.size(element, kAXSizeAttribute),
           abs(size.width - frame.width) > 1 || abs(size.height - frame.height) > 1 {
            report.refusedSize.append(ref)
            if let display { origin = ScreenPlacement.origin(for: frame.origin, actualSize: size, display: display) }
        }
        AX.setPosition(element, origin)
        report.framesSet += 1
    }

    /// Raises the window; with `activate`, also activates its app, so the
    /// keyboard goes to the workspace's front window. Uses the scan's short
    /// timeout: an app that is still animating its restore answers late, and
    /// the raise must not hold the switch.
    func raise(_ ref: WindowKey, _ element: AXUIElement?, activate: Bool) {
        guard let element, health.usable(ref.pid) else { return }
        AXUIElementSetMessagingTimeout(element, WindowScanner.messagingTimeout)
        if activate { AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue) }
        health.note(AXUIElementPerformAction(element, kAXRaiseAction as CFString), ref.pid)
        guard activate else { return }
        let pid = ref.pid
        DispatchQueue.main.async {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        }
    }
}
