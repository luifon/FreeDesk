import Foundation

/// Window thumbnails captured on hover, kept for a short time.
///
/// FreeDesk captures a window only when the pointer opens its preview, never
/// continuously. The cache decides:
/// - whether a stored image is recent enough to show without a new capture
///   (`freshFor`, 2 seconds by default), so moving between Dock items does
///   not capture again;
/// - which images to keep. An image that was not shown for `keepFor`
///   (2 minutes) is removed, except the image of a minimized window: a
///   minimized window cannot be captured, so its last image stays until the
///   window closes or its app quits. At most `maxEntries` images are kept;
///   beyond that the least recently shown go first, images of open windows
///   before images of minimized windows, and images shown in the last
///   `freshFor` seconds last.
///
/// Generic over the image type so tests use plain values.
public struct ThumbnailCache<Image> {
    public struct Entry {
        public var image: Image
        public var capturedAt: Date
        public var lastUsed: Date
        /// The window was minimized when last listed: the image is kept.
        public var isMinimized: Bool
    }

    public let freshFor: TimeInterval
    public let keepFor: TimeInterval
    public let maxEntries: Int
    public private(set) var entries: [WindowKey: Entry] = [:]

    public init(freshFor: TimeInterval = 2, keepFor: TimeInterval = 120, maxEntries: Int = 40) {
        self.freshFor = freshFor
        self.keepFor = keepFor
        self.maxEntries = maxEntries
    }

    public var count: Int { entries.count }

    /// The stored image, if any, marked as used now.
    public mutating func image(for key: WindowKey, now: Date) -> Image? {
        guard var e = entries[key] else { return nil }
        e.lastUsed = now
        entries[key] = e
        return e.image
    }

    /// True when the stored image was captured less than `freshFor` ago.
    public func isFresh(_ key: WindowKey, now: Date) -> Bool {
        guard let e = entries[key] else { return false }
        return now.timeIntervalSince(e.capturedAt) < freshFor
    }

    public mutating func store(_ image: Image, for key: WindowKey, now: Date) {
        entries[key] = Entry(image: image, capturedAt: now, lastUsed: now, isMinimized: false)
        evict(now: now)
    }

    /// Records the windows of one process as just listed: entries of that
    /// process whose window is gone are removed, and the minimized state is
    /// updated.
    public mutating func update(pid: Int32, windows: [PreviewWindow], now: Date) {
        let live = Dictionary(windows.compactMap { w in w.cacheKey.map { ($0, w.isMinimized) } },
                              uniquingKeysWith: { a, _ in a })
        for key in entries.keys where key.pid == pid {
            if let minimized = live[key] {
                entries[key]?.isMinimized = minimized
            } else {
                entries[key] = nil
            }
        }
        evict(now: now)
    }

    /// Marks one window as minimized (FreeDesk minimized it from a card).
    public mutating func markMinimized(_ key: WindowKey) {
        entries[key]?.isMinimized = true
    }

    /// Removes every image (Screen Recording went off).
    public mutating func removeAll() {
        entries = [:]
    }

    /// Removes every image of a process (the app quit).
    public mutating func removeAll(pid: Int32) {
        entries = entries.filter { $0.key.pid != pid }
    }

    /// Keeps only processes that still run.
    public mutating func retain(pids: Set<Int32>) {
        entries = entries.filter { pids.contains($0.key.pid) }
    }

    public mutating func evict(now: Date) {
        entries = entries.filter { _, e in e.isMinimized || now.timeIntervalSince(e.lastUsed) < keepFor }
        guard entries.count > maxEntries else { return }
        // Images shown in the last `freshFor` seconds (the panel on screen
        // now) go last; before them open windows' images, then minimized
        // ones; oldest use first.
        func recent(_ e: Entry) -> Bool { now.timeIntervalSince(e.lastUsed) < freshFor }
        let order = entries.sorted { a, b in
            if recent(a.value) != recent(b.value) { return !recent(a.value) }
            if a.value.isMinimized != b.value.isMinimized { return !a.value.isMinimized }
            return a.value.lastUsed < b.value.lastUsed
        }
        for (key, _) in order.prefix(entries.count - maxEntries) { entries[key] = nil }
    }
}
