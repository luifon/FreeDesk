import AppKit

/// Nucleus's visual tokens (terminal × tiles, near-black + amber).
enum Theme {
    static let bg = NSColor(hex: 0x0a0a0a)
    static let surface = NSColor(hex: 0x141414)
    static let surface2 = NSColor(hex: 0x191919)
    static let border = NSColor(hex: 0x2a2a2a)
    static let ink = NSColor(hex: 0xe5e5e5)
    static let faint = NSColor(hex: 0x707070)
    /// The one accent of the app (Nucleus amber): hover and open borders,
    /// panel titles, selected buttons, links on hover, app icons in the
    /// Dock included. It never means a state (docs/style.md).
    static let amber = NSColor(hex: 0xe6b450)
    static let claude = NSColor(hex: 0xd97757)
    static let ok = NSColor(hex: 0x2fa96b)
    static let down = NSColor(hex: 0xd24b3b)
    static let blue = NSColor(hex: 0x4d9fff)
    /// The warning state color: a value past its first threshold, stale
    /// data, a permission or setup problem, a meeting in 15 minutes or less.
    /// Used only for warning states, never as an accent (docs/style.md).
    static let warn = NSColor(hex: 0xe6b72e)

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont(name: "JetBrains Mono", size: size) ?? .monospacedSystemFont(ofSize: size, weight: weight)
    }
    /// JetBrains Mono in the face of `weight` (Medium, SemiBold, Bold; the
    /// nearest face of the family); the system monospaced font in the same
    /// weight when JetBrains Mono is not installed. `mono` keeps the regular
    /// face of JetBrains Mono for every weight, so the look of the existing
    /// text does not change; use this where the weight carries meaning (the
    /// calendar name label).
    static func monoFace(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        // NSFontManager's weight scale: 5 regular, 6 medium, 8 semibold, 9 bold.
        let w = weight >= .bold ? 9 : weight >= .semibold ? 8 : weight >= .medium ? 6 : 5
        return NSFontManager.shared.font(withFamily: "JetBrains Mono", traits: [], weight: w, size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: weight)
    }
    static func sans(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        // Nucleus uses mono everywhere; keep display type mono too for consistency.
        mono(size, weight)
    }
}

extension NSColor {
    convenience init(hex: Int, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                  green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
    /// Mix this color with another by `t` (0…1 toward `other`).
    func mixed(with other: NSColor, _ t: CGFloat) -> NSColor {
        let a = usingColorSpace(.sRGB) ?? self
        let b = other.usingColorSpace(.sRGB) ?? other
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t,
                       alpha: a.alphaComponent + (b.alphaComponent - a.alphaComponent) * t)
    }
}
