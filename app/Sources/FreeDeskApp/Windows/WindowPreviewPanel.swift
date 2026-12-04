import AppKit
import FreeDeskCore

/// Colors of the preview panel, from the approved mock (`#preview`, `.pv`).
enum PreviewStyle {
    /// Panel background (`--bg`).
    static let background = NSColor(hex: 0x0a0a0a)
    /// Panel and image borders (`--line2`).
    static let line = NSColor(hex: 0x303030)
    /// Image box background where no image is drawn.
    static let imageBox = NSColor(hex: 0x1e2229)
    /// Hover border: a click on this card acts (`--amber`).
    static let hover = DockStyle.hover
    static let ink = DockStyle.ink
    static let faint = DockStyle.label
    /// Close button (the macOS close color).
    static let close = NSColor(hex: 0xff5f57)
    /// Minimize button (the macOS minimize color).
    static let minimize = NSColor(hex: 0xfebc2e)
}

/// What the image box of a card shows.
enum PreviewImageState {
    case image(CGImage)
    /// No image; the text says why ("capturing", "Screen Recording off", …).
    case text(String)
}

/// The panel above a Dock item with one card per window.
///
/// A borderless, non-activating panel one level above the Dock window, on
/// every Space. Clicks reach it without activating FreeDesk.
final class WindowPreviewPanel: NSPanel {
    let root = PreviewRootView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 140),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        appearance = NSAppearance(named: .darkAqua)
        contentView = root
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Callbacks of the panel's controls.
struct PreviewActions {
    var select: (Int) -> Void
    var close: (Int) -> Void
    var minimize: (Int) -> Void
    var openSettings: (PreviewNote) -> Void
    /// Right-click on a card: the card's menu (P5: "Move to <workspace>").
    var menu: (Int, NSEvent, NSView) -> Void = { _, _, _ in }
}

/// Background, border, the row of cards and the permission notes.
final class PreviewRootView: NSView {
    var onPointerEnter: (() -> Void)?
    var onPointerExit: (() -> Void)?
    /// The row of cards scrolled sideways.
    var onRowScroll: (() -> Void)?
    private let scroll = DockScrollView()
    private let row = NSView()
    private var cards: [PreviewCardView] = []
    private var notes: [PreviewNoteView] = []
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = PreviewStyle.background.cgColor
        layer?.borderColor = PreviewStyle.line.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 10
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.documentView = row
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(rowScrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(scroll)
    }

    @objc private func rowScrolled() { onRowScroll?() }

    /// Horizontal scroll position of the row of cards.
    var rowOffset: CGFloat { scroll.contentView.bounds.origin.x }
    /// Visible width of the row of cards.
    var rowViewWidth: CGFloat { scroll.contentView.bounds.width }

    /// Removes every card (and its image).
    func clear() {
        cards.forEach { $0.removeFromSuperview() }
        notes.forEach { $0.removeFromSuperview() }
        cards = []
        notes = []
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { onPointerEnter?() }
    override func mouseExited(with event: NSEvent) { onPointerExit?() }

    /// Builds the cards. `images[i]` is the image state of `content.cards[i]`.
    func show(_ content: PreviewContent, images: [PreviewImageState], layout: WindowPreviewLayout.Result,
              actions: PreviewActions) {
        clear()
        let p = WindowPreviewLayout.padding
        var x: CGFloat = 0
        for (i, card) in content.cards.enumerated() {
            let view = PreviewCardView(width: layout.cardWidth, imageHeight: layout.imageHeight)
            view.configure(title: card.title, detail: card.detail, hasActions: card.hasActions)
            view.setImage(images.indices.contains(i) ? images[i] : .text(""))
            view.onSelect = { actions.select(i) }
            view.onClose = { actions.close(i) }
            view.onMinimize = { actions.minimize(i) }
            view.onRightClick = { [weak view] event in
                guard let view else { return }
                actions.menu(i, event, view)
            }
            view.minimizeEnabled = !card.window.isMinimized
            view.frame.origin = CGPoint(x: x, y: 0)
            row.addSubview(view)
            cards.append(view)
            x += layout.cardWidth + WindowPreviewLayout.gap
        }
        if let other = content.other {
            let view = PreviewCardView(width: layout.cardWidth, imageHeight: layout.imageHeight)
            view.configureOther(other)
            view.frame.origin = CGPoint(x: x, y: 0)
            row.addSubview(view)
            cards.append(view)
        }
        let cardHeight = layout.imageHeight + (WindowPreviewLayout.cardHeight - WindowPreviewLayout.imageHeight)
        row.frame = NSRect(x: 0, y: 0, width: layout.contentWidth, height: cardHeight)
        scroll.frame = NSRect(x: p, y: p, width: layout.panelSize.width - 2 * p, height: cardHeight)
        scroll.contentView.scroll(to: .zero)
        var y = p + cardHeight
        for note in content.notes {
            let view = PreviewNoteView(note: note)
            view.onClick = { actions.openSettings(note) }
            view.frame = NSRect(x: p, y: y, width: layout.panelSize.width - 2 * p, height: WindowPreviewLayout.noteHeight)
            addSubview(view)
            notes.append(view)
            y += WindowPreviewLayout.noteHeight
        }
    }

    func setImage(_ state: PreviewImageState, at index: Int) {
        guard cards.indices.contains(index) else { return }
        cards[index].setImage(state)
    }
}

/// One window: image box with close and minimize buttons, title, display.
final class PreviewCardView: NSView {
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onMinimize: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var minimizeEnabled = true { didSet { minimizeButton.isHidden = !minimizeEnabled || !hasActions } }

