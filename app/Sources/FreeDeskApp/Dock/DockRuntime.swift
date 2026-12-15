import AppKit
import FreeDeskCore

/// Starts the Dock and the macOS Dock manager, and restores the macOS Dock
/// when FreeDesk quits.
///
/// `main.swift` calls `start(appConfig:openSettings:)` once and adds `menuItems()` to the
/// notch's right-click menu. Quitting through `NSApp.terminate`, SIGTERM
/// (launchd, `freedesk-off`), SIGINT or SIGHUP restores the macOS Dock
/// settings before the process exits. After a crash, `FreeDeskDockGuard`
/// restores them.
///
/// Environment:
/// - `FREEDESK_MOCK=1`: the Dock shows, but the macOS Dock settings and other
///   apps' windows are not changed.
/// - `FREEDESK_DEMO=1` (`DemoMode`): synthetic data, but the macOS Dock is
///   hidden and workspaces move the windows of the apps the demo
///   configuration names.
/// - `FREEDESK_MACOS_DOCK=keep`: do not hide the macOS Dock.
/// - `FREEDESK_DOCK=off`: no Dock at all (the notch only).
@MainActor
final class DockRuntime: NSObject {
    static let shared = DockRuntime()

    private(set) var controller: DockController?
    /// Workspaces (P5): the active workspace, window membership, switching.
    private(set) var workspaces: WorkspaceManager?
    private let macDock = MacDockManager()
    private var signalSources: [DispatchSourceSignal] = []
    private var terminating = false

    /// Mock mode without demo mode: the macOS Dock settings and other apps'
    /// windows are not changed (`RunMode.leavesMacUnchanged`).
    var isMockMode: Bool { RunMode.leavesMacUnchanged }

    /// Opens Settings on a tab; set by the app delegate, which owns the
    /// Settings window.
    private var openSettings: ((SettingsTab) -> Void)?

    func start(appConfig: AppConfig, openSettings: @escaping (SettingsTab) -> Void) {
        guard controller == nil else { return }
        self.openSettings = openSettings
        let env = ProcessInfo.processInfo.environment
        installTerminationHandlers()
        if env["FREEDESK_DOCK"] == "off" {
            freedeskLog("dock: FREEDESK_DOCK=off; no Dock")
            return
        }
        // FreeDesk's Dock first, so the macOS Dock is hidden only when its
        // replacement is on screen.
        let controller = DockController(appConfig: appConfig)
        self.controller = controller
        controller.start()
        let workspaces = WorkspaceManager(appConfig: appConfig, mock: isMockMode)
        self.workspaces = workspaces
        workspaces.start(dock: controller)
        controller.bind(workspaces: workspaces)
        if isMockMode || env["FREEDESK_MACOS_DOCK"] == "keep" {
            freedeskLog("dock: the macOS Dock settings are left unchanged (mock mode or FREEDESK_MACOS_DOCK=keep)")
        } else {
            macDock.start()
        }
    }

    /// Items for FreeDesk's own menus (the notch and the Dock background).
    func menuItems() -> [NSMenuItem] {
        let gallery = NSMenuItem(title: "Add widgets…", action: #selector(openGallery), keyEquivalent: "")
        gallery.target = self
        let settings = NSMenuItem(title: "Dock Settings…", action: #selector(openDockSettings), keyEquivalent: "")
        settings.target = self
        return [gallery, settings, .separator()] + AppUpdates.shared.menuItems() + [TurnOff.menuItem(target: self, action: #selector(turnOff))]
    }

    @objc private func openGallery() { openSettings?(.gallery) }

    /// Only "Turn off FreeDesk…", for menus that already have a Settings item.
    func turnOffMenuItem() -> NSMenuItem { TurnOff.menuItem(target: self, action: #selector(turnOff)) }

    @objc private func turnOff() { TurnOff.confirmAndRun() }

    @objc private func openDockSettings() { openSettings?(.dock) }

    /// Opens Settings on `tab` (the quick action `dock-settings`). False
    /// when Settings cannot be opened yet (before `start`).
    @discardableResult
    func showSettings(_ tab: SettingsTab) -> Bool {
        guard let openSettings else { return false }
        openSettings(tab)
        return true
    }

    // MARK: termination

    private func installTerminationHandlers() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        }
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    freedeskLog("received signal \(sig); quitting")
                    self?.shutdown()
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// Restores the macOS Dock. Runs once, from whichever quit path comes first.
    func shutdown() {
        guard !terminating else { return }
        terminating = true
        workspaces?.saveNow()
        macDock.stop()
    }
}
