import CoreGraphics
import Foundation

/// Puts a recorded frame on a display as it is now.
///
/// Records and saved layouts store frames in global coordinates together
/// with the frame of their display at that time. When the display is
/// connected again in another place of the arrangement (same UUID, new
/// origin), the frame is moved with the display, then kept inside the
/// display's usable area. Every frame that FreeDesk writes to a window goes
/// through `place`.
public enum ScreenPlacement {
    /// `recordedDisplay`: the display's usable frame when the frame was
    /// recorded; `nil` for records written before FreeDesk stored it.
    /// `current`: the display's usable frame now.
    public static func place(_ frame: CGRect, recordedDisplay: CGRect?, current: CGRect) -> CGRect {
        var f = frame
        if let old = recordedDisplay {
            f.origin.x += current.minX - old.minX
            f.origin.y += current.minY - old.minY
        } else if visibleShare(f, in: current) < 0.5 {
            // An older record whose display moved: its coordinates say
            // nothing about where on the display it was. Centered on it.
            let size = CGSize(width: min(f.width, current.width), height: min(f.height, current.height))
            f = CGRect(x: current.midX - size.width / 2, y: current.midY - size.height / 2,
                       width: size.width, height: size.height)
        }
        return clamp(f, to: current)
    }

    /// The frame with its size limited to the display and its origin moved
    /// so the whole frame is inside the display.
    public static func clamp(_ frame: CGRect, to display: CGRect) -> CGRect {
        let w = min(frame.width, display.width)
        let h = min(frame.height, display.height)
        let x = min(max(frame.minX, display.minX), display.maxX - w)
        let y = min(max(frame.minY, display.minY), display.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The position for a window whose app kept another size (a fixed-size
    /// window): the wanted origin, moved so the actual size is inside the
    /// display.
    public static func origin(for wanted: CGPoint, actualSize: CGSize, display: CGRect) -> CGPoint {
        clamp(CGRect(origin: wanted, size: actualSize), to: display).origin
    }

    /// The part of `frame` that is on `display`, as a share of the frame.
    static func visibleShare(_ frame: CGRect, in display: CGRect) -> CGFloat {
        let i = frame.intersection(display)
        guard !i.isNull, frame.width > 0, frame.height > 0 else { return 0 }
        return (i.width * i.height) / (frame.width * frame.height)
    }
}

/// Whether Accessibility lists every window of an app.
///
/// Measured on 2026-12-04 (macOS 27.2): after interrupted window actions
/// and restarts of the macOS Dock, Chrome and Obsidian answered
/// `kAXWindowsAttribute` with success and an empty list while the window
/// server showed their windows on screen; a hit test still reached the
/// windows. An app whose on-screen windows are missing from the
/// accessibility answer is "degraded": FreeDesk keeps its records as they
/// are (not closed, workspace unchanged), does not hide it from the Dock,
/// names it in the workspace tile, and tries again with a growing interval.
public enum WindowCoverage {
    /// Window-server windows smaller than this are not counted (helper
    /// windows, drag images).
    public static let minimumSide: CGFloat = 50

    /// The window ids of `onScreen` (the app's on-screen layer-0 windows)
    /// that the accessibility answer did not contain.
    public static func missing(accessibility: Set<UInt32>, onScreen: [(id: UInt32, bounds: CGRect)]) -> [UInt32] {
        onScreen.filter { $0.bounds.width >= minimumSide && $0.bounds.height >= minimumSide && !accessibility.contains($0.id) }
            .map(\.id)
    }
}

/// When to try the expensive recovery of one item again: 2, 4, 8, … up to
/// 60 seconds after each failed try; reset when it succeeds.
public struct RetryBackoff<Key: Hashable & Sendable>: Sendable {
    public static var first: TimeInterval { 2 }
    public static var maximum: TimeInterval { 60 }

    private var next: [Key: (at: Date, interval: TimeInterval)] = [:]

    public init() {}

    /// True when `key` may be tried at `now`.
    public func due(_ key: Key, now: Date) -> Bool {
        guard let n = next[key] else { return true }
        return now >= n.at
    }

    public mutating func failed(_ key: Key, now: Date) {
        let interval = next[key].map { min($0.interval * 2, Self.maximum) } ?? Self.first
        next[key] = (now.addingTimeInterval(interval), interval)
    }

    public mutating func succeeded(_ key: Key) { next[key] = nil }

    /// Forgets keys that are not in `live` (closed windows, quit apps).
    public mutating func retain(_ live: Set<Key>) { next = next.filter { live.contains($0.key) } }

    public func interval(_ key: Key) -> TimeInterval? { next[key]?.interval }
}
