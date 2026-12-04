import AppKit

extension NSView {
    /// True when the pointer is inside the visible part of the view now.
    ///
    /// Views with a hover state read this after a context menu closes. While
    /// a menu is open, the menu receives the pointer events and AppKit sends
    /// no `mouseExited` to the view. A pointer that moves to the menu and
    /// chooses an item there would otherwise leave the view in its hover
    /// state until the pointer enters and leaves it again.
    var isPointerInside: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        return visibleRect.contains(convert(inWindow, from: nil))
    }
}
