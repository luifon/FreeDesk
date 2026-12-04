import Foundation

/// The answers of LRCLIB on disk, one file per track in
/// `~/Library/Application Support/FreeDesk/lyrics-cache/`, so each track is
/// requested once.
///
/// File `<LyricsTrackKey.cacheName>.json` (version 1):
///
/// ```json
/// { "format": "freedesk.lyrics/1", "savedAt": "2026-12-04T03:40:00.000Z",
///   "track": { "name": "Example Track", "artist": "Example Artist", "album": "Example Album", "duration": 215 },
///   "timed": "[00:01.00]Example line" }
/// ```
///
/// `timed` is `null` when LRCLIB has no timed lyrics for the track; that
/// answer expires after `noneLifetime`, because LRCLIB entries are added
/// over time. Timed lyrics do not expire.
///
/// The folder is bounded: after each write, while it has more than
/// `maxFiles` files or more than `maxBytes` bytes, the least recently used
/// files are deleted (a read sets a file's modification date) until it has
/// at most 90 % of each limit. A file that cannot be read counts as missing.
public struct LyricsCache: Sendable {
    public static let folderName = "lyrics-cache"
    public static let format = "freedesk.lyrics/1"
    public static let noneLifetime: TimeInterval = 7 * 24 * 3600

    public let directory: URL
    public let maxFiles: Int
    public let maxBytes: Int

    public init(directory: URL, maxFiles: Int = 1000, maxBytes: Int = 10 * 1024 * 1024) {
        self.directory = directory
        self.maxFiles = maxFiles
        self.maxBytes = maxBytes
    }

    private struct File: Codable {
        var format: String
        var savedAt: String
        var track: LyricsTrackKey
        var timed: String?
    }

    private func url(_ key: LyricsTrackKey) -> URL {
        directory.appendingPathComponent(key.cacheName + ".json")
    }

    private static func dateFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    /// The cached answer for `key`, or `nil` when there is none (or it
    /// expired). A hit marks the file as recently used.
    public func load(_ key: LyricsTrackKey, now: Date = Date()) -> LyricsAnswer? {
        let u = url(key)
        guard let data = try? Data(contentsOf: u), data.count <= LRCLIB.maxResponseBytes,
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.format == Self.format, file.track == key,
              let savedAt = Self.dateFormatter().date(from: file.savedAt) else { return nil }
        let answer: LyricsAnswer
        if let text = file.timed {
            guard LRCParser.parse(text) != nil else { return nil }
            answer = .timed(text)
        } else {
            guard now.timeIntervalSince(savedAt) < Self.noneLifetime, savedAt <= now.addingTimeInterval(60) else { return nil }
            answer = .none
        }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: u.path)
        return answer
    }

    /// Writes the answer for `key` (to a temporary file that then replaces
    /// the cache file) and removes the least recently used files beyond the
    /// limits.
    public func save(_ answer: LyricsAnswer, for key: LyricsTrackKey, now: Date = Date()) throws {
        let timed: String?
        switch answer {
        case .timed(let text): timed = text
        case .none: timed = nil
        }
        let file = File(format: Self.format, savedAt: Self.dateFormatter().string(from: now), track: key, timed: timed)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(file)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = url(key)
        let temporary = directory.appendingPathComponent(".\(target.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
        try data.write(to: temporary)
        if rename(temporary.path, target.path) != 0 {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "cannot replace \(target.path): \(message)"])
        }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: target.path)
        prune()
    }

    /// Deletes the least recently used cache files while the folder is over
    /// a limit. Only `*.json` files of the cache are counted and deleted.
    public func prune() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                    options: [.skipsHiddenFiles]) else { return }
        var files: [(url: URL, date: Date, size: Int)] = urls.compactMap { u in
            guard u.pathExtension == "json", let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
            return (u, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard files.count > maxFiles || total > maxBytes else { return }
        files.sort { $0.date < $1.date }
        let fileTarget = maxFiles * 9 / 10
        let byteTarget = maxBytes * 9 / 10
        var count = files.count
        for f in files {
            guard count > fileTarget || total > byteTarget else { break }
            if (try? fm.removeItem(at: f.url)) != nil {
                count -= 1
                total -= f.size
            }
        }
    }
}
