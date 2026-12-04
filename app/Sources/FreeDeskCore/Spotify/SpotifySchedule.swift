import Foundation

/// When the open Spotify panel reads Spotify again.
///
/// While Spotify plays or is paused, the panel reads every second (position,
/// shuffle, repeat). After a read that failed (no answer, an error) it reads
/// again after 2, 4, 8 and then every 16 seconds, so a Spotify that stalls
/// and recovers on the same track is shown again without a playback
/// notification, and a Spotify that does not answer is not asked every
/// second. While FreeDesk may not control Spotify, it checks every 3 seconds,
/// so a permission allowed in System Settings shows while the panel is open
/// (a denied Apple event returns at once, without a prompt). While Spotify
/// does not run there is nothing to read; FreeDesk reacts to the app's start.
public struct SpotifyPanelPoll: Equatable, Sendable {
    public static let interval: TimeInterval = 1
    public static let waitingInterval: TimeInterval = 2
    public static let deniedInterval: TimeInterval = 3
    public static let maxBackoff: TimeInterval = 16

    /// Failed reads in a row.
    public private(set) var failures = 0
    /// When the next read is due; `nil`: no read until the state changes.
    public private(set) var nextReadAt: Date?

    public init() {}

    /// The panel opened: read at once.
    public mutating func start(at now: Date) {
        failures = 0
        nextReadAt = now
    }

    /// A read started: no further read is due until its result is
    /// recorded.
    public mutating func readStarted() { nextReadAt = nil }

    /// True when a timer tick at `now` should read.
    public func isDue(at now: Date) -> Bool {
        nextReadAt.map { now >= $0 } ?? false
    }

    /// The state after a read (or after a change that FreeDesk saw without
    /// a read) at `now`.
    public mutating func recorded(_ status: SpotifyStatus, at now: Date) {
        let delay: TimeInterval?
        switch status {
        case .running:
            failures = 0
            delay = Self.interval
        case .noAnswer, .failed:
            failures += 1
            delay = min(Self.maxBackoff, pow(2, Double(min(failures, 10))))
        case .permissionDenied:
            failures = 0
            delay = Self.deniedInterval
        case .waiting:
            delay = Self.waitingInterval
        case .notRunning, .starting, .notInstalled:
            failures = 0
            delay = nil
        }
        nextReadAt = delay.map { now.addingTimeInterval($0) }
    }
}

/// Requests that failed, by key, so a request that cannot succeed is not
/// sent again on every read: the next try for a key waits `baseDelay` after
/// the first failure and doubles after each further failure, up to
/// `maxDelay`. At most `capacity` keys are remembered (the oldest failure is
/// dropped). The Spotify widget uses one for album covers (keyed by URL) and
/// one for lyrics lookups (keyed by track).
public struct RequestRetry: Equatable, Sendable {
    public let baseDelay: TimeInterval
    public let maxDelay: TimeInterval
    public let capacity: Int

    private struct Entry: Equatable, Sendable {
        var failures: Int
        var retryAt: Date
        var failedAt: Date
    }
    private var entries: [String: Entry] = [:]

    public init(baseDelay: TimeInterval, maxDelay: TimeInterval, capacity: Int) {
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.capacity = capacity
    }

    /// Album covers: 5 seconds after the first failure, up to 10 minutes,
    /// 32 URLs.
    public static func spotifyArtwork() -> RequestRetry { RequestRetry(baseDelay: 5, maxDelay: 600, capacity: 32) }

    /// Lyrics lookups that failed (network error, timeout, server error):
    /// 30 seconds after the first failure, up to 10 minutes, 32 tracks. A
    /// track without lyrics is not a failure; the lyrics cache keeps that.
    public static func lyrics() -> RequestRetry { RequestRetry(baseDelay: 30, maxDelay: 600, capacity: 32) }

    /// True when `key` may be requested at `now`.
    public func mayLoad(_ key: String, at now: Date) -> Bool {
        guard let e = entries[key] else { return true }
        return now >= e.retryAt
    }

    public mutating func failed(_ key: String, at now: Date) {
        let count = (entries[key]?.failures ?? 0) + 1
        let delay = min(maxDelay, baseDelay * pow(2, Double(min(count - 1, 20))))
        entries[key] = Entry(failures: count, retryAt: now.addingTimeInterval(delay), failedAt: now)
        if entries.count > capacity, let oldest = entries.min(by: { $0.value.failedAt < $1.value.failedAt })?.key {
            entries[oldest] = nil
        }
    }

    public mutating func succeeded(_ key: String) { entries[key] = nil }

    /// The next allowed request for `key`, if it failed before.
    public func retryAt(_ key: String) -> Date? { entries[key]?.retryAt }
}
