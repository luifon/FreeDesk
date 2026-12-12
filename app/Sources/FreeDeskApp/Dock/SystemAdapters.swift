import AppKit
import ApplicationServices
import FreeDeskCore

/// The running apps, with their start arguments.
@MainActor
final class RunningApps {
    /// Start arguments do not change while a process runs; they are read once
    /// per process id.
    private var argumentCache: [pid_t: [String]] = [:]

    /// The running apps that have a Dock icon (activation policy regular).
    func snapshot() -> [RunningProcess] { processes(regularOnly: true) }

    /// Every running app with a bundle id, whatever its activation policy:
    /// also apps without a Dock icon (accessory apps, for example a helper
    /// process that opens one window), for window rules.
    func snapshotAll() -> [RunningProcess] { processes(regularOnly: false) }

    private func processes(regularOnly: Bool) -> [RunningProcess] {
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let live = Set(running.map(\.processIdentifier))
        argumentCache = argumentCache.filter { live.contains($0.key) }
        let apps = running.filter { regularOnly ? $0.activationPolicy == .regular : $0.bundleIdentifier != nil }
        return apps.map { app in
            let pid = app.processIdentifier
            if argumentCache[pid] == nil, let args = ProcessArguments.read(pid: pid) { argumentCache[pid] = args }
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "pid \(pid)"
            return RunningProcess(pid: pid, bundleId: app.bundleIdentifier, name: name,
                                  bundlePath: app.bundleURL?.standardizedFileURL.path,
                                  launchTime: app.launchDate?.timeIntervalSinceReferenceDate,
                                  arguments: argumentCache[pid])
        }
    }
}

/// Reads the macOS Dock's items through its accessibility tree: the `Dock`
/// process → `AXList` → `AXApplicationDockItem` (title, `AXURL`,
/// `AXStatusLabel`, `AXIsApplicationRunning`). Needs Accessibility. The
/// items exist while the macOS Dock is hidden.
final class MacDockReader: @unchecked Sendable {
    struct Snapshot {
        var items: [MacDockItem]
        var elements: [AXUIElement]
    }

    private let queue = DispatchQueue(label: "dev.freedesk.macdock-reader")

    /// Reads on a background queue and calls `completion` on the main queue.
    func read(_ completion: @escaping @MainActor (Snapshot?) -> Void) {
        queue.async {
            let snapshot = Self.readNow()
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(snapshot) } }
        }
    }

    static func readNow() -> Snapshot? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        // A Dock that is restarting does not answer; do not wait 6 seconds.
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let children: [AXUIElement] = AX.value(app, kAXChildrenAttribute),
              let list = children.first(where: { AX.string($0, kAXRoleAttribute) == "AXList" }),
              let entries: [AXUIElement] = AX.value(list, kAXChildrenAttribute)
        else { return nil }

        var snapshot = Snapshot(items: [], elements: [])
        for element in entries where AX.string(element, kAXSubroleAttribute) == "AXApplicationDockItem" {
            let title = AX.string(element, kAXTitleAttribute) ?? ""
            var path: String?
            var raw: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &raw) == .success, let raw {
                if CFGetTypeID(raw) == CFURLGetTypeID() {
                    path = (raw as! URL).standardizedFileURL.path
                } else if let s = raw as? String, let url = URL(string: s) {
                    path = url.standardizedFileURL.path
                }
            }
            let label = AX.string(element, "AXStatusLabel")
            let running = (AX.value(element, "AXIsApplicationRunning") as Bool?) ?? false
            snapshot.items.append(MacDockItem(title: title, bundlePath: path, statusLabel: label, isRunning: running))
            snapshot.elements.append(element)
        }
        return snapshot
    }
}

/// Small helpers for the accessibility API.
enum AX {
    static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success, let raw else { return nil }
        return raw as? T
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? { value(element, attribute) }

    static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success, let raw,
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(raw as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success, let raw,
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(raw as! AXValue, .cgSize, &s) ? s : nil
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = point(element, kAXPositionAttribute), let s = size(element, kAXSizeAttribute) else { return nil }
        return CGRect(origin: p, size: s)
    }

    @discardableResult
    static func setPosition(_ element: AXUIElement, _ p: CGPoint) -> AXError {
        var p = p
        guard let v = AXValueCreate(.cgPoint, &p) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, v)
    }

    @discardableResult
    static func setSize(_ element: AXUIElement, _ s: CGSize) -> AXError {
        var s = s
        guard let v = AXValueCreate(.cgSize, &s) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, v)
    }
}

/// Converts between AppKit screen coordinates (origin at the bottom-left of
/// the main display, y up) and accessibility coordinates (origin at the
/// top-left of the main display, y down).
enum ScreenCoordinates {
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func toAX(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }

    static func fromAX(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }
}
