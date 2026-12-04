import AppKit
import FreeDeskCore

/// Names and icons of installed apps, and the connected displays, for the
/// Settings window.
@MainActor
enum SystemCatalog {
    private static var nameCache: [String: String] = [:]

    /// The app's display name for a bundle id, or the bundle id when the app
    /// is not installed.
    static func appName(_ bundleId: String) -> String {
        if let cached = nameCache[bundleId] { return cached }
        var name = bundleId
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        }
        nameCache[bundleId] = name
        return name
    }

    static func isInstalled(_ bundleId: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) != nil
    }

    /// The name shown for a workspace app entry (a bundle id or
    /// `instance:<id>`).
    static func entryName(_ entry: String, config: FreeDeskConfig) -> String {
        if entry.hasPrefix(Workspace.instancePrefix) {
            let id = String(entry.dropFirst(Workspace.instancePrefix.count))
            return config.dock.instances.first { $0.id == id }?.label ?? entry
        }
        return appName(entry)
    }

    /// Bundle ids of running apps that have a Dock icon (regular apps).
    static func runningRegularApps() -> [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
    }

    /// Asks for an app in `/Applications` and returns its bundle id.
    static func chooseApp() -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose an app"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    /// Asks for a folder and returns its path with `~` for the home folder.
    static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return abbreviate(url.path)
    }

    /// Asks for a file and returns its path with `~` for the home folder.
    static func chooseFile() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return abbreviate(url.path)
    }

    static func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    struct Display: Hashable {
        /// The configuration value: `uuid:<UUID>`.
        let value: String
        let name: String
        let size: CGSize
        let isBuiltIn: Bool
        let isMain: Bool
    }

    /// The connected displays, main display first.
    static func displays() -> [Display] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(number.uint32Value)
            guard let cfuuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                  let uuid = CFUUIDCreateString(nil, cfuuid) as String? else { return nil }
            return Display(value: "uuid:\(uuid)", name: screen.localizedName, size: screen.frame.size,
                           isBuiltIn: CGDisplayIsBuiltin(id) != 0, isMain: CGDisplayIsMain(id) != 0)
        }
        .sorted { $0.isMain && !$1.isMain }
    }
}
