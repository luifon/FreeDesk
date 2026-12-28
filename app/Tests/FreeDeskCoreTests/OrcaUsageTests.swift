import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Orca quota discovery")
struct OrcaUsageTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func read(_ entries: String) throws -> [AIUsageProvider] {
        let json = #"{"ok":true,"result":{"rateLimits":{\#(entries)}}}"#
        return try #require(AIUsageProvider.discover(Data(json.utf8), at: now))
    }

    @Test func noConfiguredProviders() throws {
        let result = try read(#""claude":{"provider":"claude","status":"unavailable"},"codex":null,"inactiveClaudeAccounts":[],"authConfigured":false,"other":{"status":"ok","provider":"other","updatedAt":1800000000000,"weekly":null}"#)
        #expect(result.isEmpty)
        #expect(AIUsageProvider.discover(Data("{}".utf8), at: now) == nil)
        #expect(AIUsageProvider.discover(Data(#"{"ok":false,"result":{"rateLimits":{}}}"#.utf8), at: now) == nil)
    }

    @Test func futureProviderWithoutEitherOriginalAccount() throws {
        let result = try read(#""future":{"provider":"next-ai","status":"ok","updatedAt":1800000000000,"weekly":{"usedPercent":70,"windowMinutes":10080,"resetsAt":1800003600000},"session":{"usedPercent":11}}"#)
        #expect(result.map(\.id) == ["next-ai"])
        let provider = try #require(result.first)
        #expect(provider.period == .weekly)
        #expect(provider.reading(at: now) == .available(remaining: 30, resetsAt: now.addingTimeInterval(3600)))
        #expect(provider.reading(at: now.addingTimeInterval(1800)).warning == nil)
        #expect(provider.reading(at: now.addingTimeInterval(3601)).percentText == nil)
    }

    @Test func simultaneousWindowsKeepIndependentResets() throws {
        let entries = try read("""
        "other":{"provider":"other","status":"ok","updatedAt":1800000000000,
        "weekly":{"usedPercent":15,"resetsAt":1800500000000},
        "session":{"usedPercent":90,"windowMinutes":300,"resetsAt":1800000300000}}
        """)
        let provider = try #require(entries.first)
        #expect(provider.reading(at: now).percentText == "85%")
        #expect(provider.limits.map(\.label) == ["Weekly", "5h"])
        let short = try #require(provider.limits.last)
        #expect(short.reading(at: now) == .available(remaining: 10, resetsAt: now.addingTimeInterval(300)))
        #expect(short.reading(at: now.addingTimeInterval(301)).percentText == nil)
        #expect(provider.reading(at: now.addingTimeInterval(301)).percentText == "85%")
    }

    @Test func absentAndDifferentSessions() throws {
        let entries = try read("""
        "a":{"provider":"a","status":"ok","updatedAt":1800000000000,"weekly":{"usedPercent":7},"session":null},
        "b":{"provider":"b","status":"ok","updatedAt":1800000000000,"session":{"usedPercent":18,"windowMinutes":120}},
        "c":{"provider":"c","status":"ok","updatedAt":1800000000000,"session":{"usedPercent":28}},
        "d":{"provider":"d","status":"ok","updatedAt":1800000000000,"weekly":{"usedPercent":9},"session":{"usedPercent":125}}
        """)
        #expect(entries.map { $0.limits.map(\.label) } == [["Weekly"], ["2h"], ["Session"], ["Weekly"]])
    }

    @Test func rateLimitPreservesTheLastObservation() throws {
        let providers = try read("""
        "other":{"provider":"other","status":"error","updatedAt":1799998210000,"weekly":{"usedPercent":21}},
        "empty":{"provider":"empty","status":"error","updatedAt":1800000000000,"weekly":null}
        """)
        #expect(providers.map(\.id) == ["other"])
        let provider = try #require(providers.first)
        #expect(provider.reading(at: now) == .available(remaining: 79, resetsAt: nil))
        #expect(provider.reading(at: now.addingTimeInterval(10)) ==
            .stale(lastRemaining: 79, age: 1800, resetsAt: nil))
    }

    @Test func mixedPeriodsAndMalformedSiblings() throws {
        let result = try read("""
        "cursor":{"provider":"cursor","status":"ok","updatedAt":1800000000000,"monthly":{"usedPercent":90}},
        "gemini":{"provider":"gemini","status":"ok","updatedAt":1800000000000,"session":{"usedPercent":12}},
        "other":{"provider":"acme","status":"ok","updatedAt":1800000000000,"weekly":{"usedPercent":0}},
        "broken":{"provider":"broken","status":"ok","updatedAt":1800000000000,"weekly":{"usedPercent":true}},
        "duplicate":{"provider":"cursor","status":"ok","updatedAt":1800000000000,"monthly":{"usedPercent":90}},
        "invalid":{"provider":"invalid","status":"ok","updatedAt":1800000000000,"weekly":{"usedPercent":120}},
        "inactive":{"provider":"inactive","status":"unavailable","updatedAt":1800000000000,"weekly":{"usedPercent":5}}
        """)
        #expect(result.map(\.id) == ["acme", "cursor", "gemini"])
        #expect(result.map(\.period) == [.weekly, .monthly, .session])
        #expect(result.map { $0.reading(at: now).percentText } == ["100%", "10%", "88%"])
    }
}
