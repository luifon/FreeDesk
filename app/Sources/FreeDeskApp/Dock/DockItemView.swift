import AppKit
import FreeDeskCore

/// What one Dock item shows.
struct DockItemAppearance: Equatable {
    /// The name shown above the icon on hover.
    var label: String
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

    /// The Dock started dragging this control (`DockBarView`): the press
    /// does not end in a click.
    func cancelPress() { isPressed = false }

    /// Subclasses redraw their border here.
    func hoverChanged() {}
    var pressed: Bool { isPressed }
}

/// An app, folder or link in the Dock: the icon as high as the bar allows
/// (`DockMetrics.appIconSize`), the running dot below it and the badge at
/// its top-right corner. The item shows no name; the name shows above the
/// icon while the pointer is on it (`DockHoverLabel`). The hover state is a
/// rounded box with the accent border behind the icon.
final class DockItemView: DockControlView {
    let id: String
    private let box = CALayer()
    private let iconLayer = CALayer()
    private let dot = CALayer()
    private let badgeLayer = CALayer()
    private let badgeText = CATextLayer()
    private(set) var itemAppearance: DockItemAppearance

    init(id: String, icon: NSImage?, appearance: DockItemAppearance) {
        self.id = id
        self.itemAppearance = appearance
        let w = DockMetrics.appItemWidth, side = DockMetrics.appIconSize
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: DockMetrics.appItemHeight))
        let scale = NSScreen.main?.backingScaleFactor ?? 2

        // Flipped coordinates: the icon at the top, the dot at the bottom.
        let iconRect = CGRect(x: ((w - side) / 2).rounded(), y: DockMetrics.itemTop, width: side, height: side)
        box.frame = iconRect.insetBy(dx: -1, dy: -1)
        box.cornerRadius = DockStyle.itemRadius + 2
        box.borderWidth = 1
        layer?.addSublayer(box)

        iconLayer.frame = iconRect
        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contentsScale = scale
        setIcon(icon)
        layer?.addSublayer(iconLayer)

        dot.frame = CGRect(x: (w / 2 - 2).rounded(), y: iconRect.maxY + 3, width: 4, height: 4)
        dot.cornerRadius = 2
        dot.backgroundColor = DockStyle.running.cgColor
        layer?.addSublayer(dot)

        badgeLayer.backgroundColor = DockStyle.badge.cgColor
        badgeLayer.cornerRadius = DockBadgeMetrics.height / 2
        badgeText.font = Self.badgeFont
        badgeText.fontSize = DockBadgeMetrics.fontSize
        badgeText.foregroundColor = NSColor.white.cgColor
        badgeText.alignmentMode = .center
        badgeText.contentsScale = scale
        badgeLayer.addSublayer(badgeText)
        layer?.addSublayer(badgeLayer)

        hoverChanged()
        apply(itemAppearance)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func setIcon(_ icon: NSImage?) {
        guard let icon else { iconLayer.contents = nil; return }
        let side = DockMetrics.appIconSize * (NSScreen.main?.backingScaleFactor ?? 2)
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        iconLayer.contents = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// The name shown above the icon on hover.
    var hoverName: String { itemAppearance.label }

    /// The macOS Dock's badge font (`DockBadgeMetrics`).
    static let badgeFont = NSFont.systemFont(ofSize: DockBadgeMetrics.fontSize, weight: .regular)

    /// The key of the icon shown now (`setIcon(_:key:)`), so a group tile
    /// draws its icon again only when its apps change.
    private(set) var iconKey: String?

    func setIcon(_ icon: NSImage?, key: String) {
        guard key != iconKey else { return }
        iconKey = key
        setIcon(icon)
    }

    /// A dragged app is over this item and drops onto it (a new group, or
    /// into this group): the item shows the accent border and a lighter box.
    var isDropTarget = false {
        didSet { if isDropTarget != oldValue { hoverChanged() } }
    }

    func apply(_ a: DockItemAppearance) {
        itemAppearance = a
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        toolTip = nil
        dot.isHidden = !a.isRunning
        if let badge = a.badge, !badge.isEmpty {
            let text = String(badge.prefix(DockBadgeMetrics.maxCharacters))
            let textWidth = (text as NSString).size(withAttributes: [.font: Self.badgeFont]).width
            let frame = DockBadgeMetrics.frame(textWidth: textWidth, itemWidth: bounds.width, iconTop: DockMetrics.itemTop)
            badgeLayer.frame = frame
            // The text layer starts at the line's top; it is placed so the
            // middle of a digit (cap height) is the middle of the badge.
            let f = Self.badgeFont
            let lineHeight = (f.ascender - f.descender).rounded(.up)
            let digitMiddleFromTop = f.ascender - f.capHeight / 2
            badgeText.frame = CGRect(x: 0, y: (frame.height / 2 - digitMiddleFromTop - DockBadgeMetrics.textRaise).rounded(toPlaces: 2),
                                     width: frame.width, height: lineHeight)
            badgeText.string = text
            badgeLayer.isHidden = false
        } else {
            badgeLayer.isHidden = true
        }
        CATransaction.commit()
        if isHovered { DockHoverLabel.shared.show(a.label, above: self) }
    }

    override func hoverChanged() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let lit = isHovered || isDropTarget
        box.borderColor = (lit ? DockStyle.hover : NSColor.clear).cgColor
        box.borderWidth = isDropTarget ? 2 : 1
        box.backgroundColor = (isDropTarget ? DockStyle.item.mixed(with: .white, 0.15)
                               : isHovered ? (pressed ? DockStyle.item.mixed(with: .black, 0.4) : DockStyle.item)
                               : NSColor.clear).cgColor
        CATransaction.commit()
        if isHovered && !isDragging { DockHoverLabel.shared.show(itemAppearance.label, above: self) }
        else { DockHoverLabel.shared.hide(from: self) }
    }

    /// The item is being dragged (`DockBarView`): no name label.
    var isDragging = false {
        didSet { if isDragging { DockHoverLabel.shared.hide(from: self) } else { hoverChanged() } }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { DockHoverLabel.shared.hide(from: self) }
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

/// The line that shows where an app dragged from a group's panel lands in
/// the Dock row.
final class DockInsertMarker: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 2, height: DockMetrics.separatorHeight))
        wantsLayer = true
        layer?.backgroundColor = DockStyle.hover.cgColor
        layer?.cornerRadius = 1
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

enum DockMetricsApp {
    static let itemSize: CGFloat = DockMetrics.itemSize
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let m = pow(10, CGFloat(places))
        return (self * m).rounded() / m
    }
}
