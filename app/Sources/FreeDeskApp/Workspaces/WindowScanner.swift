import AppKit
@preconcurrency import ApplicationServices
import FreeDeskCore
import FreeDeskPrivateApi

/// A display as workspaces need it: its UUID and its frame in accessibility
/// coordinates.
struct WorkspaceDisplay: Sendable {
    var uuid: String
    var frame: CGRect

    /// The connected displays, read on the main thread.
    @MainActor
    static func current() -> [WorkspaceDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = DockController.displayId(screen),
                  let cf = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
            return WorkspaceDisplay(uuid: CFUUIDCreateString(nil, cf) as String, frame: ScreenCoordinates.toAX(screen.frame))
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
}

/// The result of one scan: the windows and their accessibility elements.
struct WindowScanOutput: @unchecked Sendable {
    var scan: WindowScan
    /// The accessibility element of each observed window; valid while the
    /// window exists.
    var elements: [WindowKey: AXUIElement]
    var duration: TimeInterval
}

/// Reads the standard windows of the apps that take part in workspaces.
///
/// For each process: `kAXWindowsAttribute` (windows of the current macOS
/// Space and minimized windows), with the window-server id from the private
/// `_AXUIElementGetWindow`. The window server's list
/// (`CGWindowListCopyWindowInfo`) gives every live window id, also on other
/// Spaces, and the front-to-back order of the windows on screen. Runs on a
/// background queue; an app that does not answer costs at most the
/// messaging timeout (0.3 s) and is reported as unresponsive.
enum WindowScanner {
    static let messagingTimeout: Float = 0.3

    static func scan(processes: [Int32: String], displays: [WorkspaceDisplay], frontmost: Int32?,
                     now: Date = Date()) -> WindowScanOutput {
        let start = Date()
        var alive = Set<UInt32>()
        var zIndex: [UInt32: Int] = [:]
        // Every window, on every Space: which window ids are alive.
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
            }
        }

        var observed: [ObservedWindow] = []
        var elements: [WindowKey: AXUIElement] = [:]
        var unresponsive = Set<Int32>()
        for (pid, app) in processes.sorted(by: { $0.key < $1.key }) {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
            var raw: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &raw)
            if err == .noValue || err == .attributeUnsupported { continue }
            guard err == .success, let windows = raw as? [AXUIElement] else {
                unresponsive.insert(pid)
                continue
            }
            var focusedId: UInt32?
            if pid == frontmost, let focused: AXUIElement = AX.value(appElement, kAXFocusedWindowAttribute) {
                focusedId = windowId(focused)
            }
            for element in windows {
                AXUIElementSetMessagingTimeout(element, messagingTimeout)
                guard AX.string(element, kAXRoleAttribute) == kAXWindowRole else { continue }
                let subrole = AX.string(element, kAXSubroleAttribute)
                let minimized = (AX.value(element, kAXMinimizedAttribute) as Bool?) ?? false
                // macOS 27 reports some apps' minimized standard windows
                // (Mail, Finder) with the subrole AXDialog; a minimized
                // dialog is taken as a standard window.
                guard subrole == kAXStandardWindowSubrole || (minimized && subrole == kAXDialogSubrole),
                      let id = windowId(element), let frame = AX.frame(element) else { continue }
                let w = ObservedWindow(
                    windowId: id, pid: pid, app: app,
                    title: AX.string(element, kAXTitleAttribute),
                    document: AX.string(element, kAXDocumentAttribute),
                    subrole: kAXStandardWindowSubrole,
                    frame: frame,
                    display: WorkspaceDisplay.display(for: frame, in: displays),
                    isMinimized: minimized,
                    isFullScreen: (AX.value(element, "AXFullScreen") as Bool?) ?? false,
                    zIndex: minimized ? nil : zIndex[id],
                    isFocused: !minimized && focusedId == id)
                observed.append(w)
                alive.insert(id)
                elements[WindowKey(pid: pid, windowId: id)] = element
            }
        }
        let scan = WindowScan(observed: observed, aliveWindowIds: alive, unresponsivePids: unresponsive,
                              runningApps: processes, connectedDisplays: Set(displays.map(\.uuid)), now: now)
        return WindowScanOutput(scan: scan, elements: elements, duration: Date().timeIntervalSince(start))
    }

    /// The window-server id of an accessibility window (private
    /// `_AXUIElementGetWindow`, declared in `FreeDeskPrivateApi`).
    static func windowId(_ element: AXUIElement) -> UInt32? {
        var id: UInt32 = 0
        guard _AXUIElementGetWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }
}