    private let box = FlippedView()
    private let imageLayer = CALayer()
    private let boxText = NSTextField(labelWithString: "")
    private let titleField = NSTextField(labelWithString: "")
    private let detailField = NSTextField(labelWithString: "")
    private let closeButton = PreviewDotButton(color: PreviewStyle.close, symbol: "xmark", help: "Close this window")
    private let minimizeButton = PreviewDotButton(color: PreviewStyle.minimize, symbol: "minus", help: "Minimize this window")
    private var tracking: NSTrackingArea?
    private var hasActions = false
    private var selectable = true
    private var isHovered = false { didSet { updateBorder() } }

    init(width: CGFloat, imageHeight: CGFloat) {
        let height = imageHeight + (WindowPreviewLayout.cardHeight - WindowPreviewLayout.imageHeight)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let scale = NSScreen.main?.backingScaleFactor ?? 2

        box.frame = NSRect(x: 0, y: 0, width: width, height: imageHeight)
        box.wantsLayer = true
        box.layer?.backgroundColor = PreviewStyle.imageBox.cgColor
        box.layer?.cornerRadius = 6
        box.layer?.borderWidth = 1
        box.layer?.borderColor = PreviewStyle.line.cgColor
        box.layer?.masksToBounds = true
        imageLayer.frame = box.bounds.insetBy(dx: 1, dy: 1)
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.contentsScale = scale
        box.layer?.addSublayer(imageLayer)
        addSubview(box)

        boxText.font = DockStyle.mono(9)
        boxText.textColor = PreviewStyle.faint
        boxText.alignment = .center
        boxText.maximumNumberOfLines = 2
        boxText.lineBreakMode = .byWordWrapping
        boxText.frame = NSRect(x: 6, y: imageHeight / 2 - 12, width: width - 12, height: 24)
        box.addSubview(boxText)

        closeButton.frame.origin = CGPoint(x: 5, y: 5)
        minimizeButton.frame.origin = CGPoint(x: 5 + PreviewDotButton.side + 4, y: 5)
        closeButton.onClick = { [weak self] in self?.onClose?() }
        minimizeButton.onClick = { [weak self] in self?.onMinimize?() }
        box.addSubview(closeButton)
        box.addSubview(minimizeButton)

        titleField.font = DockStyle.mono(10)
        titleField.textColor = PreviewStyle.ink
        titleField.lineBreakMode = .byTruncatingTail
        titleField.frame = NSRect(x: 0, y: imageHeight + 4, width: width, height: 14)
        addSubview(titleField)

        detailField.font = DockStyle.mono(9)
        detailField.textColor = PreviewStyle.faint
        detailField.lineBreakMode = .byTruncatingTail
        detailField.frame = NSRect(x: 0, y: imageHeight + 18, width: width, height: 12)
        addSubview(detailField)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(title: String, detail: String, hasActions: Bool) {
        titleField.stringValue = title
        titleField.toolTip = title
        detailField.stringValue = detail
        self.hasActions = hasActions
        closeButton.isHidden = !hasActions
        minimizeButton.isHidden = !hasActions || !minimizeEnabled
    }

    /// The entry for the app's windows in the other workspace: dimmed, not
    /// clickable.
    func configureOther(_ other: OtherWorkspaceWindows) {
        selectable = false
        alphaValue = 0.5
        closeButton.isHidden = true
        minimizeButton.isHidden = true
        boxText.stringValue = "\(other.count) in \(other.workspaceName)"
        titleField.stringValue = "other workspace"
        detailField.stringValue = "not shown"
        toolTip = "\(other.count) window\(other.count == 1 ? "" : "s") of this app belong to \(other.workspaceName)."
    }

    func setImage(_ state: PreviewImageState) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch state {
        case .image(let image):
            imageLayer.contents = image
            boxText.stringValue = ""
        case .text(let text):
            imageLayer.contents = nil
            boxText.stringValue = text
        }
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard selectable else { return }
        isHovered = true
        NSCursor.pointingHand.set()
    }
    override func mouseMoved(with event: NSEvent) { if selectable { NSCursor.pointingHand.set() } }
    override func mouseExited(with event: NSEvent) {
        guard selectable else { return }
        isHovered = false
        NSCursor.arrow.set()
    }

