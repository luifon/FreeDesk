import Foundation

extension FreeDeskConfig {
    /// True when a feature that reads the calendar is turned on: the notch's
    /// meetings page or a calendar widget in a workspace. FreeDesk asks for
    /// Calendars access and reads events only then.
    public var usesCalendar: Bool {
        notch.pages.contains("meetings") || workspaces.contains { $0.widgets.contains(BuiltInWidget.calendar.rawValue) }
    }
}
