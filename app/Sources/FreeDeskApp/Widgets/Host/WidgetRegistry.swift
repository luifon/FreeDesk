import AppKit
import Combine
import FreeDeskCore

/// A widget whose data FreeDesk reads itself (the W parts), as opposed to a
/// file-fed widget (`widgets.custom`). The widget host asks the registry for
/// it by id when a workspace's `widgets` list or `dock.appWidgets` names it.
@MainActor
protocol BuiltInWidgetProvider: AnyObject {
    var id: String { get }
    /// The active configuration, at start and after every change. `mock` is
    /// true with `FREEDESK_MOCK=1` (synthetic data only).
    func configure(_ config: FreeDeskConfig, mock: Bool)
    /// Draws the Dock tile.
    var tileFace: TileFace { get }
    /// Publishes when the tile must be drawn again (content or width).
    var tileChanged: AnyPublisher<Void, Never> { get }
    /// The content of a panel that is opening.
    func makePanel() -> WidgetPanelSource
}

/// A built-in widget that uses another built-in widget (the quick actions
/// start the focus timer). The host sets `host` when it makes the widget,
/// before the first `configure`.
@MainActor
protocol HostAwareWidget: AnyObject {
    var host: WidgetHost? { get set }
}

/// A built-in widget with items of its own in its tile's right-click menu
/// (above the app's items on an app tile).
@MainActor
protocol TileMenuWidget: AnyObject {
    func tileMenuItems() -> [NSMenuItem]
}

/// A built-in widget that reacts to a click on its tile before the host
/// opens or closes the panel (the calendar tile acknowledges a flashing
/// meeting; the panel still opens).
@MainActor
protocol TileClickAware: AnyObject {
    func tileClicked()
}

/// The drawing of a built-in widget's tile. `WidgetTileView` keeps the
/// click, hover and open-panel handling and calls the face to draw.
@MainActor
protocol TileFace: AnyObject {
    var tileWidth: CGFloat { get }
    var toolTip: String? { get }
    /// Draws the whole tile (background, border, content) in `bounds`.
    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool)
}

/// What a panel above a Dock tile shows. `WidgetPanelBinder` is the source
/// of file-fed widgets; built-in widgets give their own.
@MainActor
protocol WidgetPanelSource: AnyObject {
    var widgetId: String { get }
    var view: NSView & WidgetPanelContent { get }
    var title: String { get }
    var headerRight: String? { get }
    /// A fixed panel size from the approved mock; `nil` sizes the panel to
    /// its content.
    var fixedSize: NSSize? { get }
    /// The content draws its own header row; the panel then draws only its
    /// background and border.
    var drawsOwnHeader: Bool { get }
    /// Dismisses a transient details panel after this interval.
    var autoDismissAfter: TimeInterval? { get }
    var onViewReplaced: (() -> Void)? { get set }
    var onOpenedURL: (() -> Void)? { get set }
    var onFreeTextEditing: ((Bool) -> Void)? { get set }
    var surfaceFrame: () -> NSRect { get set }
    func refresh()
    func endReasonMode()
}

extension WidgetPanelSource {
    var autoDismissAfter: TimeInterval? { nil }
}

extension WidgetPanelBinder: WidgetPanelSource {
    var fixedSize: NSSize? { nil }
    var drawsOwnHeader: Bool { false }
}

/// The built-in widgets. Each W part adds one line.
@MainActor
enum WidgetRegistry {
    static let factories: [String: @MainActor () -> BuiltInWidgetProvider] = [
        BuiltInWidget.calendar.rawValue: { CalendarWidget() },
        BuiltInWidget.system.rawValue: { SystemStatusWidget() },
        BuiltInWidget.aiUsage.rawValue: { AIUsageWidget() },
        BuiltInWidget.clocks.rawValue: { ClocksWidget() },
        BuiltInWidget.focus.rawValue: { FocusWidget() },
        BuiltInWidget.spotify.rawValue: { SpotifyWidget() },
        BuiltInWidget.controls.rawValue: { ControlsWidget() },
        BuiltInWidget.workspace.rawValue: { WorkspaceWidget() },
        BuiltInWidget.actions.rawValue: { QuickActionsWidget() },
        BuiltInWidget.quickNote.rawValue: { QuickNoteWidget() },
        BuiltInWidget.screenshots.rawValue: { ScreenshotsWidget() },
        // Not a configurable widget: the "+ widget" tile at the end of each
        // Dock (`DockBarView.trailing`).
        AddWidgetWidget.id: { AddWidgetWidget() },
    ]

    /// Built-in widgets that the host makes at start and not only when a
    /// tile asks for them, because they do work while no Dock shows them
    /// (the focus timer reports a phase end in every workspace; the controls
    /// widget owns the dictation keys and the microphone mute; the
    /// screenshots widget copies new screenshots to the clipboard; the
    /// quick-note widget prunes done notes from its queue file).
    static let background: Set<String> = [BuiltInWidget.focus.rawValue, BuiltInWidget.controls.rawValue,
                                          BuiltInWidget.screenshots.rawValue, BuiltInWidget.quickNote.rawValue]

    static func has(_ id: String) -> Bool { factories[id] != nil }
}
