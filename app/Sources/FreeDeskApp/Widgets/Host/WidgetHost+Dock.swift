import AppKit
import FreeDeskCore

/// The widget host fills the Dock's widget slots (`DockWidgetSlots`, P3):
/// one tile per file-fed widget id in the workspace's `widgets` list and per
/// app in `dock.appWidgets`, for file-fed widgets and for the built-in
/// widgets in `WidgetRegistry`. The Dock shows its placeholder for an id
/// that neither knows.
extension WidgetHost: DockWidgetTileProvider {
    func dockTile(for widgetId: String, context: DockTileContext) -> NSView? {
        guard servesDock(widgetId) else { return nil }
        return makeTile(widgetId: widgetId)
    }

    func dockAppTile(for widgetId: String, app: DockAppTileState, context: DockTileContext) -> NSView? {
        guard servesDock(widgetId) else { return nil }
        let t = makeTile(widgetId: widgetId, appBundleId: app.bundleId, activate: app.activate, showMenu: app.showMenu)
        t.isAppRunning = app.isRunning
        return t
    }

    /// Starts filling the Dock's slots; a tile width change makes the Dock
    /// ask for its tiles again.
    func attachToDock() {
        onTileWidthChanged = { NotificationCenter.default.post(name: DockWidgetSlots.tilesChanged, object: nil) }
        DockWidgetSlots.provider = self
    }
}
