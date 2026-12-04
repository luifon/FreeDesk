import CoreGraphics
import Foundation

/// A display, for naming the display a window is on.
public struct PreviewDisplay: Equatable, Sendable {
    public var id: UInt32
    /// `NSScreen.localizedName`.
    public var name: String
    public var isBuiltIn: Bool
    /// Frame in accessibility coordinates (origin top-left of the main
    /// display, y down).
    public var frame: CGRect

    public init(id: UInt32, name: String, isBuiltIn: Bool, frame: CGRect) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.frame = frame
    }
}

/// Short display names for preview cards: "built-in" for the Mac's own
/// display, the display's product name for the others. Two displays with
/// the same name get "left" and "right" (or "1", "2", … from left to right
/// when there are more than two). macOS already adds " (1)", " (2)" to
/// identical monitors' names; that suffix is removed first, because it does
/// not say where the display is.
public enum DisplayNames {
    public static func names(_ displays: [PreviewDisplay]) -> [UInt32: String] {
        var result: [UInt32: String] = [:]
        let external = displays.filter { !$0.isBuiltIn }
        for d in displays where d.isBuiltIn { result[d.id] = "built-in" }
        let groups = Dictionary(grouping: external, by: { baseName($0.name) })
        for (name, group) in groups {
            if group.count == 1 { result[group[0].id] = name; continue }
            let sorted = group.sorted { $0.frame.minX < $1.frame.minX }
            for (i, d) in sorted.enumerated() {
                let suffix = sorted.count == 2 ? (i == 0 ? "left" : "right") : String(i + 1)
                result[d.id] = "\(name) \(suffix)"
            }
        }
        return result
    }

    /// The name without a trailing " (n)" that macOS adds to identical
    /// monitors.
    static func baseName(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) else { return name }
        let inner = name[open.upperBound..<name.index(before: name.endIndex)]
        guard !inner.isEmpty, inner.allSatisfy(\.isNumber) else { return name }
        return String(name[..<open.lowerBound])
    }

    /// The display that holds the largest part of `frame`; `nil` when the
    /// frame is on no display.
    public static func display(for frame: CGRect, in displays: [PreviewDisplay]) -> PreviewDisplay? {
        var best: (PreviewDisplay, CGFloat)?
        for d in displays {
            let i = d.frame.intersection(frame)
            guard !i.isNull, i.width > 0, i.height > 0 else { continue }
            let area = i.width * i.height
            if best == nil || area > best!.1 { best = (d, area) }
        }
        return best?.0
    }
}

/// The windows of an app that belong to another workspace: the preview
/// shows one entry "N in <workspace>" for them (P5 fills it in).
public struct OtherWorkspaceWindows: Equatable, Sendable {
    public var count: Int
    public var workspaceName: String
    public init(count: Int, workspaceName: String) {
        self.count = count
        self.workspaceName = workspaceName
    }
}

/// One window card of the preview panel.
public struct PreviewCard: Equatable, Sendable {
    public var window: PreviewWindow
    public var title: String
    /// Display name, with "· minimized" for a minimized window.
    public var detail: String
    /// Close, minimize and raise need the accessibility element.
    public var hasActions: Bool
}

/// Notes at the bottom of the preview panel: a permission that limits what
/// the panel can show or do.
public enum PreviewNote: Equatable, Sendable {
    /// No Screen Recording: no images, titles come from Accessibility only.
    case screenRecordingNeeded
    /// No Accessibility: no close, minimize or window choice; titles and the
    /// window list come from the window server only.
    case accessibilityNeeded
}

/// Everything the preview panel shows for one Dock entry.
public struct PreviewContent: Equatable, Sendable {
    public var cards: [PreviewCard]
    public var other: OtherWorkspaceWindows?
    public var notes: [PreviewNote]

    public var isEmpty: Bool { cards.isEmpty && other == nil }

    public init(cards: [PreviewCard], other: OtherWorkspaceWindows?, notes: [PreviewNote]) {
        self.cards = cards
        self.other = other
        self.notes = notes
    }

