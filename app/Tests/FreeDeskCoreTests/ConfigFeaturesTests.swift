import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Features turned on by the configuration")
struct ConfigFeaturesTests {
    @Test("Calendar is used only by the meetings page or a calendar widget")
    func calendarUse() {
        var c = FreeDeskConfig.defaults
        #expect(c.usesCalendar)
        c.notch.pages = ["finance"]
        #expect(c.usesCalendar)  // workspaces still list the calendar widget
        for i in c.workspaces.indices { c.workspaces[i].widgets.removeAll { $0 == "calendar" } }
        #expect(!c.usesCalendar)
        c.notch.pages = ["meetings"]
        #expect(c.usesCalendar)
    }

    @Test("The calendar on an app tile alone turns calendar reading on; each surface is separate")
    func calendarOnAppTileOnly() {
        var c = FreeDeskConfig.defaults
        for i in c.workspaces.indices { c.workspaces[i].widgets.removeAll { $0 == "calendar" } }
        c.notch.pages = ["finance"]
        #expect(!c.usesCalendar)
        c.dock.appWidgets = [AppWidget(bundleId: "com.apple.iCal", widget: "calendar")]
        #expect(c.usesCalendar && c.dockUsesCalendar && !c.notchUsesCalendar)
        c.dock.appWidgets = []
        c.notch.pages = ["meetings"]
        #expect(c.usesCalendar && c.notchUsesCalendar && !c.dockUsesCalendar)
    }
}
