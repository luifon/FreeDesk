import Foundation

/// What a click on a widget tile in the Dock does.
///
/// - A first click opens the tile's panel at once (and closes another open
///   panel).
/// - A click on the tile whose panel is open closes the panel.
/// - For a tile that stands for an app (a Dock app shown as a widget): a
///   second click on the same tile within the double-click interval closes
///   the panel and brings the app forward (the Dock starts the app when it
///   is not running).
/// - A click on another tile in between ends the pair: the next click on the
///   first tile is a first click again.
///
/// Dock icons of apps without a widget do not use this machine; one click
/// brings the app forward.
public struct TileClickMachine: Equatable, Sendable {
    public enum Effect: Equatable, Sendable {
        case openPanel(tile: String)
        case closePanel(tile: String)
        case activateApp(tile: String)
    }

    /// The tile whose panel is open.
    public private(set) var openTile: String?
    private var lastClick: (tile: String, time: TimeInterval)?

    public init() {}

    /// Handles a click on `tile` at `time` (seconds, any monotonic clock).
    /// `doubleClickInterval` is `NSEvent.doubleClickInterval` in the app.
    public mutating func click(tile: String, hasApp: Bool, at time: TimeInterval,
                               doubleClickInterval: TimeInterval) -> [Effect] {
        if hasApp, let last = lastClick, last.tile == tile, time - last.time <= doubleClickInterval, time >= last.time {
            lastClick = nil
            var effects: [Effect] = []
            if let open = openTile {
                effects.append(.closePanel(tile: open))
                openTile = nil
            }
            effects.append(.activateApp(tile: tile))
            return effects
        }
        lastClick = (tile, time)
        if openTile == tile {
            openTile = nil
            return [.closePanel(tile: tile)]
        }
        var effects: [Effect] = []
        if let open = openTile { effects.append(.closePanel(tile: open)) }
        openTile = tile
        effects.append(.openPanel(tile: tile))
        return effects
    }

    /// The panel closed for another reason (a click outside, Esc, the tile
    /// left the Dock).
    public mutating func panelClosed() {
        openTile = nil
        lastClick = nil
    }

    public static func == (a: TileClickMachine, b: TileClickMachine) -> Bool {
        a.openTile == b.openTile && a.lastClick?.tile == b.lastClick?.tile && a.lastClick?.time == b.lastClick?.time
    }
}
