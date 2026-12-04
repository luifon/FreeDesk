import Foundation

/// What the lyrics mode has for the shown track.
public enum LyricsState: Equatable, Sendable {
    /// The panel is closed and the tile switch is off, or no track plays
    /// (nothing is requested).
    case off
    /// The cache or LRCLIB is being asked.
    case loading
    case timed(SyncedLyrics)
    /// LRCLIB has no timed lyrics for the track.
    case none
    /// The lookup failed; the widget tries again at `retryAt`.
    case failed(LyricsLookupError, retryAt: Date?)

    public var lyrics: SyncedLyrics? {
        if case .timed(let l) = self { return l }
        return nil
    }

    /// The one-line note the panel shows in place of the lyrics area, or
    /// `nil` when it shows lyrics or nothing.
    public func panelNote(now: Date) -> String? {
        switch self {
        case .off, .timed: return nil
        case .loading: return "Looking up timed lyrics…"
        case .none: return "No timed lyrics for this song"
        case .failed(let error, let retryAt):
            let reason: String
            switch error {
            case .network: reason = "no connection to LRCLIB"
            case .http(let code): reason = "LRCLIB answered \(code)"
            case .badResponse: reason = "LRCLIB answer not readable"
            }
            guard let retryAt else { return "Lyrics lookup failed: \(reason)" }
            let seconds = max(0, Int(retryAt.timeIntervalSince(now).rounded(.up)))
            let wait = seconds >= 60 ? "\((seconds + 59) / 60) min" : "\(seconds) s"
            return "Lyrics lookup failed: \(reason) · retry in \(wait)"
        }
    }
}

/// How often the tile reads Spotify's position while it shows lyrics and
/// Spotify plays, so a seek done in Spotify moves the lyrics without the
/// panel being open. Spotify's playback notification covers play, pause
/// and a track change; it does not report a seek reliably.
public enum SpotifyLyricsPoll {
    public static let interval: TimeInterval = 4
}
