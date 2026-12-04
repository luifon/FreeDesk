import Combine
import Foundation

/// The current minute and the Mac's time zone, published for everything
/// that shows a time or an offset from local time: the clocks tile and
/// panel and the offsets in Settings › Widgets › Clocks. One value for all
/// of them, so they always agree.
///
/// `reading` changes at each minute boundary and at once when one of the
/// `triggers` is posted (the app gives the system clock change, the system
/// time zone change and wake from sleep). Each update reads the time zone
/// again through `zone`, so a time zone change of the Mac is seen.
@MainActor
public final class LocalClock: ObservableObject {
    public struct Reading: Equatable, Sendable {
        public let now: Date
        public let zone: TimeZone
        public init(now: Date, zone: TimeZone) {
            self.now = now
            self.zone = zone
        }
    }

    /// A notification that makes the clock read the time and zone again.
    public struct Trigger {
        public let center: NotificationCenter
        public let name: Notification.Name
        public init(_ center: NotificationCenter, _ name: Notification.Name) {
            self.center = center
            self.name = name
        }
    }

    @Published public private(set) var reading: Reading

    private let now: () -> Date
    private let zone: () -> TimeZone
    private let usesTimer: Bool
    // Read in `deinit`, which is not isolated to the main actor (an
    // isolated deinit needs macOS 15.4). The owners keep the clock on the
    // main thread, so `deinit` runs there.
    private nonisolated(unsafe) var timer: Timer?
    private nonisolated(unsafe) var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    /// The Mac's time zone, read again: `TimeZone.current` keeps the zone
    /// it read first until `resetSystemTimeZone`.
    public nonisolated static func systemZone() -> TimeZone {
        NSTimeZone.resetSystemTimeZone()
        return TimeZone.current
    }

    /// - Parameters:
    ///   - now: the current moment.
    ///   - zone: the local time zone.
    ///   - triggers: notifications after which the clock reads again.
    ///   - usesTimer: false stops the clock between triggers (tests, and a
    ///     fixed synthetic moment).
    public init(now: @escaping () -> Date = Date.init, zone: @escaping () -> TimeZone = LocalClock.systemZone,
                triggers: [Trigger] = [], usesTimer: Bool = true) {
        self.now = now
        self.zone = zone
        self.usesTimer = usesTimer
        reading = Reading(now: now(), zone: zone())
        for t in triggers {
            let token = t.center.addObserver(forName: t.name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            tokens.append((t.center, token))
        }
        schedule()
    }

    deinit {
        timer?.invalidate()
        for (center, token) in tokens { center.removeObserver(token) }
    }

    /// Reads the time and the zone now, publishes them when they changed,
    /// and schedules the next minute boundary.
    public func refresh() {
        let next = Reading(now: now(), zone: zone())
        // Publish only a new minute or a new zone, so views redraw once a
        // minute and not on every trigger.
        if next.zone.identifier != reading.zone.identifier
            || Self.minute(next.now) != Self.minute(reading.now)
            || next.zone.secondsFromGMT(for: next.now) != reading.zone.secondsFromGMT(for: reading.now) {
            reading = next
        }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard usesTimer else { return }
        let t = Timer(fire: CityClocks.nextMinute(after: now()), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private static func minute(_ d: Date) -> Int {
        Int((d.timeIntervalSinceReferenceDate / 60).rounded(.down))
    }
}
