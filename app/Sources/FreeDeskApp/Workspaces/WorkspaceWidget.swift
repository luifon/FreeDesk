import AppKit
import Combine
import FreeDeskCore

/// The workspace widget (`workspace` in a workspace's `widgets`), as in the
/// approved mock: an 80-point tile "SPACE / <active workspace>" and a
/// 260 × 170 panel with one row per workspace (● for the active one) and
/// its shortcut. A click on a row or its shortcut switches to it.
@MainActor
final class WorkspaceWidget: BuiltInWidgetProvider {
    let id = BuiltInWidget.workspace.rawValue
    static let panelSize = NSSize(width: 260, height: 170)

    private let tileSubject = PassthroughSubject<Void, Never>()
    let stateChanged = PassthroughSubject<Void, Never>()
    private var subscription: AnyCancellable?
    private var mockWorkspaces: [Workspace] = []

    private lazy var face = WorkspaceTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        bind()
    }

    private var manager: WorkspaceManager? { DockRuntime.shared.workspaces }

    /// The manager starts after the widget host; the subscription is made
    /// when it exists.
    private func bind() {
        guard subscription == nil, let manager else { return }
        subscription = manager.changed.sink { [weak self] in
            self?.tileSubject.send()
            self?.stateChanged.send()
        }
    }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        mockWorkspaces = config.workspaces
        bind()
        tileSubject.send()
        stateChanged.send()
    }

    var workspaces: [Workspace] { manager?.workspaces ?? mockWorkspaces }
    var activeId: String { manager?.activeId ?? workspaces.first?.id ?? "" }
    var activeName: String { workspaces.first { $0.id == activeId }?.name ?? "—" }
    /// Apps whose windows FreeDesk cannot list completely (P5 review).
    var degradedApps: [String] { manager?.degradedApps ?? [] }
    var switchError: String? { manager?.switchError }

    /// Warnings shown at the bottom of the panel, most important first.
    var warnings: [String] {
        var out: [String] = []
        if let e = switchError { out.append(e) }
        if !degradedApps.isEmpty {
            out.append("Window list incomplete: \(degradedApps.joined(separator: ", ")). Their windows keep their workspace, "
                + "but a switch cannot minimize or restore them until the app lists them again; quitting and reopening "
                + "the app usually fixes it.")
        }
        return out
    }

    func switchTo(_ id: String) {
        manager?.switchTo(id, source: "workspace tile")
    }

    func makePanel() -> WidgetPanelSource { WorkspacePanelSource(widget: self) }

    /// The shortcut in the macOS menu form (⌥⌘1), or "no shortcut".
    static func shortcutText(_ w: Workspace) -> String {
        (try? Hotkey.parse(w.shortcut))?.symbols ?? "no shortcut"
    }
}

@MainActor
final class WorkspaceTileFace: TileFace {
    private unowned let widget: WorkspaceWidget
    init(widget: WorkspaceWidget) { self.widget = widget }

    var tileWidth: CGFloat { 80 }
    var toolTip: String? {
        let rows = widget.workspaces.map { "\($0.id == widget.activeId ? "●" : "○") \($0.name)  \(WorkspaceWidget.shortcutText($0))" }
        return (rows + widget.warnings).joined(separator: "\n")
    }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()
        let w = bounds.width - 16
        let label = NSMutableAttributedString(string: "SPACE", attributes: [.font: WidgetTileView.labelFont,
                                                                            .foregroundColor: Theme.faint, .kern: 0.7])
        // Amber "!": a warning in the panel (an app whose windows FreeDesk
        // cannot list, or a switch that did not start).
        if !widget.warnings.isEmpty {
            label.append(NSAttributedString(string: " · !", attributes: [.font: WidgetTileView.labelFont,
                                                                          .foregroundColor: Theme.warn, .kern: 0.7]))
        }
        let layout = TileTextLayout(in: bounds, x: 8)
        label.draw(at: layout.labelOrigin)
        PanelDrawing.text(PanelDrawing.truncate(widget.activeName, w, WidgetTileView.valueFont),
                          layout.valueOrigin, WidgetTileView.valueFont, Theme.ink)
    }
}

@MainActor
final class WorkspacePanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    var title: String { "Workspaces" }
    var headerRight: String? { nil }
    /// The mock's 260 × 170 for two workspaces without warnings; otherwise
    /// the panel takes the height of its content, up to the host's limit
    /// for the screen, and the rows scroll.
    var fixedSize: NSSize? {
        MainActor.assumeIsolated {
            widget.workspaces.count <= 2 && widget.warnings.isEmpty ? WorkspaceWidget.panelSize : nil
        }
    }
    private unowned let widget: WorkspaceWidget
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: WorkspaceWidget) {
        self.widget = widget
        widgetId = widget.id
        view = WorkspacePanelView(widget: widget)
    }

    func refresh() { view.needsDisplay = true }
    func endReasonMode() {}
}

