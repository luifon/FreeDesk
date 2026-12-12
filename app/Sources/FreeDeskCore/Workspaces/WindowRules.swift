import Foundation

/// A window rule (`windowRules` in `config.json`): windows that match it
/// always belong to one workspace.
///
/// A window matches when its process is the rule's app and, when the rule
/// has `titleContains`, its title contains that text (case does not
/// matter). The app is a bundle id (the app's processes that no instance
/// rule claims) or an instance rule of `dock.instances` (the processes that
/// rule matches by start argument), the same two forms as a workspace's
/// `items`.
public struct WindowRule: Equatable, Sendable, Identifiable {
    /// Stable id (`a-z`, `0-9`, `-`). Unknown keys inside the rule stay
    /// with it by this id.
    public var id: String
    public var app: AppRef
    /// Text that the window title contains (case does not matter); `nil`
    /// matches every window of the app.
    public var titleContains: String?
    /// The id of the workspace the matching windows belong to.
    public var workspace: String

    public init(id: String, app: AppRef, titleContains: String? = nil, workspace: String) {
        self.id = id
        self.app = app
        self.titleContains = titleContains
        self.workspace = workspace
    }

    /// The workspace app key (`ObservedWindow.app`) of the rule's processes:
    /// the bundle id, or `instance:<id>`.
    public var appKey: String { app.value }
}

/// Finds the window rule of a window.
public enum WindowRuleMatcher {
    /// The first rule that matches a window of the process with app key
    /// `appKey` and title `title`.
    public static func rule(appKey: String, title: String?, rules: [WindowRule]) -> WindowRule? {
        rules.first { matches($0, appKey: appKey, title: title) }
    }

    public static func matches(_ rule: WindowRule, appKey: String, title: String?) -> Bool {
        guard sameKey(rule.appKey, appKey) else { return false }
        guard let text = rule.titleContains, !text.isEmpty else { return true }
        guard let title else { return false }
        return title.range(of: text, options: [.caseInsensitive]) != nil
    }

    /// True when some rule names the app key: the process's windows are
    /// read whatever its activation policy (an app that runs without a Dock
    /// icon, for example a helper process that opens one window).
    public static func names(appKey: String, rules: [WindowRule]) -> Bool {
        rules.contains { sameKey($0.appKey, appKey) }
    }

    /// Bundle ids are compared without case, as macOS does; instance keys
    /// exactly.
    static func sameKey(_ a: String, _ b: String) -> Bool {
        if a.hasPrefix(Workspace.instancePrefix) || b.hasPrefix(Workspace.instancePrefix) { return a == b }
        return a.caseInsensitiveCompare(b) == .orderedSame
    }
}

/// How soon a window rule minimizes a window again that its app keeps
/// bringing back. The first three times in a minute happen at once; after
/// that each time waits twice as long as the last (1 s, 2 s, 4 s … at most
/// 30 s), so an app that un-minimizes its window in a loop does not keep
/// FreeDesk and the app busy. A minute without a minimize resets the count.
/// A ruled window is never left alone.
public struct RuleEnforcementPacer<Key: Hashable & Sendable>: Sendable {
    public static var freeAttempts: Int { 3 }
    public static var window: TimeInterval { 60 }
    public static var maximumDelay: TimeInterval { 30 }

    private var history: [Key: [Date]] = [:]

    public init() {}

    /// Seconds to wait before minimizing `key` at `now`.
    public func delay(_ key: Key, now: Date) -> TimeInterval {
        let recent = (history[key] ?? []).filter { now.timeIntervalSince($0) < Self.window }
        guard recent.count >= Self.freeAttempts else { return 0 }
        let extra = recent.count - Self.freeAttempts
        let wanted = min(pow(2, Double(extra)), Self.maximumDelay)
        let elapsed = now.timeIntervalSince(recent.last!)
        return max(0, wanted - elapsed)
    }

    /// Records a minimize of `key` at `now`.
    public mutating func minimized(_ key: Key, now: Date) {
        var recent = (history[key] ?? []).filter { now.timeIntervalSince($0) < Self.window }
        recent.append(now)
        history[key] = recent
    }

    /// Forgets keys for which `keep` is false (closed windows, quit apps).
    public mutating func retain(where keep: (Key) -> Bool) { history = history.filter { keep($0.key) } }
}
