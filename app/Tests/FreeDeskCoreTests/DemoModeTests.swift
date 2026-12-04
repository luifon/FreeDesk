import Foundation
import Testing
@testable import FreeDeskCore

@Suite struct DemoModeTests {
    @Test func onlyTheValueOneTurnsItOn() {
        #expect(DemoMode.isOn(["FREEDESK_DEMO": "1"]))
        #expect(!DemoMode.isOn(["FREEDESK_DEMO": "0"]))
        #expect(!DemoMode.isOn(["FREEDESK_MOCK": "1"]))
        #expect(!DemoMode.isOn([:]))
    }

    @Test func demoPathsStayInsideTheDemoFolder() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let normal = FreeDeskPaths(home: home)
        let demo = FreeDeskPaths(demoHome: home)
        #expect(demo.supportDirectory == normal.supportDirectory.appendingPathComponent("demo", isDirectory: true))
        let inside = demo.supportDirectory.path + "/"
        for url in [demo.config, demo.windows, demo.layouts, demo.widgetsDirectory, demo.widgetDismissals,
                    demo.weatherConfig, demo.legacyDirectory] {
            #expect(url.path.hasPrefix(inside), "\(url.path) is outside the demo folder")
        }
    }

    @Test func demoConfigurationIsValidAndSurvivesTheFile() throws {
        let config = DemoMode.config
        #expect(ConfigValidator.validate(config).isEmpty)
        let loaded = DocumentLoader.load(FreeDeskConfig.self, text: config.fileText())
        #expect(loaded.issues.isEmpty)
        #expect(loaded.document == config)
    }

    @Test func demoConfigurationNamesOnlyAppsEveryMacHas() {
        let apps = DemoMode.namedApps(DemoMode.config)
        #expect(!apps.isEmpty)
        for app in apps { #expect(app.hasPrefix("com.apple."), "\(app) is not an app that every Mac has") }
        #expect(DemoMode.config.actions.isEmpty)
        #expect(DemoMode.config.widgets.calendar.calendars.isEmpty)
        #expect(DemoMode.config.dock.instances.isEmpty)
    }

    @Test func namedAppsLeavesOutInstances() {
        let config = FreeDeskConfig(workspaces: [
            Workspace(id: "a", name: "A", shortcut: "cmd+opt+1", apps: ["com.apple.finder", "instance:x"]),
        ])
        #expect(DemoMode.namedApps(config) == ["com.apple.finder"])
    }
}
