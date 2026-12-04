import Foundation
import FreeDeskCore

/// How this process runs: normal, mock (`FREEDESK_MOCK=1`) or demo
/// (`FREEDESK_DEMO=1`, `DemoMode`).
enum RunMode {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// Demo mode: synthetic data, the demo support folder, and only the apps
    /// that the configuration names.
    static var isDemo: Bool { DemoMode.isOn(environment) }

    /// Widgets show synthetic data: mock mode or demo mode.
    static var usesSyntheticData: Bool { environment["FREEDESK_MOCK"] == "1" || isDemo }

    /// Mock mode without demo mode: FreeDesk changes nothing outside its own
    /// windows (the macOS Dock settings, other apps' windows, the macOS
    /// screenshot settings stay as they are).
    static var leavesMacUnchanged: Bool { environment["FREEDESK_MOCK"] == "1" && !isDemo }

    /// Whether the built-in widget `id` uses synthetic data. In demo mode the
    /// screenshots widget is real: it watches the demo screenshot folder, so
    /// a screenshot taken during the demo shows in its panel.
    static func usesSyntheticData(widget id: String) -> Bool {
        guard usesSyntheticData else { return false }
        return !(isDemo && id == BuiltInWidget.screenshots.rawValue)
    }

    /// In demo mode, keeps only the running apps whose bundle id the
    /// configuration names (`DemoMode.namedApps`); otherwise all of them.
    static func filterForDemo(_ processes: [RunningProcess], config: FreeDeskConfig) -> [RunningProcess] {
        guard isDemo else { return processes }
        let named = DemoMode.namedApps(config)
        return processes.filter { $0.bundleId.map(named.contains) ?? false }
    }
}
