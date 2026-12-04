import Foundation

extension FreeDeskConfig {
    /// A Dock shows the screenshots widget: in a workspace's widget list, or
    /// in place of an app's icon (`dock.appWidgets`). FreeDesk watches the
    /// screenshot folder, copies new screenshots to the clipboard and
    /// changes the macOS screenshot settings only then.
    public var usesScreenshots: Bool {
        let id = BuiltInWidget.screenshots.rawValue
        return workspaces.contains { $0.widgetIds.contains(id) } || dock.appWidgets.contains { $0.widget == id }
    }

    /// FreeDesk keeps the macOS screenshot settings pointed at the folder.
    public var managesMacOSScreenshots: Bool { usesScreenshots && widgets.screenshots.changeMacOSSettings }
}
