import CoreGraphics
import Foundation

/// The geometry that keeps other apps' windows above FreeDesk's Dock.
///
/// macOS has no public API that reserves screen space for a window of
/// another app, so FreeDesk moves or resizes a window that reaches into the
/// Dock band. All rectangles use the accessibility coordinate space: origin
/// at the top-left corner of the main display, y grows downward.
public struct DockBand: Equatable, Sendable {
    /// The Dock window's frame.
    public var dock: CGRect
    /// The top of the area windows may use on that display (below the menu
    /// bar).
    public var usableTop: CGFloat
    /// Space kept free between a window's bottom edge and the Dock's top.
    /// FreeDesk uses 0: windows end exactly at the Dock's top edge.
    public var gap: CGFloat
    /// A window whose bottom edge is at most this far above `limit` (and
    /// that is over the Dock horizontally) counts as placed against the
    /// Dock: it is made taller so it ends exactly at `limit`. This covers
    /// windows left a few points above the Dock by an earlier gap or Dock
    /// position. A window further up is not changed.
    public var snapDistance: CGFloat

    public init(dock: CGRect, usableTop: CGFloat, gap: CGFloat = 0, snapDistance: CGFloat = 12) {
        self.dock = dock
        self.usableTop = usableTop
        self.gap = gap
        self.snapDistance = snapDistance
    }

    /// The lowest y a window's bottom edge may reach.
    public var limit: CGFloat { dock.minY - gap }
    /// The height available above the Dock.
    public var freeHeight: CGFloat { max(0, limit - usableTop) }

    /// True when the window covers part of the Dock (with the gap above it).
    public func overlaps(_ window: CGRect) -> Bool {
        isOverDock(window) && window.maxY > limit + 0.5 && window.minY < dock.maxY
    }

    /// True when the window ends a little above the Dock (within
    /// `snapDistance`, not touching it).
    public func endsJustAbove(_ window: CGRect) -> Bool {
        isOverDock(window) && window.maxY < limit - 0.5 && window.maxY >= limit - snapDistance
            && window.minY >= usableTop - 0.5
    }

    private func isOverDock(_ window: CGRect) -> Bool {
        window.maxX > dock.minX && window.minX < dock.maxX
    }
}

public enum OverlapCorrection: Equatable, Sendable {
    /// The window does not reach the Dock.
    case none
    /// Move the window up; its size stays.
    case move(to: CGPoint)
    /// Set the window's frame (it does not fit above the Dock at its size).
    case resize(to: CGRect)
}

public enum WindowOverlap {
    /// The first correction for a window: move it up when it fits above the
    /// Dock at its size, else make it fill the height above the Dock. A
    /// window that ends just above the Dock (`DockBand.endsJustAbove`) is
    /// made taller so it ends at the Dock's top.
    public static func plan(window: CGRect, band: DockBand) -> OverlapCorrection {
        if band.endsJustAbove(window) {
            return .resize(to: CGRect(x: window.minX, y: window.minY, width: window.width, height: band.limit - window.minY))
        }
        guard band.overlaps(window) else { return .none }
        if window.height <= band.freeHeight {
            return .move(to: CGPoint(x: window.minX, y: band.limit - window.height))
        }
        return .resize(to: CGRect(x: window.minX, y: band.usableTop, width: window.width, height: band.freeHeight))
    }

    /// The correction after a resize that the app did not fully accept (a
    /// minimum or fixed size): move the window up as far as it fits. Returns
    /// `.none` when nothing more can be done; the window then stays where it
    /// is and the Dock stays above it.
    public static func followUp(actual: CGRect, band: DockBand) -> OverlapCorrection {
        guard band.overlaps(actual) else { return .none }
        let y = max(band.usableTop, band.limit - actual.height)
        guard y < actual.minY - 0.5 else { return .none }
        return .move(to: CGPoint(x: actual.minX, y: y))
    }
}

/// Decides when FreeDesk acts on a window, so that its own changes and
/// windows that refuse a size cause no loop of repeated corrections.
///
/// FreeDesk corrects a window at most twice (the plan, then one follow-up)
/// for each frame the user gives it and each Dock band. A window that still
/// overlaps after that is left alone until its frame changes to a frame
/// FreeDesk has not seen, or the Dock band changes (the Dock moved to
/// another display or changed width).
public struct OverlapTracker: Sendable {
    struct Record: Sendable {
        var band: DockBand
        var attempts: Int
        /// Frames that FreeDesk set or saw as the result of its own change.
        var known: [CGRect]
    }

    private var records: [UInt64: Record] = [:]
    public static let maxAttempts = 2

    public init() {}

    /// The correction to apply now for window `id` with frame `frame`.
    public mutating func correction(for id: UInt64, frame: CGRect, band: DockBand) -> OverlapCorrection {
        if var record = records[id], record.band == band, record.known.contains(where: { Self.same($0, frame) }) {
            // A frame FreeDesk caused or already gave up on.
            guard band.overlaps(frame), record.attempts < Self.maxAttempts else { return .none }
            record.attempts += 1
            let next = WindowOverlap.followUp(actual: frame, band: band)
            record.known.append(Self.target(of: next, from: frame))
            records[id] = record
            return next
        }
        // A new frame from the user or the app: start again.
        let next = WindowOverlap.plan(window: frame, band: band)
        if next == .none {
            records[id] = nil
            return .none
        }
        records[id] = Record(band: band, attempts: 1, known: [frame, Self.target(of: next, from: frame)])
        return next
    }

    /// Records the frame a window has after FreeDesk changed it, so the
    /// notification that the change itself causes is not taken as a new
    /// frame from the user.
    public mutating func observedResult(for id: UInt64, frame: CGRect) {
        guard var record = records[id] else { return }
        if !record.known.contains(where: { Self.same($0, frame) }) { record.known.append(frame) }
        records[id] = record
    }

    public mutating func forget(_ id: UInt64) { records[id] = nil }

    /// Number of attempts for a window since its last frame from the user.
    public func attempts(for id: UInt64) -> Int { records[id]?.attempts ?? 0 }

    static func target(of correction: OverlapCorrection, from frame: CGRect) -> CGRect {
        switch correction {
        case .none: return frame
        case .move(let p): return CGRect(origin: p, size: frame.size)
        case .resize(let r): return r
        }
    }

    /// Frames within one point are the same: apps round sizes to whole points.
    public static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }
}
