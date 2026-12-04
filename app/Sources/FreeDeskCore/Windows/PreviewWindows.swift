import CoreGraphics
import Foundation

/// One entry of `CGWindowListCopyWindowInfo`. Bounds are in global screen
/// coordinates with the origin at the top-left of the main display (the same
/// coordinates as the accessibility API).
public struct CGWindowRecord: Equatable, Sendable {
    public var windowId: UInt32
    public var pid: Int32
    public var layer: Int
    public var bounds: CGRect
    public var isOnScreen: Bool
    /// `kCGWindowName`; macOS gives it only with Screen Recording.
    public var title: String?
    public var alpha: Double

    public init(windowId: UInt32, pid: Int32, layer: Int = 0, bounds: CGRect, isOnScreen: Bool,
                title: String? = nil, alpha: Double = 1) {
        self.windowId = windowId
        self.pid = pid
        self.layer = layer
        self.bounds = bounds
        self.isOnScreen = isOnScreen
        self.title = title
        self.alpha = alpha
    }
}

/// One window of `kAXWindowsAttribute` for one process.
public struct AXWindowRecord: Equatable, Sendable {
    public var pid: Int32
    /// Position in the app's `kAXWindowsAttribute` list (front to back).
    public var index: Int
    /// From the private `_AXUIElementGetWindow`; `nil` when the call failed.
    public var windowId: UInt32?
    public var role: String?
    public var subrole: String?
    public var title: String?
    public var frame: CGRect?
    public var isMinimized: Bool

    public init(pid: Int32, index: Int, windowId: UInt32?, role: String? = "AXWindow",
                subrole: String? = "AXStandardWindow", title: String?, frame: CGRect?, isMinimized: Bool = false) {
        self.pid = pid
        self.index = index
        self.windowId = windowId
        self.role = role
        self.subrole = subrole
        self.title = title
        self.frame = frame
        self.isMinimized = isMinimized
    }
}

/// A window that the preview panel shows: the accessibility window paired
/// with its window-server entry when one was found.
public struct PreviewWindow: Equatable, Sendable {
    public var pid: Int32
    /// Window-server id; needed for a thumbnail. `nil` for an accessibility
    /// window that could not be paired.
    public var windowId: UInt32?
    /// Index into the process's accessibility windows; `nil` when the
    /// window comes only from the window list (no Accessibility, or the app
    /// did not answer). Without it, close, minimize and raise are not
    /// possible.
    public var axIndex: Int?
    public var title: String
    public var frame: CGRect?
    public var isMinimized: Bool
    /// The window server draws the window now (a capture is possible).
    public var isOnScreen: Bool

    public init(pid: Int32, windowId: UInt32?, axIndex: Int?, title: String, frame: CGRect?,
                isMinimized: Bool, isOnScreen: Bool) {
        self.pid = pid
        self.windowId = windowId
        self.axIndex = axIndex
        self.title = title
        self.frame = frame
        self.isMinimized = isMinimized
        self.isOnScreen = isOnScreen
    }

    /// Key for the thumbnail cache, when the window has a window-server id.
    public var cacheKey: WindowKey? { windowId.map { WindowKey(pid: pid, windowId: $0) } }
}

/// A window-server window of one process. Window ids are not reused while
/// the window server runs, the process id is added so a stale entry of a
/// quit app can be removed with the app.
public struct WindowKey: Hashable, Sendable {
    public var pid: Int32
    public var windowId: UInt32
    public init(pid: Int32, windowId: UInt32) {
        self.pid = pid
        self.windowId = windowId
    }
}

