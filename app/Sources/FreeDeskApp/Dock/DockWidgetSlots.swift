import AppKit
import FreeDeskCore

/// Where widget tiles enter the Dock.
///
/// The Dock reserves one slot per widget item of the workspace's `items`
/// list (at its place among the apps, groups, folders and links), and one
/// slot for each app named in
/// `dock.appWidgets` (in place of the app's icon). The widget host (P2)
/// fills them by setting `DockWidgetSlots.provider`. Until a provider returns
/// a view for an id, the Dock shows a placeholder tile that says the widget
/// is not available.
///
/// Rules for tile views:
/// - Height 46 points; the view's frame width is the tile width.
/// - The Dock asks for a tile again only when the provider posts
///   `DockWidgetSlots.tilesChanged` (or the workspace's widget list changes).
///   A tile updates its own content.
/// - A tile that changes its own width (`setFrameSize`) posts
///   `DockWidgetSlots.tileWidthsChanged`: the Dock lays the row out again
///   with the same views (their state, open panels and hover stay).
/// - With one Dock per display, the Dock asks once per display
///   (`DockTileContext.displayId`); a view can only be in one Dock.
/// - Panels that open above a tile follow it while the Dock scrolls: the
///   Dock posts `DockWidgetSlots.dockDidScroll` (object: the Dock's row
///   view); read the tile's frame on screen with
///   `tile.window?.convertToScreen(tile.convert(tile.bounds, to: nil))`.
struct DockTileContext {
    let widgetId: String
    let workspaceId: String
    /// `CGDirectDisplayID` of the display the Dock is on.
    let displayId: UInt32
}

/// The app behind an app widget tile (`dock.appWidgets`).
struct DockAppTileState {
    let bundleId: String
    let isRunning: Bool
    /// Brings the app forward, or starts it when it does not run (the second
    /// click of a double click).
    let activate: () -> Void
    /// Shows the app's right-click menu (New Window, Quit, …) at the event,
    /// with the widget's own items (`TileMenuWidget`) above the app's items.
    let showMenu: (NSEvent, NSView, [NSMenuItem]) -> Void
}

@MainActor
protocol DockWidgetTileProvider: AnyObject {
    /// The tile for a widget id in the workspace's `widgets`, or `nil` when
    /// the widget is not available.
    func dockTile(for widgetId: String, context: DockTileContext) -> NSView?
    /// The tile that replaces an app's icon, or `nil` to keep the icon.
    func dockAppTile(for widgetId: String, app: DockAppTileState, context: DockTileContext) -> NSView?
}

@MainActor
enum DockWidgetSlots {
    /// Set by the widget host. Setting it rebuilds every Dock.
    static weak var provider: DockWidgetTileProvider? {
        didSet { NotificationCenter.default.post(name: tilesChanged, object: nil) }
    }

    /// Post to make every Dock ask the provider for its tiles again.
    static let tilesChanged = Notification.Name("FreeDeskDockWidgetTilesChanged")
    /// Post after resizing tile views: every Dock lays its row out again and
    /// keeps the views.
    static let tileWidthsChanged = Notification.Name("FreeDeskDockWidgetTileWidthsChanged")
    /// Posted when a Dock row scrolls sideways.
    static let dockDidScroll = Notification.Name("FreeDeskDockDidScroll")

    /// Tile widths from the approved mock, used for placeholder tiles so a
    /// Dock has its final width before the widgets exist.
    static func placeholderWidth(_ widgetId: String) -> CGFloat {
        switch widgetId {
        case "calendar": return 150
        case "needs-me", "agents": return 96
        case "system": return SystemStatusWidget.tileWidth
        case "ai-usage": return AIUsageWidget.emptyWidth
        case "clocks": return 104
        case "focus": return 62
        case "controls": return 52
        case "workspace": return 80
        case "spotify": return 132
        case "screenshots", "quick-note", "actions": return 46
        default: return 96
        }
    }
}