/// One row per workspace, as the mock's `.li` rows: "● Work" at the left
/// and the shortcut in a button at the right. The whole row is the click
/// target; the hovered row's button is amber.
final class WorkspacePanelView: NSView, WidgetPanelContent {
    private unowned let widget: WorkspaceWidget
    private var subscription: AnyCancellable?
    private var rows: [(id: String, rect: NSRect)] = []
    private var hover: String?
    private var trackingArea: NSTrackingArea?

    static let rowFont = Theme.mono(12)
    static let buttonFont = Theme.mono(10.5)
    static let noteFont = Theme.mono(10)
    static let rowH: CGFloat = 30

    init(widget: WorkspaceWidget) {
        self.widget = widget
        super.init(frame: .zero)
        subscription = widget.stateChanged.sink { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private static let note = "Names and shortcuts can be changed in Settings → Workspaces."
    /// How far the content is scrolled (points from the top).
    private var offset: CGFloat = 0

    private func notes(_ width: CGFloat) -> [(String, NSColor)] {
        let (warnings, error) = MainActor.assumeIsolated { (widget.warnings, widget.switchError) }
        var lines: [(String, NSColor)] = []
        for w in warnings {
            let color = w == error ? Theme.down : Theme.warn
            lines += PanelDrawing.wrapped(w, width: width, font: Self.noteFont, maxLines: 8).map { ($0, color) }
        }
        lines += PanelDrawing.wrapped(Self.note, width: width, font: Self.noteFont, maxLines: 3).map { ($0, Theme.faint) }
        return lines
    }

    private var contentHeight: CGFloat {
        let rows = MainActor.assumeIsolated { CGFloat(widget.workspaces.count) } * Self.rowH
        return rows + 8 + CGFloat(notes(bounds.width).count) * 14
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        let rows = MainActor.assumeIsolated { CGFloat(widget.workspaces.count) } * Self.rowH
        return rows + 8 + CGFloat(notes(width).count) * 14
    }

    func surroundingClicked() {}
    func handleCancel() -> Bool { false }

    override func scrollWheel(with event: NSEvent) {
        let maxOffset = max(0, contentHeight - bounds.height)
        offset = min(max(0, offset - event.scrollingDeltaY), maxOffset)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let (list, active) = MainActor.assumeIsolated { (widget.workspaces, widget.activeId) }
        let w = bounds.width
        offset = min(offset, max(0, contentHeight - bounds.height))
        var y: CGFloat = -offset
        rows = []
        for (i, ws) in list.enumerated() {
            let rect = NSRect(x: 0, y: y, width: w, height: Self.rowH)
            rows.append((ws.id, rect))
            if i > 0 {
                Theme.border2.setFill()
                NSRect(x: 0, y: y, width: w, height: 1).fill()
            }
            let isActive = ws.id == active
            let isHover = hover == ws.id
            // Shortcut button at the right.
            let key = MainActor.assumeIsolated { WorkspaceWidget.shortcutText(ws) }
            let bw = ceil(PanelDrawing.width(key, Self.buttonFont)) + 16
            let b = NSRect(x: w - bw, y: y + (Self.rowH - 20) / 2, width: bw, height: 20)
            (isHover ? Theme.amber.withAlphaComponent(0.08) : NSColor(hex: 0x1b1b1b)).setFill()
            NSBezierPath(roundedRect: b, xRadius: 5, yRadius: 5).fill()
            let path = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
            path.lineWidth = 1
            (isHover ? Theme.amber : Theme.border2).setStroke(); path.stroke()
            let k = NSAttributedString(string: key, attributes: [.font: Self.buttonFont,
                                                                 .foregroundColor: isHover ? Theme.amber : Theme.ink])
            k.draw(at: NSPoint(x: b.midX - k.size().width / 2, y: b.midY - k.size().height / 2))
            // "● Work" (active) or "○ Personal".
            let text = (isActive ? "● " : "○ ") + ws.name
            let t = PanelDrawing.truncate(text, b.minX - 10, Self.rowFont)
            let ink = isActive ? Theme.ink : (isHover ? Theme.amber : Theme.muted)
            let a = NSAttributedString(string: t, attributes: [.font: Self.rowFont, .foregroundColor: ink])
            a.draw(at: NSPoint(x: 0, y: y + (Self.rowH - a.size().height) / 2))
            y += Self.rowH
        }
        y += 8
        for (line, color) in notes(w) {
            PanelDrawing.text(line, NSPoint(x: 0, y: y), Self.noteFont, color)
            y += 14
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseMoved(with e: NSEvent) { updateHover(convert(e.locationInWindow, from: nil)) }

    override func mouseExited(with e: NSEvent) {
        hover = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    private func updateHover(_ p: NSPoint) {
        let active = MainActor.assumeIsolated { widget.activeId }
        let hit = rows.first { $0.rect.contains(p) && $0.id != active }?.id
        if hit != hover {
            hover = hit
            needsDisplay = true
        }
        (hit != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let row = rows.first(where: { $0.rect.contains(p) }) else { return }
        MainActor.assumeIsolated { widget.switchTo(row.id) }
        hover = nil
        needsDisplay = true
    }
}
