import AppKit

/// Colors and fonts of the Dock, from the approved mock
/// (`freedesk-template.html`: `#dock`, `.app`, `.tile`, `.badge`).
enum DockStyle {
    /// Dock bar background (`--bg`).
    static let bar = NSColor(hex: 0x0a0a0a)
    /// Dock bar border (`--line2`).
    static let barBorder = NSColor(hex: 0x303030)
    /// App item background (`--panel2`).
    static let item = NSColor(hex: 0x191919)
    /// App item border (`--line`).
    static let itemBorder = NSColor(hex: 0x2a2a2a)
    /// Widget tile background (`--panel`).
    static let tile = NSColor(hex: 0x141414)
    /// Hover border: the pointer is on a control that a click acts on. The
    /// app's one accent (`Theme.amber`), the same as the widget tiles.
    static let hover = Theme.amber
    /// Running dot: the app has a process (`--muted`).
    static let running = NSColor(hex: 0xababab)
    /// Item labels (`--faint`).
    static let label = NSColor(hex: 0x707070)
    static let ink = NSColor(hex: 0xe5e5e5)
    /// Badge background: the app reports something new (macOS badge red).
    static let badge = NSColor(hex: 0xe0443a)

    static let itemRadius: CGFloat = 11
    static let tileRadius: CGFloat = 9

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        Theme.mono(size, weight)
    }
}
