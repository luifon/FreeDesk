import AppKit
import Combine
import FreeDeskCore

/// A row of widget tiles in a window at the bottom of a display, styled as
/// the Dock row of the approved mock.
///
/// FreeDesk shows it when started with `FREEDESK_WIDGET_STRIP=1`: it lists
/// every `widgets.custom` entry whose surfaces include `dock`, and
/// `FREEDESK_WIDGET_STRIP_APPS=<bundle id>=<widget id>,…` adds app tiles. It
/// checks tiles and panels without the Dock; the Dock (P3) places the same
/// `WidgetTileView`s from `WidgetHost` in its own row.
@MainActor
final class WidgetStripWindow: NSPanel {
    private let host: WidgetHost
    private let row = NSView()
    private var tiles: [WidgetTileView] = []
    private var subscription: AnyCancellable?

    static let height: CGFloat = DockMetrics.height
    static let padding: CGFloat = 7
    static let gap: CGFloat = 5

    init(host: WidgetHost, library: WidgetLibrary, entries: [(widgetId: String, appBundleId: String?)]) {
        self.host = host
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: Self.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        let background = StripBackgroundView()
        contentView = background
        background.addSubview(row)
        for e in entries {
            let t = host.makeTile(widgetId: e.widgetId, appBundleId: e.appBundleId)
            tiles.append(t)
            row.addSubview(t)
        }
        subscription = library.changes.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutTiles() }
        }
        layoutTiles()
    }

    /// Lays the tiles out in order and centres the window at the bottom of
    /// the main display.
    func layoutTiles() {
        var x = Self.padding
        for t in tiles {
            let w = t.preferredWidth
            t.frame = NSRect(x: x, y: (Self.height - WidgetTileView.height) / 2, width: w, height: WidgetTileView.height)
            x += w + Self.gap
        }
        let width = max(60, x - Self.gap + Self.padding)
        row.frame = NSRect(x: 0, y: 0, width: width, height: Self.height)
        guard let screen = NSScreen.main else { return }
        let f = screen.frame
        setFrame(NSRect(x: f.midX - width / 2, y: f.minY + 6, width: width, height: Self.height), display: true)
    }

    /// Parses `FREEDESK_WIDGET_STRIP_APPS`.
    static func appEntries(_ text: String?) -> [(widgetId: String, appBundleId: String?)] {
        guard let text, !text.isEmpty else { return [] }
        return text.split(separator: ",").compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            return (parts[1], parts[0])
        }
    }
}

private final class StripBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        Theme.bg.setFill(); path.fill()
        path.lineWidth = 1
        Theme.border2.setStroke(); path.stroke()
    }
}
