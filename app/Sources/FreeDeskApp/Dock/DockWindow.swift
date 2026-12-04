import AppKit
import FreeDeskCore

/// The Dock's window on one display.
///
/// A borderless, non-activating panel at the status-bar level, above normal
/// windows. It is on every Space (`canJoinAllSpaces`, `stationary`) and not
/// `fullScreenAuxiliary`. That alone does not keep it out of another app's
/// full-screen Space on macOS 27.2 (checked live in P3), so the Dock also
/// hides itself on a display that shows a full-screen window
/// (`FullScreenDetector`). Clicks do not activate FreeDesk; scroll events
/// reach it while another app is active.
final class DockWindow: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: DockMetrics.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A thin, almost transparent window along the bottom edge of a display.
/// With `visibility` = `auto-hide`, the pointer reaching it shows the Dock.
final class DockEdgeTrigger: NSPanel {
    var onEnter: (() -> Void)?
    private let view = TriggerView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 2),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isOpaque = false
        // Fully transparent pixels let mouse events through; 1 % keeps the
        // window able to receive them while it cannot be seen.
        backgroundColor = NSColor(white: 0, alpha: 0.01)
        hasShadow = false
        isReleasedWhenClosed = false
        contentView = view
        view.onEnter = { [weak self] in self?.onEnter?() }
    }

    override var canBecomeKey: Bool { false }

    private final class TriggerView: NSView {
        var onEnter: (() -> Void)?
        private var area: NSTrackingArea?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }
        override func mouseEntered(with event: NSEvent) { onEnter?() }
    }
}