/// Minimizes, restores, moves and raises windows through Accessibility.
/// Runs on the workspace queue.
///
/// Each call waits at most `actionTimeout` (an app that is animating a
/// restore can take longer than the scan's 0.3 seconds to answer). An app
/// that does not answer two calls (`kAXErrorCannotComplete`) gets no
/// further calls in the same run, and the run stops calling anything after
/// `deadline`. The scan already leaves out apps that do not answer at all.
final class WindowActuator: @unchecked Sendable {
    struct Report: Sendable {
        var minimized = 0
        var restored = 0
        var framesSet = 0
        /// Windows that refused to minimize.
        var refusedMinimize: [WindowKey] = []
        /// Windows whose size the app refused (fixed size or a minimum):
        /// position set, size left.
        var refusedSize: [WindowKey] = []
        /// Processes that stopped answering.
        var hung = Set<Int32>()
        var skippedAfterDeadline = 0
        /// Seconds per phase: minimize, un-minimize, frames.
        var phases: [Double] = []

        mutating func merge(_ o: Report) {
            minimized += o.minimized
            restored += o.restored
            framesSet += o.framesSet
            refusedMinimize += o.refusedMinimize
            refusedSize += o.refusedSize
            hung.formUnion(o.hung)
            skippedAfterDeadline += o.skippedAfterDeadline
        }
    }

    /// Runs `work` for each process's items at the same time (calls to one
    /// app stay in order; different apps answer in parallel), each with its
    /// own actuator, and merges the reports. Returns the elapsed seconds.
    static func perProcess<T>(_ items: [T], pid: (T) -> Int32, deadline: Date, into report: inout Report,
                              _ work: (WindowActuator, T) -> Void) -> Double {
        let start = Date()
        let groups = Array(Dictionary(grouping: items, by: pid).values)
        guard !groups.isEmpty else { return 0 }
        let lock = NSLock()
        var merged = Report()
        DispatchQueue.concurrentPerform(iterations: groups.count) { i in
            let actuator = WindowActuator(deadline: deadline)
            for item in groups[i] { work(actuator, item) }
            lock.lock()
            merged.merge(actuator.report)
            lock.unlock()
        }
        report.merge(merged)
        return Date().timeIntervalSince(start)
    }

    static let actionTimeout: Float = 1.0
    private let deadline: Date
    private var timeouts: [Int32: Int] = [:]
    private(set) var report = Report()

    init(deadline: Date) { self.deadline = deadline }

    private func usable(_ ref: WindowKey) -> Bool {
        if report.hung.contains(ref.pid) { return false }
        if Date() > deadline { report.skippedAfterDeadline += 1; return false }
        return true
    }

    private func note(_ err: AXError, _ ref: WindowKey) {
        guard err == .cannotComplete else { return }
        timeouts[ref.pid, default: 0] += 1
        if timeouts[ref.pid]! >= 2 { report.hung.insert(ref.pid) }
    }

    private func prepare(_ element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, Self.actionTimeout)
    }

    func minimize(_ ref: WindowKey, _ element: AXUIElement?) {
        guard let element, usable(ref) else { return }
        prepare(element)
        var err = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        if err != .success && err != .cannotComplete {
            // A window that is still in a restore animation can refuse; one
            // more try after the animation.
            usleep(300_000)
            err = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        }
        note(err, ref)
        // A timeout is a slow app, not a refusal: the next scan sees the
        // result and minimizes again if needed.
        if err == .success { report.minimized += 1 } else if err != .cannotComplete { report.refusedMinimize.append(ref) }
    }

    func restore(_ step: SwitchPlan.Restore, _ element: AXUIElement?) {
        guard let element, usable(step.window) else { return }
        prepare(element)
        if step.unminimize {
            let err = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            note(err, step.window)
            guard err == .success else { return }
            report.restored += 1
        }
        if let frame = step.frame { setFrame(frame, element, step.window) }
    }

    /// Position, size, then position again: a window that moves to a smaller
    /// display can be clamped by its size, and a size change can move it.
    func setFrame(_ frame: CGRect, _ element: AXUIElement, _ ref: WindowKey) {
        guard usable(ref) else { return }
        prepare(element)
        if let now = AX.frame(element), WindowRegistry.sameFrame(now, frame) { return }
        var err = AX.setPosition(element, frame.origin)
        note(err, ref)
        guard err != .cannotComplete else { return }
        err = AX.setSize(element, frame.size)
        note(err, ref)
        AX.setPosition(element, frame.origin)
        if let size = AX.size(element, kAXSizeAttribute),
           abs(size.width - frame.width) > 1 || abs(size.height - frame.height) > 1 {
            report.refusedSize.append(ref)
        }
        report.framesSet += 1
    }

    /// Raises the window and activates its app, so the keyboard goes to the
    /// workspace's front window. Uses the scan's short timeout: an app that
    /// is still animating its restore answers late, and the raise must not
    /// hold the switch.
    func raise(_ ref: WindowKey, _ element: AXUIElement?, activate: Bool) {
        guard let element, usable(ref) else { return }
        AXUIElementSetMessagingTimeout(element, WindowScanner.messagingTimeout)
        if activate { AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue) }
        note(AXUIElementPerformAction(element, kAXRaiseAction as CFString), ref)
        guard activate else { return }
        let pid = ref.pid
        DispatchQueue.main.async {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        }
    }
}
