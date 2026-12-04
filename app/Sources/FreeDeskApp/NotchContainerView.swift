import AppKit

/// Fills the window and reports hover in/out so the app can expand or collapse.
/// The tracking area covers the whole current bounds, so once expanded, moving
/// down into the panel still counts as "inside" and it stays open.
final class NotchContainerView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    /// A right click anywhere on the notch (the subviews have no menu of
    /// their own, so the click reaches this view).
    var onRightClick: ((NSEvent) -> Void)?
    /// Last known pointer state, so a collapse deferred for some other reason can
    /// be re-armed only when the pointer really is outside.
    private(set) var isMouseInside = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds,
                               options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func rightMouseDown(with event: NSEvent) { onRightClick?(event) }

    override func mouseEntered(with event: NSEvent) { isMouseInside = true; onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { isMouseInside = false; onHoverChange?(false) }

    /// Reports an exit that AppKit did not send: the window shrank (a shorter
    /// page) and the pointer, which did not move, is now outside it.
    func syncHoverWithPointer() {
        guard isMouseInside, !isPointerInside else { return }
        isMouseInside = false
        onHoverChange?(false)
    }
}
