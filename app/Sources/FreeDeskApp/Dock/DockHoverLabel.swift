import AppKit
import FreeDeskCore

/// The name of a Dock item, shown in a small label above the item while the
/// pointer is on it (as in the macOS Dock). Dock items show no name below
/// the icon, so the icons can be as large as the bar allows.
///
/// One label for every Dock: a borderless window that ignores the mouse, on
/// every Space, above the Dock window. A window preview panel opens above
/// the label (`reservedHeight`), so the name stays visible.
@MainActor
final class DockHoverLabel {
    static let shared = DockHoverLabel()

    private let window: NSPanel
    private let field = NSTextField(labelWithString: "")
    private weak var anchor: NSView?
    /// Distance between the Dock window's top edge and the label.
    private static let gap: CGFloat = 6
    private static let padding = NSSize(width: 9, height: 4)

    /// The height that a label takes above the Dock window (label and
    /// gap). Preview panels open this much higher, also while no label
    /// shows, so a panel does not move when the label appears or hides.
    var reservedHeight: CGFloat { labelHeight + Self.gap }

    /// Height of the label window: one line of text and the padding.
    private var labelHeight: CGFloat {
        ceil(field.font.map { NSLayoutManager().defaultLineHeight(for: $0) } ?? 14) + 2 * Self.padding.height
    }

    private init() {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 20),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false

        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = Theme.surface.cgColor
        box.layer?.borderColor = Theme.border.cgColor
        box.layer?.borderWidth = 1
        box.layer?.cornerRadius = 6
        field.font = Theme.mono(11)
        field.textColor = Theme.ink
        field.lineBreakMode = .byTruncatingTail
        box.addSubview(field)
        window.contentView = box
    }

    /// Shows `text` above `view` (a Dock item).
    func show(_ text: String, above view: NSView) {
        anchor = view
        field.stringValue = text
        place(above: view)
    }

    /// Hides the label if it belongs to `view`.
    func hide(from view: NSView) {
        guard anchor === view else { return }
        anchor = nil
        window.orderOut(nil)
    }

    private func place(above view: NSView) {
        guard let dockWindow = view.window, let screen = dockWindow.screen, !view.isHidden else {
            window.orderOut(nil)
            return
        }
        field.sizeToFit()
        let textSize = field.frame.size
        let maxWidth: CGFloat = 320
        let size = NSSize(width: min(maxWidth, ceil(textSize.width) + 2 * Self.padding.width), height: labelHeight)
        field.frame = NSRect(x: Self.padding.width, y: ((labelHeight - ceil(textSize.height)) / 2).rounded(),
                             width: size.width - 2 * Self.padding.width, height: ceil(textSize.height))
        let anchorRect = dockWindow.convertToScreen(view.convert(view.bounds, to: nil))
        var x = (anchorRect.midX - size.width / 2).rounded()
        x = max(screen.frame.minX + 4, min(screen.frame.maxX - size.width - 4, x))
        window.setFrame(NSRect(x: x, y: dockWindow.frame.maxY + Self.gap, width: size.width, height: size.height),
                        display: true)
        window.orderFrontRegardless()
    }
}