/// Pairs accessibility windows with window-server windows and chooses which
/// windows a Dock entry's preview shows.
///
/// Rules:
/// - An accessibility window with a window id (from `_AXUIElementGetWindow`)
///   is paired with the window-server entry of the same id and process.
/// - An accessibility window without a window id is paired with an unpaired
///   layer-0 entry of the same process whose bounds match its frame within
///   1 point (and whose title matches, when both have one). Every id that an
///   accessibility window names exactly is reserved first, so a fallback
///   never takes a window that another accessibility window owns (two
///   windows snapped to the same frame would otherwise share one image).
/// - Only standard windows and dialogs count (`AXStandardWindow`,
///   `AXDialog`); floating palettes, sheets and system dialogs do not.
///   Windows smaller than 40 × 40 points do not count.
/// - For a process that answered accessibility, unpaired window-server
///   entries are left out: apps keep invisible helper windows at layer 0.
///   For a process that did not answer (no Accessibility permission, or the
///   app hangs), its on-screen layer-0 entries are used.
/// - Order: the app's own front-to-back order, minimized windows last.
/// - Title: the accessibility title, else the window-server title, else
///   `fallbackTitle` (the app name).
///
/// Accessibility lists only the windows of the current macOS Space and the
/// minimized windows; windows on other Spaces are not shown.
public enum WindowPairing {
    public static let countedSubroles: Set<String> = ["AXStandardWindow", "AXDialog"]
    public static let minimumSide: CGFloat = 40

    /// `axWindows[pid] == nil` means the process gave no accessibility
    /// answer; an empty list means it answered and has no windows.
    public static func previewWindows(pids: [Int32], axWindows: [Int32: [AXWindowRecord]],
                                      cgWindows: [CGWindowRecord], fallbackTitle: String) -> [PreviewWindow] {
        var result: [PreviewWindow] = []
        for pid in pids {
            let cg = cgWindows.filter { $0.pid == pid }
            if let ax = axWindows[pid] {
                result += pair(ax: ax, cg: cg, pid: pid, fallbackTitle: fallbackTitle)
            } else {
                result += cg.filter { $0.layer == 0 && $0.isOnScreen && $0.alpha > 0 && large($0.bounds) }
                    .map { PreviewWindow(pid: pid, windowId: $0.windowId, axIndex: nil,
                                         title: nonEmpty($0.title) ?? fallbackTitle, frame: $0.bounds,
                                         isMinimized: false, isOnScreen: true) }
            }
        }
        // Stable: front-to-back within each process, minimized last overall.
        let open = result.filter { !$0.isMinimized }
        let minimized = result.filter { $0.isMinimized }
        return open + minimized
    }

    static func pair(ax: [AXWindowRecord], cg: [CGWindowRecord], pid: Int32, fallbackTitle: String) -> [PreviewWindow] {
        let cgIds = Set(cg.map(\.windowId))
        // Exact ids first: reserved before any frame fallback.
        var used = Set(ax.filter(counts).compactMap(\.windowId).filter(cgIds.contains))
        var out: [PreviewWindow] = []
        for w in ax.sorted(by: { $0.index < $1.index }) {
            guard counts(w) else { continue }
            var match: CGWindowRecord?
            if let id = w.windowId, let m = cg.first(where: { $0.windowId == id }) {
                match = m
            } else if w.windowId == nil, let frame = w.frame {
                match = cg.first { c in
                    c.layer == 0 && !used.contains(c.windowId) && same(c.bounds, frame)
                        && (nonEmpty(c.title) == nil || nonEmpty(w.title) == nil || c.title == w.title)
                }
            }
            if let m = match { used.insert(m.windowId) }
            // An id that no server window has cannot be captured; keep it
            // only for the actions (it is unique to this window).
            let id = match?.windowId ?? w.windowId
            out.append(PreviewWindow(pid: pid, windowId: id, axIndex: w.index,
                                     title: nonEmpty(w.title) ?? nonEmpty(match?.title) ?? fallbackTitle,
                                     frame: w.frame ?? match?.bounds,
                                     isMinimized: w.isMinimized,
                                     isOnScreen: !w.isMinimized && (match?.isOnScreen ?? false)))
        }
        return out
    }

    static func counts(_ w: AXWindowRecord) -> Bool {
        guard w.role == nil || w.role == "AXWindow" else { return false }
        guard let subrole = w.subrole, countedSubroles.contains(subrole) else { return false }
        if let f = w.frame, !w.isMinimized, !large(f) { return false }
        return true
    }

    static func large(_ r: CGRect) -> Bool { r.width >= minimumSide && r.height >= minimumSide }

    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s
    }
}
