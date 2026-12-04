import CoreGraphics
import Foundation

/// Space that macOS keeps for its own Dock while that Dock is hidden.
///
/// Seen on macOS 27.2 on 2026-12-04: after a restart of the macOS Dock with
/// `autohide` on, a display's visible frame (`NSScreen.visibleFrame`) can
/// still leave out the Dock's full height (88 points for `tilesize` 62)
/// although the Dock is hidden. Apps that keep their windows inside the
/// visible frame (Orca, other Electron apps) then stop above FreeDesk's Dock
/// and the wallpaper shows between. Turning `autohide` off and on through
/// System Events (the public scripting interface of Dock preferences) makes
/// macOS give the space back. A display whose bottom, left or right edge
/// leaves out more than `threshold` points has such a reservation; the
/// hidden Dock's own trigger strip is about 4 points.
public enum DockReservation {
    public static let threshold: CGFloat = 10

    /// The reserved space of one display (AppKit coordinates), or 0.
    public static func reserved(frame: CGRect, visibleFrame: CGRect) -> CGFloat {
        let bottom = visibleFrame.minY - frame.minY
        let left = visibleFrame.minX - frame.minX
        let right = frame.maxX - visibleFrame.maxX
        let largest = max(bottom, left, right)
        return largest > threshold ? largest : 0
    }

    public enum Action: Equatable, Sendable {
        /// No display has a reservation.
        case none
        /// Turn autohide off and on through System Events.
        case toggle
        /// A toggle already failed for this Dock process and display layout;
        /// FreeDesk does not try again until one of them changes.
        case waitForChange
    }

    /// Decides when to toggle, so a toggle that does not help is not
    /// repeated in a loop.
    public struct Releaser: Sendable {
        /// The situation (Dock process and displays) in which the last
        /// toggle did not remove the reservation.
        public private(set) var failedSituation: String?

        public init() {}

        /// `situation` names the macOS Dock process and the display layout
        /// (for example "dock 35460; 0,0,1512,982").
        public mutating func action(reserved: Bool, situation: String) -> Action {
            guard reserved else {
                failedSituation = nil
                return .none
            }
            return situation == failedSituation ? .waitForChange : .toggle
        }

        /// The result of a toggle in `situation`.
        public mutating func toggled(stillReserved: Bool, situation: String) {
            failedSituation = stillReserved ? situation : nil
        }
    }
}
