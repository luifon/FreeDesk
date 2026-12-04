import CoreGraphics
import Foundation

/// One connected display, as macOS reports it.
public struct DisplayDescription: Equatable, Sendable {
    /// The configuration value, `uuid:<display UUID>`.
    public var value: String
    /// The name macOS shows (`NSScreen.localizedName`), often the model.
    public var name: String
    /// `CGDisplaySerialNumber`; 0 when the display reports none.
    public var serial: UInt32
    /// The frame in global coordinates with the y axis pointing up (AppKit).
    public var frame: CGRect
    public var isMain: Bool
    public var isBuiltIn: Bool

    public init(value: String, name: String, serial: UInt32, frame: CGRect, isMain: Bool, isBuiltIn: Bool) {
        self.value = value
        self.name = name
        self.serial = serial
        self.frame = frame
        self.isMain = isMain
        self.isBuiltIn = isBuiltIn
    }
}

/// Labels that tell displays apart in Settings, also two displays of the same
/// model and size: the position relative to the main display (as arranged in
/// System Settings → Displays), the size, and the serial number when another
/// display has the same model name.
///
/// Examples: `Built-in Retina Display · main · 1512×982`,
/// `2460G5 · left of main · 1920×1080 · serial 1234`,
/// `2460G5 · right of main, farther · 1920×1080 · serial 5678`.
public enum DisplayLabels {
    public static func labels(_ displays: [DisplayDescription]) -> [String: String] {
        guard let main = displays.first(where: \.isMain) ?? displays.first else { return [:] }
        var side: [String: String] = [:]
        var distance: [String: CGFloat] = [:]
        for d in displays {
            guard d.value != main.value else { side[d.value] = "main"; continue }
            let dx = d.frame.midX - main.frame.midX, dy = d.frame.midY - main.frame.midY
            side[d.value] = abs(dx) >= abs(dy) ? (dx < 0 ? "left of main" : "right of main")
                                               : (dy > 0 ? "above main" : "below main")
            distance[d.value] = (dx * dx + dy * dy).squareRoot()
        }
        // Two displays on the same side: the nearer keeps the plain word, the
        // others get "farther", "farther 2", …
        var position = side
        for word in Set(side.values) where word != "main" {
            let group = displays.filter { side[$0.value] == word }
                .sorted { (distance[$0.value] ?? 0) < (distance[$1.value] ?? 0) }
            for (n, d) in group.enumerated() where n > 0 {
                position[d.value] = word + (n == 1 ? ", farther" : ", farther \(n)")
            }
        }
        var out: [String: String] = [:]
        for d in displays {
            var parts = [d.name, position[d.value] ?? "", "\(Int(d.frame.width))×\(Int(d.frame.height))"]
            // macOS numbers displays of one model ("2460G5 (1)", "2460G5 (2)");
            // the model without the number decides whether to add the serial.
            let sameName = displays.filter { model($0.name) == model(d.name) }
            if sameName.count > 1 {
                let serialsDiffer = Set(sameName.map(\.serial)).count == sameName.count && d.serial != 0
                parts.append(serialsDiffer ? "serial \(d.serial)"
                                           : "id \(d.value.dropFirst("uuid:".count).prefix(8))")
            }
            out[d.value] = parts.joined(separator: " · ")
        }
        return out
    }

    /// The name without a trailing " (<number>)".
    static func model(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.lastIndex(of: "("),
              Int(name[name.index(after: open)..<name.index(before: name.endIndex)]) != nil else { return name }
        return name[..<open].trimmingCharacters(in: .whitespaces)
    }
}
