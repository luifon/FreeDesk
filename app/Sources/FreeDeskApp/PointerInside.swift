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
        // `visibleRect` is not limited to `bounds` when the view does not
        // clip to its bounds (`clipsToBounds = false`, as Dock items are).
        return bounds.intersection(visibleRect).contains(convert(inWindow, from: nil))
    }
}

/// A view whose hover state follows the pointer.
///
/// AppKit sends `mouseEntered` and `mouseExited` only when the pointer moves.
/// When the Dock row scrolls or is laid out again under a pointer that does
/// not move, a tile that moved away keeps its hover state and the tile that
/// is now under the pointer does not get it. The Dock calls
/// `syncHoverWithPointer()` on each of its items after such a change.
@MainActor
protocol PointerHoverSyncing: NSView {
    /// Sets the hover state from the pointer position (`isPointerInside`).
    func syncHoverWithPointer()
}
