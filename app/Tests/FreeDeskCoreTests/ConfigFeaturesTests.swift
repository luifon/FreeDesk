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
        for i in c.workspaces.indices { c.workspaces[i].removeWidget("calendar") }
        #expect(!c.usesCalendar)
        c.notch.pages = ["meetings"]
        #expect(c.usesCalendar)
    }

    @Test("The calendar on an app tile alone turns calendar reading on; each surface is separate")
    func calendarOnAppTileOnly() {
        var c = FreeDeskConfig.defaults
        for i in c.workspaces.indices { c.workspaces[i].removeWidget("calendar") }
        c.notch.pages = ["finance"]
        #expect(!c.usesCalendar)
        c.dock.appWidgets = [AppWidget(bundleId: "com.apple.iCal", widget: "calendar")]
        #expect(c.usesCalendar && c.dockUsesCalendar && !c.notchUsesCalendar)
        c.dock.appWidgets = []
        c.notch.pages = ["meetings"]
        #expect(c.usesCalendar && c.notchUsesCalendar && !c.dockUsesCalendar)
    }
}

@Suite("The notch can be turned off")
struct NotchEnabledTests {
    @Test("notch.enabled defaults to true, reads false, and is written back")
    func roundTrip() throws {
        let on = try #require(load(try exampleText()).document)
        #expect(on.notch.enabled)
        var (value, _) = try JSONParser.parse(try exampleText())
        value["notch"]?["enabled"] = .bool(false)
        let off = try #require(load(JSONPrinter.print(value)).document)
        #expect(!off.notch.enabled)
        #expect(off.notch.pages == on.notch.pages)
        let again = try #require(load(JSONPrinter.print(off.json())).document)
        #expect(!again.notch.enabled)
    }

    @Test("With the notch off, the notch does not use the calendar")
    func calendarOff() {
        var c = FreeDeskConfig.defaults
        c.notch.pages = ["meetings"]
        c.notch.enabled = false
        #expect(!c.notchUsesCalendar)
    }
}
