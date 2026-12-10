import AppKit
import Combine
import FreeDeskCore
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
    private var tabSubscription: AnyCancellable?

    init(app: AppConfig) {
        self.app = app
    }

    var isOpen: Bool { window?.isVisible == true }

    /// Shows the window in front with keyboard focus.
    ///
    /// The Dock and the notch are non-activating panels, so when one of
    /// their menus calls this, another app is active. `NSApp.activate()`
    /// (cooperative activation, macOS 14) is only a request that macOS may
    /// refuse when that app did not yield, and then the window was ordered
    /// without becoming key, often behind the active app's windows: the
    /// first "Dock Settings…" seemed to do nothing, and a second one worked.
    /// FreeDesk therefore activates itself regardless of the other app (as
    /// the widget panels and alerts already do), after the menu has closed,
    /// and checks the result once more 0.3 seconds later.
    func show(tab: SettingsTab? = nil) {
        if window == nil { makeWindow() }
        if let tab { model?.tab = tab }
        // A menu item's action runs while the menu is still closing; the
        // activation is done on the next turn of the run loop.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.request = ActivationRequest()
                self?.bringForward()
            }
        }
    }

    /// The pending request to bring Settings forward. It records whether
    /// FreeDesk became active since the request, so the check 0.3 seconds
    /// later does not take focus back after the user switched to another
    /// app (`ActivationRequest`).
    private var request: ActivationRequest?
    private var activeObserver: NSObjectProtocol?

    /// Opens the widget gallery; `welcome` adds the note for a new install.
    func showGallery(welcome: Bool) {
        if window == nil { makeWindow() }
        if welcome { model?.showWelcome = true }
        show(tab: .gallery)
    }

    private func bringForward() {
        guard let window else { return }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.request?.didBecomeActive() }
            }
        }
        request?.sent()
        // Already active (opened from FreeDesk's own window): no
        // notification comes, and nothing needs to be retried.
        if NSApp.isActive { request?.didBecomeActive() }
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        clearInitialFocus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, window.isVisible, let request = self.request else { return }
                switch request.check() {
                case .done:
                    self.request = nil
                case .retry:
                    freedeskLog("settings: FreeDesk did not become active after the request; trying again")
                    self.bringForward()
                case .giveUp:
                    self.request = nil
                    freedeskLog("settings: FreeDesk did not become active; the window is in front without keyboard focus")
                }
            }
        }
    }

    /// AppKit gives the first text field keyboard focus (and selects its
    /// text) when the window becomes key, so typing would replace a value
    /// the user did not choose. No field has focus until the user clicks
    /// one. SwiftUI sets its focus on the next run loop pass, so it is
    /// cleared then too.
    private func clearInitialFocus() {
        window?.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { _ = self?.window?.makeFirstResponder(nil) }
        }
    }

    func close() {
        window?.performClose(nil)
    }

    private func makeWindow() {
        let model = SettingsModel(app: app)
        self.model = model
        // A new tab starts without a focused field too.
        tabSubscription = model.$tab.removeDuplicates().dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.clearInitialFocus() }
        }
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