    /// Clicks go to the card itself, except on the close and minimize
    /// buttons (the labels would otherwise take the click).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is PreviewDotButton ? hit : self
    }

    override func mouseUp(with event: NSEvent) {
        guard selectable, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect?()
    }
    override func mouseDown(with event: NSEvent) {}

    override func rightMouseDown(with event: NSEvent) {
        // The menu is open until `onRightClick` returns; set the hover state
        // from the pointer position then (`isPointerInside`).
        onRightClick?(event)
        guard selectable else { return }
        isHovered = isPointerInside
        (isHovered ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    private func updateBorder() {
        box.layer?.borderColor = (isHovered ? PreviewStyle.hover : PreviewStyle.line).cgColor
    }
}

/// The close or minimize button of a card: a colored dot that shows its
/// symbol while the pointer is on it.
final class PreviewDotButton: NSView {
    static let side: CGFloat = 12
    var onClick: (() -> Void)?
    private let color: NSColor
    private let symbol: NSImageView
    private var tracking: NSTrackingArea?
    private var pressed = false

    init(color: NSColor, symbol name: String, help: String) {
        self.color = color
        let config = NSImage.SymbolConfiguration(pointSize: 7, weight: .bold)
            .applying(.init(paletteColors: [NSColor(white: 0, alpha: 0.7)]))
        symbol = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: help)?
            .withSymbolConfiguration(config) ?? NSImage())
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = Self.side / 2
        symbol.frame = bounds
        symbol.isHidden = true
        addSubview(symbol)
        toolTip = help
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) && !isHidden ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { symbol.isHidden = false; NSCursor.pointingHand.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { symbol.isHidden = true; pressed = false; layer?.backgroundColor = color.cgColor }
    override func mouseDown(with event: NSEvent) {
        pressed = true
        layer?.backgroundColor = color.mixed(with: .black, 0.3).cgColor
    }
    override func mouseUp(with event: NSEvent) {
        layer?.backgroundColor = color.cgColor
        guard pressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { pressed = false; return }
        pressed = false
        onClick?()
    }
}

/// A permission note under the cards; a click opens the Privacy & Security
/// pane of that permission.
final class PreviewNoteView: NSView {
    var onClick: (() -> Void)?
    private let field: NSTextField
    private var tracking: NSTrackingArea?
    private let text: String

    init(note: PreviewNote) {
        switch note {
        case .screenRecordingNeeded:
            text = "Screen Recording is needed for images · open settings"
        case .accessibilityNeeded:
            text = "Accessibility is needed to close, minimize or choose a window · open settings"
        }
        field = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        field.font = DockStyle.mono(9)
        field.textColor = PreviewStyle.hover
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = text
        addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func layout() {
        super.layout()
        field.frame = NSRect(x: 0, y: 3, width: bounds.width, height: 12)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { setUnderline(true); NSCursor.pointingHand.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { setUnderline(false); NSCursor.arrow.set() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    private func setUnderline(_ on: Bool) {
        var attrs: [NSAttributedString.Key: Any] = [.font: DockStyle.mono(9), .foregroundColor: PreviewStyle.hover]
        if on { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        field.attributedStringValue = NSAttributedString(string: text, attributes: attrs)
    }
}

/// A view with its origin at the top-left, like the cards that hold it.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
