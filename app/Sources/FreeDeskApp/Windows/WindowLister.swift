import AppKit
import ApplicationServices
import FreeDeskCore
import FreeDeskPrivateApi

/// A preview window with its accessibility element (for close, minimize
/// and raise).
struct ListedWindow {
    var window: PreviewWindow
    var element: AXUIElement?
}

/// The windows of a Dock entry's processes, read from the window server
/// (`CGWindowListCopyWindowInfo`) and from Accessibility
/// (`kAXWindowsAttribute`), paired by `WindowPairing`.
///
/// Runs on a background queue. Each accessibility call waits at most 0.3 s,
/// and one listing has a total budget of 1 second: when it is used up, the
/// remaining processes (and a process whose window reads were cut off)
/// count as not answering, and their windows come from the window server.
/// So an app that stops answering cannot hold the queue for long.
enum WindowLister {
    struct Listing {
        var windows: [ListedWindow]
        var accessibility: Bool
    }

    static let budget: TimeInterval = 1

    static func list(pids: [pid_t], fallbackTitle: String) -> Listing {
        let deadline = Date().addingTimeInterval(budget)
        let trusted = AXIsProcessTrusted()
        let cg = windowServerWindows(pids: Set(pids))
        var axRecords: [Int32: [AXWindowRecord]] = [:]
        var elements: [Int32: [AXUIElement]] = [:]
        if trusted {
            for pid in pids {
                guard Date() < deadline, let (records, list) = accessibilityWindows(pid: pid, deadline: deadline) else { continue }
                // An app whose accessibility answer misses windows that are
                // on screen (seen on macOS 27.2 as a successful empty list,
                // P5 review): its cards come from the window server, as for
                // an app that does not answer.
                let onScreen = cg.filter { $0.pid == pid && $0.layer == 0 && $0.isOnScreen && $0.alpha > 0 }
                    .map { (id: $0.windowId, bounds: $0.bounds) }
                if !WindowCoverage.missing(accessibility: Set(records.compactMap(\.windowId)), onScreen: onScreen).isEmpty {
                    continue
                }
                axRecords[pid] = records
                elements[pid] = list
            }
        }
        let windows = WindowPairing.previewWindows(pids: pids, axWindows: axRecords, cgWindows: cg,
                                                   fallbackTitle: fallbackTitle)
        let listed = windows.map { w -> ListedWindow in
            var element: AXUIElement?
            if let i = w.axIndex, let list = elements[w.pid], i < list.count { element = list[i] }
            return ListedWindow(window: w, element: element)
        }
        return Listing(windows: listed, accessibility: trusted)
    }

    /// Every window of the processes, on screen or not (minimized windows
    /// and windows on other Spaces are in the list with on-screen false).
    static func windowServerWindows(pids: Set<pid_t>) -> [CGWindowRecord] {
        guard let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  let b = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
            return CGWindowRecord(windowId: number, pid: pid,
                                  layer: info[kCGWindowLayer as String] as? Int ?? 0,
                                  bounds: bounds,
                                  isOnScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false,
                                  title: info[kCGWindowName as String] as? String,
                                  alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// `nil` when the process does not answer, or when the budget ends
    /// before every window was read.
    static func accessibilityWindows(pid: pid_t, deadline: Date) -> ([AXWindowRecord], [AXUIElement])? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var raw: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw)
        if err == .noValue || err == .attributeUnsupported { return ([], []) }
        guard err == .success, let windows = raw as? [AXUIElement] else { return nil }
        var records: [AXWindowRecord] = []
        for (i, w) in windows.enumerated() {
            guard Date() < deadline else {
                freedeskLog("previews: pid \(pid) did not answer within the listing budget; using the window server's list")
                return nil
            }
            AXUIElementSetMessagingTimeout(w, 0.3)
            records.append(AXWindowRecord(pid: pid, index: i, windowId: windowId(w),
                                          role: AX.string(w, kAXRoleAttribute),
                                          subrole: AX.string(w, kAXSubroleAttribute),
                                          title: AX.string(w, kAXTitleAttribute),
                                          frame: AX.frame(w),
                                          isMinimized: (AX.value(w, kAXMinimizedAttribute) as Bool?) ?? false))
        }
        return (records, windows)
    }

    /// The window-server id of an accessibility window (private
    /// `_AXUIElementGetWindow`, declared in `FreeDeskPrivateApi`).
    static func windowId(_ element: AXUIElement) -> UInt32? {
        var id: UInt32 = 0
        guard _AXUIElementGetWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }
}

/// Close, minimize and bring forward one window of another app through
/// Accessibility. Called on the preview queue.
enum WindowActions {
    /// Presses the window's close button. Returns false when the window has
    /// no close button or the press failed.
    @discardableResult
    static func close(_ window: AXUIElement) -> Bool {
        guard let button: AXUIElement = AX.value(window, kAXCloseButtonAttribute) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    @discardableResult
    static func setMinimized(_ window: AXUIElement, _ on: Bool) -> Bool {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }

    /// Restores a minimized window, makes it the app's main window, raises
    /// it and activates the app. macOS 14 and later may refuse activation
    /// from an app that is not active; then the app's `AXFrontmost` is set
    /// and the window raised again.
    static func bringForward(_ window: AXUIElement, pid: pid_t) {
        if (AX.value(window, kAXMinimizedAttribute) as Bool?) == true { setMinimized(window, false) }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        DispatchQueue.main.async {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        }
        usleep(250_000)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        if (AX.value(app, kAXFrontmostAttribute) as Bool?) != true {
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }
}
