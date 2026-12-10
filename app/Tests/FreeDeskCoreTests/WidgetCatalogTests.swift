import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Widget gallery and new-install defaults")
struct WidgetCatalogTests {
    @Test("The defaults have no problem, show only meetings in the notch, and have the agents entries")
    func defaults() {
        let c = FreeDeskConfig.defaults
        #expect(ConfigValidator.validate(c).isEmpty, "\(ConfigValidator.validate(c))")
        #expect(c.notch.pages == ["meetings"])
        #expect(c.workspaces[0].widgetIds == ["calendar", "screenshots", "quick-note", "actions", "agents", "clocks", "workspace"])
        #expect(c.workspaces[1].widgetIds == FreeDeskConfig.defaultWidgets.personal)
        #expect(c.widgets.custom.map(\.id) == ["agents"])
        #expect(c.actions.map(\.id) == ["agents.clear", "agents.open"])
        #expect(!c.widgets.screenshots.changeMacOSSettings)
        // The gallery adds the needs-me list kept by FreeDesk.
        #expect(WidgetCatalog.adding("needs-me", to: "work", in: c).widgets.custom.last?.source == .localList)
        #expect(c.quickActions.contains { $0.action == .builtIn("dock-settings") })
        // The written file reads back as the same configuration.
        #expect(load(JSONPrinter.print(c.json())).document == c)
    }

    @Test("Every built-in widget is in the gallery")
    func everyBuiltIn() {
        for b in BuiltInWidget.allCases { #expect(WidgetCatalog.entry(b.rawValue) != nil, "\(b)") }
    }

    @Test("Adding a widget adds its entries only when they are missing; removing keeps them")
    func addAndRemove() {
        var c = FreeDeskConfig(workspaces: [Workspace(id: "w", name: "W", shortcut: "")])
        // A needs-me fed by a producer, with its own actions.
        c.widgets.custom = [CustomWidget(id: "needs-me", file: "needs-me.widget.json")]
        c.actions = [ConfiguredAction(id: "agents.open", command: ["my-own-opener", "{itemId}"])]
        c = WidgetCatalog.adding("needs-me", to: "w", in: c)
        c = WidgetCatalog.adding("agents", to: "w", in: c)
        #expect(c.widgets.custom.first { $0.id == "needs-me" }?.source == .file)       // not changed
        #expect(c.actions.first { $0.id == "agents.open" }?.command == ["my-own-opener", "{itemId}"])
        #expect(c.actions.map(\.id) == ["agents.open", "agents.clear"])
        #expect(c.workspaces[0].widgetIds == ["needs-me", "agents"])
        let again = WidgetCatalog.adding("agents", to: "w", in: c)
        #expect(again == c)
        c = WidgetCatalog.removing("agents", from: "w", in: c)
        #expect(c.workspaces[0].widgetIds == ["needs-me"])
        #expect(c.widgets.custom.contains { $0.id == "agents" })
        #expect(WidgetCatalog.isShown("needs-me", in: "w", config: c))
        #expect(!WidgetCatalog.isShown("agents", in: "w", config: c))
    }
}

@Suite("Widget gallery: notch pages")
struct NotchPageCatalogTests {
    @Test("Adding Weather adds its entry and page; removing keeps the entry; an existing entry gets the notch surface")
    func weather() {
        var c = FreeDeskConfig.defaults
        c = WidgetCatalog.addingNotchPage("weather", in: c)
        #expect(c.notch.pages == ["meetings", "weather"])
        #expect(c.widgets.custom.first { $0.id == "weather" }?.surfaces == [.notch])
        #expect(ConfigValidator.validate(c).isEmpty, "\(ConfigValidator.validate(c))")
        c = WidgetCatalog.removingNotchPage("weather", in: c)
        #expect(c.notch.pages == ["meetings"] && c.widgets.custom.contains { $0.id == "weather" })

        var d = FreeDeskConfig.defaults
        d.widgets.custom.append(CustomWidget(id: "weather", file: "my-weather.widget.json", surfaces: [.dock]))
        d = WidgetCatalog.addingNotchPage("weather", in: d)
        let w = d.widgets.custom.first { $0.id == "weather" }
        #expect(w?.file == "my-weather.widget.json" && w?.surfaces == [.dock, .notch])
    }
}

@Suite("Old files keep their earlier defaults")
struct OldFileDefaultsTests {
    @Test("A file without widgets gets the earlier news, weather and finance entries, not the new-install ones")
    func missingWidgets() throws {
        let text = #"{"schemaVersion": 3, "workspaces": [{"id": "a", "name": "A", "shortcut": "", "items": [{"widget": "calendar"}]}]}"#
        let r = load(text)
        let c = try #require(r.document, "\(r.issues)")
        #expect(c.widgets.custom.map(\.id) == ["news", "weather", "finance"])
        #expect(c.notch.pages == ["meetings", "news", "weather", "finance"])
        #expect(c.actions.isEmpty)
        #expect(c.quickActions.map(\.action) == [.builtIn("dictate-pt"), .builtIn("dictate-en"), .builtIn("focus-start")])
    }

    @Test("A file without widgets that lists the weather page has no problem")
    func explicitWeatherPage() {
        let text = #"{"schemaVersion": 3, "workspaces": [{"id": "a", "name": "A", "shortcut": "", "items": []}], "notch": {"pages": ["meetings", "weather"]}}"#
        #expect(load(text).issues.isEmpty, "\(load(text).issues)")
    }

    @Test("A new install still writes the new defaults")
    func newInstall() {
        #expect(FreeDeskConfig.initial.widgets.custom.map(\.id) == ["agents"])
        #expect(FreeDeskConfig.initial.notch.pages == ["meetings"])
    }
}
