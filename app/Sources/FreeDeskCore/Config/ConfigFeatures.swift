import Foundation

extension FreeDeskConfig {
    /// True when a feature that reads the calendar is turned on: the notch's
    /// meetings page or a calendar widget in the Dock. FreeDesk asks for
    /// Calendars access and reads events only then.
    public var usesCalendar: Bool { notchUsesCalendar || dockUsesCalendar }

    /// The notch shows meetings (its meetings page and the collapsed band).
    public var notchUsesCalendar: Bool { notch.enabled && notch.pages.contains("meetings") }

    /// A Dock shows the calendar widget: in a workspace's widget list, or in
    /// place of an app's icon (`dock.appWidgets`).
    public var dockUsesCalendar: Bool {
        let id = BuiltInWidget.calendar.rawValue
        return workspaces.contains { $0.widgetIds.contains(id) } || dock.appWidgets.contains { $0.widget == id }
    }
}
