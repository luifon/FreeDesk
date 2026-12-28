import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Widget gallery and new-install defaults")
struct WidgetCatalogTests {
    @Test("Dock pickers share ordered entries, workspace state and setup")
    func dockPicker() {
        var config = FreeDeskConfig.defaults
        config.widgets.custom += [CustomWidget(id: "local", file: "local.json", surfaces: [.dock]),
                                  CustomWidget(id: "page", file: "page.json", surfaces: [.notch])]
        let entries = WidgetCatalog.dockEntries(in: config)
        #expect(entries.first?.id == "ai-usage")
        #expect(entries.map(\.id) == WidgetCatalog.entries.map(\.id) + ["local"])
        let work = config.workspaces[0].id
        let personal = config.workspaces[1].id
        let added = WidgetCatalog.settingShown(true, id: "ai-usage", in: personal, config: config)
        #expect(WidgetCatalog.isShown("ai-usage", in: personal, config: added))
        #expect(!WidgetCatalog.isShown("ai-usage", in: work, config: added))
        #expect(WidgetCatalog.settingShown(false, id: "ai-usage", in: personal, config: added) == config)
        let list = WidgetCatalog.settingShown(true, id: "needs-me", in: work, config: config)
        #expect(list.widgets.custom.contains { $0.id == "needs-me" })
    }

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

    @Test("Controls gallery preview shows microphone and sound output without a permission requirement")
    func controlsPreview() throws {
        let entry = try #require(WidgetCatalog.entry(BuiltInWidget.controls.rawValue))
        #expect(entry.sample == .text(label: "MIC · OUTPUT", value: "On · Speakers"))
        #expect(entry.needs == nil)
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
        let text = #"{"schemaVersion": 4, "workspaces": [{"id": "a", "name": "A", "shortcut": "", "items": [{"widget": "calendar"}]}]}"#
        let r = load(text)
        let c = try #require(r.document, "\(r.issues)")
        #expect(c.widgets.custom.map(\.id) == ["news", "weather", "finance"])
        #expect(c.notch.pages == ["meetings", "news", "weather", "finance"])
        #expect(c.actions.isEmpty)
        #expect(c.quickActions.map(\.action) == [.builtIn("focus-start")])
    }

    @Test("A file without widgets that lists the weather page has no problem")
    func explicitWeatherPage() {
        let text = #"{"schemaVersion": 4, "workspaces": [{"id": "a", "name": "A", "shortcut": "", "items": []}], "notch": {"pages": ["meetings", "weather"]}}"#
        #expect(load(text).issues.isEmpty, "\(load(text).issues)")
    }

    @Test("A new install still writes the new defaults")
    func newInstall() {
        #expect(FreeDeskConfig.initial.widgets.custom.map(\.id) == ["agents"])
        #expect(FreeDeskConfig.initial.notch.pages == ["meetings"])
    }
}

@Suite("Widget gallery: widgets that are configured but not shown")
struct GalleryShownTests {
    @Test("A quick note turned off is not shown; Add turns it on")
    func quickNoteOff() {
        var c = FreeDeskConfig(workspaces: [Workspace(id: "w", name: "W", shortcut: "", widgets: ["quick-note"])])
        c.widgets.quickNote.enabled = false
        #expect(!WidgetCatalog.isShown("quick-note", in: "w", config: c))
        c = WidgetCatalog.adding("quick-note", to: "w", in: c)
        #expect(c.widgets.quickNote.enabled && WidgetCatalog.isShown("quick-note", in: "w", config: c))
        #expect(c.workspaces[0].widgetIds == ["quick-note"])
    }

    @Test("An existing notch-only entry added to a Dock gets the dock surface; nothing else of it changes")
    func notchOnlyEntry() {
        var c = FreeDeskConfig(workspaces: [Workspace(id: "w", name: "W", shortcut: "")])
        c.widgets.custom = [CustomWidget(id: "agents", file: "my-agents.widget.json", surfaces: [.notch]),
                            CustomWidget(id: "needs-me", file: "needs-me.widget.json", surfaces: [.notch])]
        c.notch.pages = ["meetings", "agents"]
        #expect(!WidgetCatalog.isShown("agents", in: "w", config: WidgetCatalog.removing("agents", from: "w", in: c)))
        for id in ["agents", "needs-me"] {
            c = WidgetCatalog.adding(id, to: "w", in: c)
            let e = c.widgets.custom.first { $0.id == id }
            #expect(e?.surfaces == [.notch, .dock], "\(id)")
            #expect(e?.source == .file, "\(id)")
            #expect(WidgetCatalog.isShown(id, in: "w", config: c), "\(id)")
        }
        #expect(c.widgets.custom[0].file == "my-agents.widget.json")
    }

    @Test("A widget listed in a workspace whose entry has no dock surface does not count as shown")
    func listedWithoutDockSurface() {
        var c = FreeDeskConfig(workspaces: [Workspace(id: "w", name: "W", shortcut: "", widgets: ["agents"])])
        c.widgets.custom = [CustomWidget(id: "agents", file: "agents.widget.json", surfaces: [.notch])]
        #expect(!WidgetCatalog.isShown("agents", in: "w", config: c))
    }
}

@Suite("Widget gallery: notch pages with the notch off")
struct NotchOffPageTests {
    @Test("With the notch off a listed page is not shown; adding it can turn the notch on")
    func notchOff() {
        var c = FreeDeskConfig.defaults
        c.notch.enabled = false
        c = WidgetCatalog.addingNotchPage("weather", in: c)
        #expect(c.notch.pages.contains("weather"))
        #expect(!WidgetCatalog.isNotchPage("weather", config: c))
        #expect(WidgetCatalog.notchPageState("weather", config: c) == .listedNotchOff)
        c = WidgetCatalog.addingNotchPage("weather", in: c, turningNotchOn: true)
        #expect(c.notch.enabled && WidgetCatalog.isNotchPage("weather", config: c))
        #expect(WidgetCatalog.notchPageState("weather", config: c) == .shown)
    }
}
