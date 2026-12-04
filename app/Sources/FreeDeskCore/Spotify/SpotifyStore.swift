import Foundation

/// Reads and writes the last Spotify track that FreeDesk saw,
/// `spotify.json` in FreeDesk's support folder, so the Spotify tile shows it
/// while Spotify does not run. FreeDesk is the only writer; each write goes
/// to a temporary file that then replaces `spotify.json`.
///
/// Format (version 1):
///
/// ```json
/// { "format": "freedesk.spotify/1", "savedAt": "2026-12-04T03:40:00.000Z",
///   "position": 83.2,
///   "track": { "name": "Example Track", "artist": "Example Artist", "album": "Example Album",
///              "duration": 215.0, "artworkURL": "https://example.com/cover.jpg",
///              "uri": "spotify:track:0000000000000000000000" } }
/// ```
///
/// A file that cannot be read counts as no last track; the next write
/// replaces it.
public struct SpotifyStore: Sendable {
    public static let fileName = "spotify.json"
    public static let format = "freedesk.spotify/1"
    /// Longest string kept from a track field (names can be long; a
    /// damaged file must not make the tile slow to draw).
    public static let maxFieldLength = 500

    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() -> SpotifyLastTrack? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return Self.decode(data)
    }

    public func save(_ last: SpotifyLastTrack) throws {
        let data = try Self.encode(last)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
        try data.write(to: temporary)
        if rename(temporary.path, url.path) != 0 {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "cannot replace \(url.path): \(message)"])
        }
    }

    private struct File: Codable {
        var format: String
        var savedAt: String
        var position: Double
        var track: SpotifyTrack
    }

    private static func dateFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    public static func encode(_ last: SpotifyLastTrack) throws -> Data {
        let file = File(format: format, savedAt: dateFormatter().string(from: last.savedAt),
                        position: last.position, track: last.track)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(file)
        data.append(0x0A)
        return data
    }

    public static func decode(_ data: Data) -> SpotifyLastTrack? {
        guard data.count <= 64 * 1024,
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.format == format,
              let savedAt = dateFormatter().date(from: file.savedAt) else { return nil }
        var t = file.track
        func clip(_ s: String) -> String { String(s.prefix(maxFieldLength)) }
        t.name = clip(t.name)
        t.artist = clip(t.artist)
        t.album = clip(t.album)
        t.artworkURL = t.artworkURL.map(clip)
        t.uri = t.uri.flatMap { SpotifyScript.isValidURI($0) ? $0 : nil }
        guard !(t.name.isEmpty && t.artist.isEmpty) else { return nil }
        if !t.duration.isFinite || t.duration < 0 { t.duration = 0 }
        let position = file.position.isFinite ? max(0, file.position) : 0
        return SpotifyLastTrack(track: t, position: t.duration > 0 ? min(position, t.duration) : position, savedAt: savedAt)
    }
}
