import Foundation

/// When FreeDesk asks macOS to bring a window forward (Settings), it checks
/// once, a moment later, whether the request worked. The check must not
/// pull the window back when the user switched to another app in the
/// meantime: a retry is due only when FreeDesk never became active since the
/// request, whatever app is in front at the time of the check.
public struct ActivationRequest: Equatable, Sendable {
    public private(set) var attempts = 0
    public private(set) var becameActive = false
    public static let maxAttempts = 2

    public init() {}

    /// A new request (or a retry) was sent.
    public mutating func sent() {
        attempts += 1
    }

    /// macOS reported that FreeDesk became active.
    public mutating func didBecomeActive() {
        becameActive = true
    }

    /// The decision at the check after a request.
    public enum Decision: Equatable, Sendable {
        /// FreeDesk became active since the request: nothing to do, also when
        /// the user has switched to another app since.
        case done
        /// FreeDesk never became active: send the request again.
        case retry
        /// It never became active and the attempts are used up.
        case giveUp
    }

    public func check() -> Decision {
        if becameActive { return .done }
        return attempts < Self.maxAttempts ? .retry : .giveUp
    }
}
