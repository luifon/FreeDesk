import Foundation

/// The short label under an app icon in the Dock.
///
/// The label has room for 9 characters at the Dock's label size. The label
/// of an app is, in order: its entry in `dock.appLabels`, or its name
/// without a leading vendor word ("Google Chrome" → "Chrome") and without
/// a trailing "Desktop", "Web" or "App" word ("Docker Desktop" → "Docker",
/// "WhatsApp Web" → "WhatsApp"). A label longer than 9 characters shows 8
/// characters and "…".
public enum DockLabels {
    public static let maxLength = 9
    static let vendorWords: Set<String> = ["Adobe", "Amazon", "Apple", "Google", "JetBrains", "Meta", "Microsoft", "Mozilla"]
    static let suffixWords: Set<String> = ["App", "Desktop", "Web"]

    /// The default short label for an app name.
    public static func defaultLabel(for name: String) -> String {
        var words = name.split(separator: " ").map(String.init)
        if words.count > 1, vendorWords.contains(words[0]) { words.removeFirst() }
        if words.count > 1, let last = words.last, suffixWords.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    /// The label for an app: the configured label, else the default.
    public static func label(name: String, bundleId: String?, configured: [AppLabel]) -> String {
        if let bundleId, let c = configured.first(where: { $0.bundleId.caseInsensitiveCompare(bundleId) == .orderedSame }),
           !c.label.trimmingCharacters(in: .whitespaces).isEmpty {
            return c.label
        }
        return defaultLabel(for: name)
    }

    /// `label` cut to `maxLength` characters, with "…" when it is longer.
    public static func fit(_ label: String) -> String {
        label.count <= maxLength ? label : String(label.prefix(maxLength - 1)) + "…"
    }
}
