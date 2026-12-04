import CoreGraphics
import Foundation

/// A window that is on screen now (on a visible Space), as
/// `CGWindowListCopyWindowInfo` and the accessibility API report it.
public struct ScreenWindow: Equatable, Sendable {
    public var pid: Int32
    /// Window layer; normal app windows are on layer 0.
    public var layer: Int
    /// Bounds in accessibility coordinates (top-left origin, y down).
    public var bounds: CGRect
    /// The window's `AXFullScreen` value: `nil` when it is not known (no
    /// Accessibility, or the window is not one of the app's AX windows).
    public var axFullScreen: Bool?

    public init(pid: Int32, layer: Int, bounds: CGRect, axFullScreen: Bool? = nil) {
        self.pid = pid
        self.layer = layer
        self.bounds = bounds
        self.axFullScreen = axFullScreen
    }
}

/// Decides whether a display shows an app in full screen.
///
/// On macOS 27.2 a window at the status-bar level that joins all Spaces is
/// also shown in another app's full-screen Space, even without
/// `fullScreenAuxiliary` (checked live in P3). FreeDesk therefore hides the
/// Dock on a display while that display shows a full-screen window.
public enum FullScreenDetector {
    /// True when an on-screen normal window on the display is in full screen:
    /// its `AXFullScreen` is true, or (when that is unknown) the normal
    /// windows of one process together cover the whole display below the
    /// menu bar, which only happens in a full-screen Space.
    public static func isFullScreen(display: CGRect, menuBarHeight: CGFloat, windows: [ScreenWindow]) -> Bool {
        let onDisplay = windows.filter { $0.layer == 0 && intersectionArea($0.bounds, display) > 0.5 * area($0.bounds) }
        if onDisplay.contains(where: { $0.axFullScreen == true }) { return true }
        let byPid = Dictionary(grouping: onDisplay.filter { $0.axFullScreen == nil }, by: \.pid)
        let content = CGRect(x: display.minX, y: display.minY + menuBarHeight, width: display.width,
                             height: display.height - menuBarHeight)
        for (_, group) in byPid {
            let union = group.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
            if union.minX <= content.minX + 1, union.maxX >= content.maxX - 1,
               union.minY <= content.minY + 1, union.maxY >= content.maxY - 1 {
                return true
            }
        }
        return false
    }

    static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
    static func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat { area(a.intersection(b)) }
}