    public static func build(windows: [PreviewWindow], displays: [PreviewDisplay], other: OtherWorkspaceWindows?,
                             screenRecording: Bool, accessibility: Bool) -> PreviewContent {
        let names = DisplayNames.names(displays)
        let cards = windows.map { w -> PreviewCard in
            var parts: [String] = []
            if let f = w.frame, let d = DisplayNames.display(for: f, in: displays), let n = names[d.id] { parts.append(n) }
            if w.isMinimized { parts.append("minimized") }
            return PreviewCard(window: w, title: w.title, detail: parts.joined(separator: " · "),
                               hasActions: w.axIndex != nil)
        }
        var notes: [PreviewNote] = []
        if !screenRecording { notes.append(.screenRecordingNeeded) }
        if !accessibility { notes.append(.accessibilityNeeded) }
        let shownOther = (other?.count ?? 0) > 0 ? other : nil
        return PreviewContent(cards: cards, other: shownOther, notes: notes)
    }
}

/// Sizes and position of the preview panel, from the approved mock
/// (`#preview`, `.pv`: 150-point cards with an 86-point image, 8-point gap
/// and padding).
public enum WindowPreviewLayout {
    public static let cardWidth: CGFloat = 150
    public static let minCardWidth: CGFloat = 110
    public static let imageHeight: CGFloat = 86
    public static let gap: CGFloat = 8
    public static let padding: CGFloat = 8
    /// Image, 4-point space, title line, detail line.
    public static let cardHeight: CGFloat = imageHeight + 4 + 14 + 12
    public static let noteHeight: CGFloat = 16
    /// Space between the Dock window's top and the panel.
    public static let dockGap: CGFloat = 8
    public static let screenMargin: CGFloat = 8

    public struct Result: Equatable, Sendable {
        public var cardWidth: CGFloat
        public var imageHeight: CGFloat
        /// Width of the row of cards; more than the panel's inner width when
        /// the row scrolls sideways.
        public var contentWidth: CGFloat
        public var panelSize: CGSize
    }

    /// `cards` counts the "other workspace" entry too. Cards shrink to
    /// `minCardWidth` (keeping the image's aspect) to fit the display; past
    /// that the row scrolls sideways.
    public static func layout(cards: Int, notes: Int, screenWidth: CGFloat) -> Result {
        let n = CGFloat(max(cards, 1))
        let maxInner = screenWidth - 2 * screenMargin - 2 * padding
        var width = cardWidth
        let needed = n * width + (n - 1) * gap
        if needed > maxInner {
            width = max(minCardWidth, floor((maxInner - (n - 1) * gap) / n))
        }
        let image = floor(imageHeight * width / cardWidth)
        let content = n * width + (n - 1) * gap
        let inner = min(content, maxInner)
        let height = padding * 2 + image + (cardHeight - imageHeight) + CGFloat(notes) * noteHeight
        return Result(cardWidth: width, imageHeight: image, contentWidth: content,
                      panelSize: CGSize(width: inner + 2 * padding, height: height))
    }

    /// Panel origin in AppKit coordinates (y up): centered over the anchor,
    /// kept 8 points inside the display, `dockGap` above the Dock window.
    public static func origin(panelSize: CGSize, anchorMidX: CGFloat, dockTop: CGFloat, screen: CGRect) -> CGPoint {
        let x = min(max(anchorMidX - panelSize.width / 2, screen.minX + screenMargin),
                    screen.maxX - panelSize.width - screenMargin)
        return CGPoint(x: x.rounded(), y: (dockTop + dockGap).rounded())
    }

    /// Pixel size for a capture: the window's aspect inside the card image
    /// box, times the display scale.
    public static func captureSize(window: CGSize, box: CGSize, scale: CGFloat) -> CGSize {
        guard window.width > 0, window.height > 0 else { return CGSize(width: box.width * scale, height: box.height * scale) }
        let f = min(box.width / window.width, box.height / window.height)
        return CGSize(width: max(1, (window.width * f * scale).rounded()), height: max(1, (window.height * f * scale).rounded()))
    }
}
