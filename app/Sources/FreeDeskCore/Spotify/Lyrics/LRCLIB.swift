import CryptoKit
import Foundation

// The lyrics source of the Spotify widget's lyrics mode: LRCLIB
// (https://lrclib.net, approved by the operator on 2026-12-04). One request
// `GET /api/get?track_name=…&artist_name=…&album_name=…&duration=…` per new
// track; the response's `syncedLyrics` is LRC text. LRCLIB answers 404 when
// it has no entry for the track. Its documentation asks clients to name
// themselves in the User-Agent.

/// The track fields that LRCLIB matches on. Spotify reports the length in
/// seconds with a fraction; LRCLIB takes whole seconds and accepts a
/// difference of about 2 seconds.
public struct LyricsTrackKey: Hashable, Sendable, Codable {
    public var name: String
    public var artist: String
    public var album: String
    public var duration: Int

    public init(name: String, artist: String, album: String, duration: Int) {
        self.name = name
        self.artist = artist
        self.album = album
        self.duration = duration
    }

    /// The key of a Spotify track, or `nil` when the track has no name, no
    /// artist or no length (LRCLIB needs all three).
    public init?(_ track: SpotifyTrack) {
        let name = track.name.trimmingCharacters(in: .whitespaces)
        let artist = track.artist.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !artist.isEmpty, track.duration.isFinite, track.duration >= 1 else { return nil }
        self.init(name: name, artist: artist, album: track.album.trimmingCharacters(in: .whitespaces),
                  duration: Int(track.duration.rounded()))
    }

    /// A file name for the cache: the SHA-256 of the fields, in hexadecimal.
    /// The file also holds the fields, so a lookup checks that it belongs
    /// to this track.
    public var cacheName: String {
        let text = [name, artist, album, String(duration)].joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The result of one lookup that LRCLIB answered.
public enum LyricsAnswer: Equatable, Sendable {
    /// LRC text with at least one timed line.
    case timed(String)
    /// LRCLIB has no timed lyrics for the track: no entry (404), only plain
    /// lyrics, an instrumental track, or timed text without a timed line.
    case none
}

/// Why a lookup did not get an answer. These are not cached; the widget
/// tries again later (`RequestRetry.lyrics`).
public enum LyricsLookupError: Error, Equatable, Sendable {
    /// No connection, a timeout, or another transport error.
    case network(String)
    /// An HTTP status other than 200 and 404.
    case http(Int)
    /// A 200 response that is not the JSON LRCLIB documents, or too large.
    case badResponse
}

public enum LRCLIB {
    public static let getURL = URL(string: "https://lrclib.net/api/get")!
    /// The public repository, named in the User-Agent.
    public static let projectURL = "https://github.com/luifon/FreeDesk"
    /// Seconds until a request without an answer fails.
    public static let requestTimeout: TimeInterval = 10
    /// Seconds until a request fails, however slowly data arrives.
    public static let resourceTimeout: TimeInterval = 20
    /// The largest response that is read.
    public static let maxResponseBytes = 1024 * 1024

    /// `FreeDesk/<version> (https://github.com/luifon/FreeDesk)`. It names
    /// the app and its repository only.
    public static func userAgent(version: String) -> String {
        "FreeDesk/\(version) (\(projectURL))"
    }

    public static func request(for key: LyricsTrackKey, userAgent: String) -> URLRequest {
        var components = URLComponents(url: getURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: key.name),
            URLQueryItem(name: "artist_name", value: key.artist),
            URLQueryItem(name: "album_name", value: key.album),
            URLQueryItem(name: "duration", value: String(key.duration)),
        ]
        // `+` is a space in a query for many servers; send it encoded.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: requestTimeout)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // No cookies: the request carries only the track fields.
        request.httpShouldHandleCookies = false
        return request
    }

    private struct Record: Decodable {
        var syncedLyrics: String?
        var instrumental: Bool?
    }

    /// Reads LRCLIB's response.
    public static func interpret(status: Int, data: Data) -> Result<LyricsAnswer, LyricsLookupError> {
        switch status {
        case 200:
            guard data.count <= maxResponseBytes,
                  let record = try? JSONDecoder().decode(Record.self, from: data) else { return .failure(.badResponse) }
            if record.instrumental == true { return .success(.none) }
            guard let text = record.syncedLyrics, LRCParser.parse(text) != nil else { return .success(.none) }
            return .success(.timed(text))
        case 404:
            return .success(.none)
        default:
            return .failure(.http(status))
        }
    }

    /// Sends the request for `key` through `transport` (the app passes
    /// `URLSession`; the tests pass a closure) and reads the answer.
    public static func lookup(_ key: LyricsTrackKey, userAgent: String,
                              transport: @Sendable (URLRequest) async throws -> (Data, URLResponse))
        async -> Result<LyricsAnswer, LyricsLookupError> {
        let request = request(for: key, userAgent: userAgent)
        do {
            let (data, response) = try await transport(request)
            guard let http = response as? HTTPURLResponse else { return .failure(.badResponse) }
            return interpret(status: http.statusCode, data: data)
        } catch is CancellationError {
            return .failure(.network("cancelled"))
        } catch {
            return .failure(.network((error as NSError).localizedDescription))
        }
    }

    /// A URL session for LRCLIB: the timeouts above, no cookies, no URL
    /// cache (the lyrics cache is FreeDesk's own).
    public static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = requestTimeout
        c.timeoutIntervalForResource = resourceTimeout
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }
}
