import AppKit
import FreeDeskCore

/// "Turn off FreeDesk": the same steps as the `freedesk-off` command.
///
/// `freedesk-off` disables and stops the launchd job (launchd sends SIGTERM;
/// FreeDesk restores the macOS Dock and quits), makes sure the macOS Dock
/// settings are restored, and runs the operator's `after-off` hook (for
/// example to start a fallback notch app). `freedesk-on` reverses it. The
/// bundle carries a copy of the script in `Contents/Resources/`, so the menu
/// item works even when `~/.local/bin/freedesk-off` is not installed.
@MainActor
enum TurnOff {
    static func confirmAndRun() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Turn off FreeDesk?"
        alert.informativeText = """
            FreeDesk quits and does not start again at login. The macOS Dock comes back with your earlier settings.

            To turn FreeDesk on again, run freedesk-on in a terminal.
            """
        alert.addButton(withTitle: "Turn Off")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run()
    }

    static func run() {
        let script = Bundle.main.resourceURL?.appendingPathComponent("freedesk-off")
        if let script, FileManager.default.isExecutableFile(atPath: script.path) {
            freedeskLog("turn off: running \(script.path)")
            // Own session: launchd stops FreeDesk's process group with the job.
            if DetachedProcess.spawn([script.path]) != nil { return }
        }
        freedeskLog("turn off: freedesk-off is not in the bundle; restoring the macOS Dock and quitting (the launchd job stays enabled)")
        NSApp.terminate(nil)
    }

    static func menuItem(target: AnyObject, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: "Turn off FreeDesk…", action: action, keyEquivalent: "")
        item.target = target
        item.toolTip = "Quit FreeDesk, stop it from starting at login, and bring back the macOS Dock (freedesk-off)"
        return item
    }
}
