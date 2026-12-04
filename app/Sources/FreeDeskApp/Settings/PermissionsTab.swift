import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import EventKit
import SwiftUI

/// The macOS permissions FreeDesk uses (plan section 2.4): how each is
/// checked and asked for.
enum Permission: String, CaseIterable, Identifiable, Sendable {
    case accessibility = "Accessibility"
    case calendars = "Calendars (full access)"
    case screenRecording = "Screen Recording"
    case automationSpotify = "Automation (Spotify)"
    case microphone = "Microphone"

    var id: String { rawValue }

    var usedBy: String {
        switch self {
        case .accessibility: return "Dock window actions, workspaces, keeping windows above the Dock, badges, pasting dictation, the ⌥Space fallback"
        case .calendars: return "Calendar widget, notch meetings"
        case .screenRecording: return "Window titles of other apps, window preview images"
        case .automationSpotify: return "Spotify widget"
        case .microphone: return "Dictation"
        }
    }

    /// The Privacy & Security pane for this permission.
    var settingsURL: URL {
        let anchor: String
        switch self {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .calendars: anchor = "Privacy_Calendars"
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .automationSpotify: anchor = "Privacy_Automation"
        case .microphone: anchor = "Privacy_Microphone"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }

    enum State: Equatable {
        case granted
        case denied
        case notAsked
        /// The state cannot be read now (Spotify is not running).
        case unknown(String)

        var isUnknown: Bool {
            if case .unknown = self { return true }
            return false
        }

        var text: String {
            switch self {
            case .granted: return "granted"
            case .denied: return "denied"
            case .notAsked: return "not asked yet"
            case .unknown(let why): return why
            }
        }
    }

    /// Reads the current state without showing a prompt.
    func check() -> State {
        switch self {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .calendars:
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess: return .granted
            case .notDetermined: return .notAsked
            case .writeOnly: return .unknown("write-only access; needs full access")
            default: return .denied
            }
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .automationSpotify:
            switch Self.automationStatus(ask: false) {
            case noErr: return .granted
            case OSStatus(errAEEventNotPermitted): return .denied
            case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
            case OSStatus(procNotFound): return .unknown("Spotify is not running; state unknown")
            case let other: return .unknown("unknown (status \(other))")
            }
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            default: return .denied
            }
        }
    }

    /// Shows macOS's prompt where macOS allows it, otherwise opens the
    /// Privacy & Security pane.
    func ask(completion: @escaping @MainActor () -> Void) {
        switch self {
        case .accessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            if !AXIsProcessTrustedWithOptions([key: true] as CFDictionary) { NSWorkspace.shared.open(settingsURL) }
            Task { @MainActor in completion() }
        case .calendars:
            EKEventStore().requestFullAccessToEvents { _, _ in Task { @MainActor in completion() } }
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(settingsURL) }
            Task { @MainActor in completion() }
        case .automationSpotify:
            DispatchQueue.global().async {
                _ = Self.automationStatus(ask: true)
                Task { @MainActor in completion() }
            }
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in completion() } }
        }
    }

    /// `AEDeterminePermissionToAutomateTarget` for Spotify. With `ask` false it
    /// never shows a prompt.
    private static func automationStatus(ask: Bool) -> OSStatus {
        var target = AEAddressDesc()
        let bundleId = "com.spotify.client"
        let created = bundleId.withCString { ptr in
            AECreateDesc(DescType(typeApplicationBundleID), ptr, bundleId.utf8.count, &target)
        }
        guard created == noErr else { return OSStatus(created) }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
    }
}

/// Reads the permission states off the main thread. Each permission is
/// checked on its own, and a permission whose check has not returned is not
/// checked again: `AEDeterminePermissionToAutomateTarget` can block for a long
/// time (observed on macOS 27 while Spotify runs), and a new check every two
/// seconds would leave one blocked thread per check.
@MainActor
final class PermissionMonitor: ObservableObject {
    @Published private(set) var states: [Permission: Permission.State] = [:]
    private var inFlight: Set<Permission> = []

    /// How long a check may take before the row shows that macOS did not
    /// answer. The check keeps running; a late answer replaces the text.
    static let answerLimit: TimeInterval = 3

    func refresh() {
        for p in Permission.allCases where !inFlight.contains(p) {
            inFlight.insert(p)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerLimit) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.inFlight.contains(p), self.states[p] == nil else { return }
                    self.states[p] = .unknown("no answer from macOS after \(Int(Self.answerLimit)) s")
                }
            }
            DispatchQueue.global(qos: .utility).async {
                let state = p.check()
                Task { @MainActor [weak self] in
                    self?.inFlight.remove(p)
                    self?.states[p] = state
                }
            }
        }
    }

    func isChecking(_ p: Permission) -> Bool { inFlight.contains(p) && states[p] == nil }
}

struct PermissionsTab: View {
    @StateObject private var monitor = PermissionMonitor()
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TabTitle(text: "Permissions")
            Note(text: "FreeDesk asks for a permission when a feature that needs it is turned on. Grants survive rebuilds because the app is signed with the same certificate each time.")
            ForEach(Permission.allCases) { p in
                let state = monitor.states[p]
                Card {
                    HStack {
                        Text(p.rawValue).font(SettingsStyle.mono(11.5, .semibold))
                        Spacer()
                        Text(state?.text ?? "checking…")
                            .foregroundStyle(color(state))
                    }
                    Text("Used by: \(p.usedBy)").foregroundStyle(SettingsStyle.muted)
                        .font(SettingsStyle.mono(10.5))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        // Also offered when the state cannot be read: asking is
                        // the only way to get the prompt for a permission whose
                        // check does not answer.
                        if state == .notAsked || state?.isUnknown == true {
                            Button("Ask now") { p.ask { monitor.refresh() } }.buttonStyle(FDButtonStyle())
                        }
                        Button("Open System Settings") { NSWorkspace.shared.open(p.settingsURL) }.buttonStyle(FDButtonStyle())
                    }
                }
            }
            Note(text: "Colors: blue granted, amber not asked yet, red denied, grey cannot be read now.")
        }
        .onAppear { monitor.refresh() }
        .onReceive(timer) { _ in monitor.refresh() }
    }

    private func color(_ s: Permission.State?) -> Color {
        switch s {
        case .granted: return SettingsStyle.ok
        case .notAsked: return SettingsStyle.amber
        case .denied: return SettingsStyle.bad
        default: return SettingsStyle.faint
        }
    }
}
