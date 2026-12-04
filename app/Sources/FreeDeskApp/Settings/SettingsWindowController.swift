import AppKit
import SwiftUI

/// Opens and keeps the one Settings window.
///
/// FreeDesk is an accessory app (no Dock icon, no menu bar), so opening the
/// window also activates the app; otherwise the window would not take key
/// focus and its fields would not accept typing.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let app: AppConfig
    private var window: NSWindow?
    private var model: SettingsModel?

    init(app: AppConfig) {
        self.app = app
    }

    var isOpen: Bool { window?.isVisible == true }

    func show(tab: SettingsTab? = nil) {
        if window == nil { makeWindow() }
        if let tab { model?.tab = tab }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.performClose(nil)
    }

    private func makeWindow() {
        let model = SettingsModel(app: app)
        self.model = model
        let view = SettingsView(model: model, app: app) { [weak self] in self?.close() }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "FreeDesk Settings"
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(srgbRed: 0x0a / 255, green: 0x0a / 255, blue: 0x0a / 255, alpha: 1)
        w.titlebarAppearsTransparent = true
        w.contentMinSize = NSSize(width: 1080, height: 560)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: view)
        w.delegate = self
        w.setFrameAutosaveName("FreeDeskSettings")
        if !w.setFrameUsingName("FreeDeskSettings") { w.center() }
        window = w
    }

    func windowWillClose(_ notification: Notification) {
        // Write a pending change before the window goes.
        model?.saveNow()
    }
}
