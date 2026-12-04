import Foundation

// Timed lyrics for the Spotify widget's lyrics mode: the LRC text that
// LRCLIB returns in `syncedLyrics`, read into timed lines, and the rules for
// which line is sung at a player position.

/// One line of timed lyrics.
public struct LyricLine: Equatable, Sendable {
    /// Seconds from the start of the track, after the file's `offset`.
    public var time: Double
    /// The text without tags; empty for a line that marks a pause in the
    /// singing (an instrumental part).
    public var text: String

    public init(time: Double, text: String) {
        self.time = time
        self.text = text
    }
}

/// The timed lines of one track, sorted by time. Lines with the same time
/// keep their order in the file.
public struct SyncedLyrics: Equatable, Sendable {
    public let lines: [LyricLine]

    /// `nil` when `lines` is empty: lyrics without one timed line are not
    /// timed lyrics.
    public init?(lines: [LyricLine]) {
        guard !lines.isEmpty else { return nil }
        self.lines = lines.enumerated()
            .sorted { $0.element.time != $1.element.time ? $0.element.time < $1.element.time : $0.offset < $1.offset }
            .map(\.element)
    }

    /// The index of the line sung at `position` (the last line whose time is
    /// at or before it), or `nil` before the first line.
    public func currentIndex(at position: Double) -> Int? {
        guard position.isFinite else { return nil }
        // The first index whose time is after `position`.
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= position { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }

    /// The time of the next line change after `position`, or `nil` after the
    /// last line.
    public func nextChange(after position: Double) -> Double? {
        guard position.isFinite else { return nil }
        let next = currentIndex(at: position).map { $0 + 1 } ?? 0
        // Lines with the same time change together.
        return lines[next...].first { $0.time > position }?.time
    }
}

/// Reads LRC text.
///
/// Supported:
/// - time tags `[mm:ss]`, `[mm:ss.x]`, `[mm:ss.xx]`, `[mm:ss.xxx]` and
///   `[mm:ss:xx]`, with any number of minute digits;
/// - several time tags before one text (the text is sung at each time);
/// - `[offset:±n]` in milliseconds: a positive offset shows every line `n`
///   milliseconds earlier (the LRC convention); it applies to the whole file;
/// - word time tags `<mm:ss.xx>` inside the text (enhanced LRC), which are
///   removed;
/// - the ID tags `[ar:]`, `[ti:]`, `[al:]`, `[by:]`, `[length:]` and
///   others, which are ignored, as are lines without a time tag.
public enum LRCParser {
    /// The longest LRC text that is read (LRCLIB entries are a few
    /// kilobytes; a damaged response must not make the panel slow).
    public static let maxLength = 512 * 1024

    public static func parse(_ text: String) -> SyncedLyrics? {
        guard text.utf8.count <= maxLength else { return nil }
        var offset: Double = 0
        var timed: [LyricLine] = []
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            var rest = Substring(rawLine.drop { $0 == "\u{FEFF}" || $0.isWhitespace })
            var times: [Double] = []
            // Leading tags: time tags and ID tags, in any order.
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let body = rest[rest.index(after: rest.startIndex)..<close]
                if let t = timestamp(body) {
                    times.append(t)
                } else if let o = offsetMilliseconds(body) {
                    offset = o
                } else if !isIDTag(body) {
                    // Not a tag: the text itself starts with a bracket.
                    break
                }
                rest = rest[rest.index(after: close)...].drop { $0 == " " || $0 == "\t" }
            }
            guard !times.isEmpty else { continue }
            let lyric = cleanText(rest)
            for t in times { timed.append(LyricLine(time: t, text: lyric)) }
        }
        let shift = offset / 1000
        return SyncedLyrics(lines: timed.map { LyricLine(time: max(0, $0.time - shift), text: $0.text) })
    }

    /// Seconds for `mm:ss`, `mm:ss.f…` or `mm:ss:ff`, or `nil`.
    static func timestamp(_ body: Substring) -> Double? {
        let parts = body.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let minutes = digits(parts[0]) else { return nil }
        var secondsPart = parts[1]
        var fraction: Substring = ""
        if parts.count == 3 {
            // `mm:ss:xx`: hundredths after a second colon.
            fraction = parts[2]
        } else if let dot = secondsPart.firstIndex(of: ".") {
            fraction = secondsPart[secondsPart.index(after: dot)...]
            secondsPart = secondsPart[..<dot]
        }
        guard secondsPart.count == 2 || secondsPart.count == 1, let seconds = digits(secondsPart), seconds < 60 else { return nil }
        var value = Double(minutes * 60 + seconds)
        if parts.count == 3 || !fraction.isEmpty {
            guard (1...3).contains(fraction.count), let f = digits(fraction) else { return nil }
            value += Double(f) / pow(10, Double(fraction.count))
        }
        return value
    }

    private static func digits(_ s: Substring) -> Int? {
        guard !s.isEmpty, s.count <= 6, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(s)
    }

    /// The value of `[offset:±n]` in milliseconds.
    static func offsetMilliseconds(_ body: Substring) -> Double? {
        let lower = body.lowercased()
        guard lower.hasPrefix("offset:") else { return nil }
        let value = lower.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces)
        guard let n = Int(value.hasPrefix("+") ? String(value.dropFirst()) : value), abs(n) <= 3_600_000 else { return nil }
        return Double(n)
    }

    /// `[key:value]` with a key of letters or `#` (ID tags such as `ar`, `ti`,
    /// `length`, `#`).
    private static func isIDTag(_ body: Substring) -> Bool {
        guard let colon = body.firstIndex(of: ":") else { return false }
        let key = body[..<colon]
        return !key.isEmpty && key.count <= 16 && key.allSatisfy { ($0.isASCII && $0.isLetter) || $0 == "#" }
    }

    /// Removes word time tags `<mm:ss.xx>` and surrounding spaces.
    private static func cleanText(_ s: Substring) -> String {
        var out = ""
        var rest = s
        while let open = rest.firstIndex(of: "<") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: ">"),
                  timestamp(rest[rest.index(after: open)..<close]) != nil else {
                out.append("<")
                rest = rest[rest.index(after: open)...]
                continue
            }
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return out.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }
}

/// What the tile and the panel show from timed lyrics.
public enum LyricsDisplay {
    /// Shown for a line without text (a pause in the singing) and before the
    /// first line.
    public static let pauseMark = "♪"

    /// The tile's two lines at `position`: the line sung now and the next
    /// line (`nil` after the last line). Before the first line the tile
    /// shows the pause mark and the first line.
    public static func tileLines(_ lyrics: SyncedLyrics, at position: Double) -> (current: String, next: String?) {
        let index = lyrics.currentIndex(at: position)
        let current = index.map { text(lyrics.lines[$0]) } ?? pauseMark
        let nextIndex = index.map { $0 + 1 } ?? 0
        let next = lyrics.lines.indices.contains(nextIndex) ? text(lyrics.lines[nextIndex]) : nil
        return (current, next)
    }

    /// A line's text, or the pause mark for a line without text.
    public static func text(_ line: LyricLine) -> String {
        line.text.isEmpty ? pauseMark : line.text
    }
}
