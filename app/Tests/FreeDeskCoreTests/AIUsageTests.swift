import Foundation
import Testing
@testable import FreeDeskCore

@Suite("AI usage")
struct AIUsageTests {
    private let now = Date(timeIntervalSince1970: 2_000_000)

    @Test("Weekly remaining percentages and inclusive warning boundaries",
          arguments: [0.0, 69.9, 70, 89.9, 90, 100])
    func weeklyGauges(used: Double) throws {
        let snapshot = try sample(windows: """
            {"durationMinutes":300,"usedPercent":100},
            {"durationMinutes":10080,"usedPercent":\(used),"resetsAt":2003600}
            """)
        let reading = snapshot.reading(at: now)
        #expect(reading == .available(remaining: 100 - used, resetsAt: now.addingTimeInterval(3600)))
        let expected = [
            0.0: ("100%", AIUsageReading.Warning.normal),
            69.9: ("31%", .normal),
            70: ("30%", .low),
            89.9: ("11%", .low),
            90: ("10%", .critical),
            100: ("0%", .critical),
        ]
        #expect(reading.percentText == expected[used]?.0)
        #expect(reading.warning == expected[used]?.1)
        #expect(snapshot.reading(at: now, durationMinutes: 300).percentText == "0%")
    }

    @Test("Aging samples, crossed resets, missing windows and bad values")
    func unavailableReadings() throws {
        let weekly = #"{"durationMinutes":10080,"usedPercent":20}"#
        #expect(try sample(windows: weekly).reading(at: now) == .available(remaining: 80, resetsAt: nil))
        let old = try sample(windows: weekly, observedAt: 1_998_200).reading(at: now)
        #expect(old == .stale(lastRemaining: 80, age: 1800, resetsAt: nil))
        #expect(old.percentText == "80%")
        #expect(old.warning == nil)
        let pending = #"{"durationMinutes":10080,"usedPercent":20,"resetsAt":2003600}"#
        #expect(try sample(windows: pending, observedAt: 1_998_000).reading(at: now) ==
                .stale(lastRemaining: 80, age: 2000, resetsAt: now.addingTimeInterval(3600)))
        #expect(try sample(windows: weekly, observedAt: 2_000_061).reading(at: now) == .unavailable)
        #expect(try sample(windows: weekly, version: 2).reading(at: now) == .unavailable)
        let expired = #"{"durationMinutes":10080,"usedPercent":20,"resetsAt":2000000}"#
        let elapsed = try sample(windows: expired).reading(at: now)
        #expect(elapsed == .stale(lastRemaining: nil, age: 0, resetsAt: now))
        #expect(elapsed.percentText == nil)
        let short = #"{"durationMinutes":300,"usedPercent":20}"#
        #expect(try sample(windows: short).reading(at: now) == .unavailable)
        let invalid = #"{"durationMinutes":10080,"usedPercent":-1}"#
        #expect(try sample(windows: invalid).reading(at: now) == .unavailable)
    }

    @Test("Gallery adds AI usage only to the selected workspace")
    func optionalInGallery() {
        let config = FreeDeskConfig.defaults
        let workspace = config.workspaces[0].id
        let id = BuiltInWidget.aiUsage.rawValue
        #expect(!config.workspaces.contains { $0.widgetIds.contains(id) })
        #expect(WidgetCatalog.entry(id)?.sample == .aiUsage)
        #expect(WidgetCatalog.entries.filter { $0.id == id }.count == 1)
        #expect(ConfigValidator.knownWidgetIds(config).contains(id))
        let added = WidgetCatalog.adding(id, to: workspace, in: config)
        #expect(WidgetCatalog.isShown(id, in: workspace, config: added))
        #expect(added.widgets.custom == config.widgets.custom)
        #expect(ConfigValidator.validate(added).isEmpty)
        #expect(WidgetCatalog.removing(id, from: workspace, in: added) == config)
    }

    private func sample(windows: String, observedAt: Int = 2_000_000, version: Int = 1) throws -> AIUsageSnapshot {
        let json = """
            {"version":\(version),"observedAt":\(observedAt),"windows":[\(windows)]}
            """
        return try JSONDecoder().decode(AIUsageSnapshot.self, from: Data(json.utf8))
    }
}
