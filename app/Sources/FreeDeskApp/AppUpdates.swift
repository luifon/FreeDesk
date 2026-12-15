import Sparkle
import SwiftUI

struct AboutTab: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TabTitle(text: "About FreeDesk")
            Text("Version \(version)").font(SettingsStyle.mono(13))
            SectionTitle(text: "Updates")
            Note(text: "FreeDesk contacts GitHub only when you check for updates. You choose whether to download and install a release.")
            Button("Check for Updates…") { AppUpdates.check() }
                .buttonStyle(FDButtonStyle())
                .disabled(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil)
        }
    }
}

@MainActor
private enum AppUpdates {
    // Lazily initialize Sparkle on the first click. Override 0.1.0 preferences
    // before starting it so even a previously enabled updater stays manual.
    private static let controller: SPUStandardUpdaterController = {
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        controller.updater.automaticallyChecksForUpdates = false
        controller.updater.automaticallyDownloadsUpdates = false
        controller.startUpdater()
        return controller
    }()

    static func check() {
        controller.checkForUpdates(nil)
    }
}
