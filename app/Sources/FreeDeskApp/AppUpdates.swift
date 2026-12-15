import AppKit
import FreeDeskCore
import Sparkle

@MainActor
final class AppUpdates: NSObject {
    static let shared = AppUpdates()
    private var controller: SPUStandardUpdaterController?

    func start() {
        guard !RunMode.usesSyntheticData, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    func menuItems() -> [NSMenuItem] {
        guard let controller else { return [] }
        let check = NSMenuItem(title: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        check.target = controller
        let automatic = NSMenuItem(title: "Automatically Update FreeDesk", action: #selector(toggleAutomatic), keyEquivalent: "")
        automatic.target = self
        automatic.state = controller.updater.automaticallyChecksForUpdates && controller.updater.automaticallyDownloadsUpdates ? .on : .off
        return [check, automatic, .separator()]
    }

    @objc private func toggleAutomatic() {
        guard let updater = controller?.updater else { return }
        let enabled = !(updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates)
        updater.automaticallyChecksForUpdates = enabled
        updater.automaticallyDownloadsUpdates = enabled
    }
}
