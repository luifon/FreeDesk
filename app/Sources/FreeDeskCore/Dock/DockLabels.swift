import Foundation

/// The name that shows above an app icon while the pointer is on it.
///
/// The name of an app is its entry in `dock.appLabels`, else the app's
/// name. `defaultLabel` is the suggestion that Settings fills in for a new
/// `appLabels` entry: the name without a leading vendor word ("Google
/// Chrome" → "Chrome") and without a trailing "Desktop", "Web" or "App"
/// word ("Docker Desktop" → "Docker", "WhatsApp Web" → "WhatsApp").
public enum DockLabels {
    static let vendorWords: Set<String> = ["Adobe", "Amazon", "Apple", "Google", "JetBrains", "Meta", "Microsoft", "Mozilla"]
    static let suffixWords: Set<String> = ["App", "Desktop", "Web"]

    /// The suggested short label for an app name.
    public static func defaultLabel(for name: String) -> String {
        var words = name.split(separator: " ").map(String.init)
        if words.count > 1, vendorWords.contains(words[0]) { words.removeFirst() }
        if words.count > 1, let last = words.last, suffixWords.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    /// The name for an app: the configured label, else the app's name.
    public static func label(name: String, bundleId: String?, configured: [AppLabel]) -> String {
        if let bundleId, let c = configured.first(where: { $0.bundleId.caseInsensitiveCompare(bundleId) == .orderedSame }),
           !c.label.trimmingCharacters(in: .whitespaces).isEmpty {
            return c.label
        }
        return name
    }
}
