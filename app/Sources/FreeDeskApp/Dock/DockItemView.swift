import AppKit
import FreeDeskCore

/// What one Dock item shows.
struct DockItemAppearance: Equatable {
    var label: String
    /// Tooltip: the app name, folder path or link URL.
    var help: String
    var isRunning: Bool
    var badge: String?
}

/// Base for every clickable element in the Dock row: hover border, pointer
/// cursor, click and right-click.
///
/// Tracking areas use `.activeAlways` because FreeDesk is never the active
/// app while the pointer is on its Dock.
class DockControlView: NSView, PointerHoverSyncing {
    var onClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    /// Pointer entered (true) or left (false) the control; the Dock uses it
    /// for window previews.
    var onHoverChanged: ((Bool) -> Void)?
    private(set) var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            hoverChanged()
            onHoverChanged?(isHovered)
        }
    }
    private var isPressed = false { didSet { if isPressed != oldValue { hoverChanged() } } }
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; NSCursor.pointingHand.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false; NSCursor.arrow.set() }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { openMenu(event); return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func rightMouseDown(with event: NSEvent) { openMenu(event) }

    /// `onRightClick` shows a context menu and returns when the menu closes.
    /// The hover state is then set from the pointer position, because no
    /// `mouseExited` arrives while the menu is open (`isPointerInside`).
    private func openMenu(_ event: NSEvent) {
        onRightClick?(event)
        isPressed = false
        syncHoverWithPointer()
        (isHovered ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    func syncHoverWithPointer() {
        let inside = isPointerInside
        if !inside { isPressed = false }
        isHovered = inside
    }

    /// Subclasses redraw their border here.
    func hoverChanged() {}
    var pressed: Bool { isPressed }
}

/// An app, folder or link in the Dock: a 46 × 46 box with the icon, a short
/// label, the running dot below it and the badge at its top-right corner.
final class DockItemView: DockControlView {
    let id: String
    private let box = CALayer()
    private let iconLayer = CALayer()
    private let labelLayer = CATextLayer()
    private let dot = CALayer()
    private let badgeLayer = CALayer()
    private let badgeText = CATextLayer()
    private(set) var itemAppearance: DockItemAppearance

    init(id: String, icon: NSImage?, appearance: DockItemAppearance) {
        self.id = id
        self.itemAppearance = appearance
        let s = DockMetricsApp.itemSize
        super.init(frame: NSRect(x: 0, y: 0, width: s, height: s))
        let scale = NSScreen.main?.backingScaleFactor ?? 2

        box.frame = bounds
        box.cornerRadius = DockStyle.itemRadius
        box.backgroundColor = DockStyle.item.cgColor
        box.borderWidth = 1
        box.borderColor = DockStyle.itemBorder.cgColor
        layer?.addSublayer(box)

        iconLayer.frame = CGRect(x: (s - 30) / 2, y: 3, width: 30, height: 30)
        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contentsScale = scale
        setIcon(icon)
        layer?.addSublayer(iconLayer)

        labelLayer.frame = CGRect(x: 1, y: s - 12, width: s - 2, height: 11)
        labelLayer.font = DockStyle.mono(7.5)
        labelLayer.fontSize = 7.5
        labelLayer.foregroundColor = DockStyle.label.cgColor
        labelLayer.alignmentMode = .center
        labelLayer.truncationMode = .end
        labelLayer.contentsScale = scale
        layer?.addSublayer(labelLayer)

        dot.frame = CGRect(x: s / 2 - 2, y: s + 1, width: 4, height: 4)
        dot.cornerRadius = 2
        dot.backgroundColor = DockStyle.running.cgColor
        layer?.addSublayer(dot)

        badgeLayer.backgroundColor = DockStyle.badge.cgColor
        badgeLayer.cornerRadius = 7
        badgeText.font = NSFont.systemFont(ofSize: 9, weight: .semibold)
        badgeText.fontSize = 9
        badgeText.foregroundColor = NSColor.white.cgColor
        badgeText.alignmentMode = .center
        badgeText.contentsScale = scale
        badgeLayer.addSublayer(badgeText)
        layer?.addSublayer(badgeLayer)

        apply(itemAppearance)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func setIcon(_ icon: NSImage?) {
        guard let icon else { iconLayer.contents = nil; return }
        var rect = CGRect(x: 0, y: 0, width: 60, height: 60)
        iconLayer.contents = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    func apply(_ a: DockItemAppearance) {
        itemAppearance = a
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        labelLayer.string = DockLabels.fit(a.label)
        toolTip = a.help
        dot.isHidden = !a.isRunning
        if let badge = a.badge, !badge.isEmpty {
            let text = String(badge.prefix(4))
            let width = max(14, (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 9, weight: .semibold)]).width + 10)
            badgeLayer.frame = CGRect(x: bounds.width + 5 - width, y: -5, width: width, height: 14)
            badgeText.frame = CGRect(x: 0, y: 1, width: width, height: 12)
            badgeText.string = text
            badgeLayer.isHidden = false
        } else {
            badgeLayer.isHidden = true
        }
        CATransaction.commit()
    }

    override func hoverChanged() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        box.borderColor = (isHovered ? DockStyle.hover : DockStyle.itemBorder).cgColor
        box.backgroundColor = (pressed ? DockStyle.item.mixed(with: .black, 0.4) : DockStyle.item).cgColor
        CATransaction.commit()
    }
}

/// A widget slot that has no widget view yet: the widget id and "not
/// available", in the tile style of the mock.
final class DockPlaceholderTile: NSView {
    init(widgetId: String, width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: DockMetricsApp.itemSize))
        wantsLayer = true
        layer?.backgroundColor = DockStyle.tile.cgColor
        layer?.cornerRadius = DockStyle.tileRadius
        layer?.borderWidth = 1
        layer?.borderColor = DockStyle.itemBorder.cgColor
        toolTip = "The widget \"\(widgetId)\" is not available in this FreeDesk build."

        let key = NSTextField(labelWithString: widgetId.uppercased())
        key.font = DockStyle.mono(8.5)
        key.textColor = DockStyle.label
        key.lineBreakMode = .byTruncatingTail
        let value = NSTextField(labelWithString: width >= 100 ? "not available" : "n/a")
        value.font = DockStyle.mono(10)
        value.textColor = DockStyle.label
        value.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [key, value])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.frame = bounds.insetBy(dx: 8, dy: 6)
        stack.autoresizingMask = [.width, .height]
        addSubview(stack)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// The 1-point line between groups of the Dock row.
final class DockSeparatorView: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 42))
        wantsLayer = true
        layer?.backgroundColor = DockStyle.barBorder.cgColor
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

enum DockMetricsApp {
    static let itemSize: CGFloat = 46
}
