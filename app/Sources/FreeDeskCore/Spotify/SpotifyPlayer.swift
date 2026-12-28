import Foundation

// The Spotify widget (W5) reads and controls the Spotify app through its
// AppleScript dictionary (`sdef /Applications/Spotify.app`, read 2026-12-03):
// `player state`, `player position`, `shuffling`, `repeating`, `current
// track` (`name`, `artist`, `album`, `duration`, `artwork url`, `spotify
// url`), and the commands `play`, `pause`, `playpause`, `next track`,
// `previous track`, `play track`. This file has the rules that do not need
// AppKit: the scripts' text, how their output is read, how a script error is
// classified, and what the tile and the panel show for each state.

/// The bundle id of the Spotify app.
public let spotifyBundleId = "com.spotify.client"

/// Spotify's `player state`.
public enum SpotifyPlayback: String, Equatable, Sendable, Codable {
    case playing, paused, stopped
}

/// One track as Spotify reports it.
public struct SpotifyTrack: Equatable, Sendable, Codable {
    public var name: String
    public var artist: String
    public var album: String
    /// Length in seconds; 0 when Spotify does not report it.
    public var duration: Double
    /// The album cover (an `https` URL), if any.
    public var artworkURL: String?
    /// `spotify:track:<id>`; `play track` takes it to start this track again.
    public var uri: String?

    public init(name: String, artist: String, album: String = "", duration: Double = 0,
                artworkURL: String? = nil, uri: String? = nil) {
        self.name = name
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkURL = artworkURL
        self.uri = uri
    }
}

/// What one read of the running Spotify returned.
public struct SpotifySnapshot: Equatable, Sendable {
    public var playback: SpotifyPlayback
    /// Seconds from the start of the track at the moment of the read.
    public var position: Double
    public var shuffling: Bool
    public var repeating: Bool
    /// `nil` when Spotify has no current track (nothing played since start).
    public var track: SpotifyTrack?

    public init(playback: SpotifyPlayback, position: Double = 0, shuffling: Bool = false,
                repeating: Bool = false, track: SpotifyTrack? = nil) {
        self.playback = playback
        self.position = position
        self.shuffling = shuffling
        self.repeating = repeating
        self.track = track
    }
}

/// The last track seen, kept in `spotify.json` so the tile can show it while
/// Spotify does not run.
public struct SpotifyLastTrack: Equatable, Sendable {
    public var track: SpotifyTrack
    public var position: Double
    public var savedAt: Date

    public init(track: SpotifyTrack, position: Double, savedAt: Date) {
        self.track = track
        self.position = position
        self.savedAt = savedAt
    }
}

// MARK: - Scripts

/// The AppleScript text that FreeDesk runs. Every script starts with
/// `if application id … is running`: a `tell` to an app that does not run
/// starts it, and only the Play button may start Spotify.
public enum SpotifyScript {
    /// The field separator in the read script's result (ASCII record
    /// separator, which no track name contains).
    public static let separator: Character = "\u{1E}"
    /// The result of every script when Spotify does not run.
    public static let notRunningResult = "freedesk:not-running"
    /// How long a script waits for Spotify before AppleScript stops it
    /// with error -1712.
    public static let timeoutSeconds = 3
    /// How long the first read waits while macOS may show its Automation
    /// prompt: the Apple event waits for the user's answer, and a short
    /// timeout would end the wait and send the event again.
    public static let promptTimeoutSeconds = 120

    /// Reads the state in one Apple event round per property. The result is
    /// the fields of `SpotifyScriptOutput.parse`, separated by
    /// `separator`. Numbers are integers (milliseconds for the position),
    /// so the result does not depend on the decimal separator of the
    /// user's language settings.
    public static let read = makeRead(timeout: timeoutSeconds)
    /// The read used while the Automation permission is not known yet.
    public static let readWaitingForPermission = makeRead(timeout: promptTimeoutSeconds)

    /// Fresh track identification immediately before adding to Liked Songs.
    public static let currentSongURI = wrap("""
        if player state is stopped then return ""
        return spotify url of current track as text
        """)

    private static func makeRead(timeout: Int) -> String {
        wrap("""
            set sep to character id 30
            set out to (player state as text)
            set pos to 0
            try
                set pos to round ((player position) * 1000)
            end try
            set out to out & sep & (pos as text)
            set out to out & sep & (shuffling as text) & sep & (repeating as text)
            try
                set t to current track
                set out to out & sep & "track"
                set out to out & sep & my field(name of t) & sep & my field(artist of t) & sep & my field(album of t)
                set out to out & sep & my field(duration of t) & sep & my field(artwork url of t) & sep & my field(spotify url of t)
            end try
            return out
""", handlers: """
on field(v)
    try
        if v is missing value then return ""
        return (v as text)
    on error
        return ""
    end try
end field
""", timeout: timeout)
    }

    public static let playPause = wrap("playpause")
    public static let play = wrap("play")
    public static let pause = wrap("pause")
    public static let next = wrap("next track")
    public static let previous = wrap("previous track")

    public static func setShuffling(_ on: Bool) -> String { wrap("set shuffling to \(on)") }
    public static func setRepeating(_ on: Bool) -> String { wrap("set repeating to \(on)") }

    /// Seeks to `seconds` (clamped to 0 or more).
    public static func seek(to seconds: Double) -> String {
        let s = max(0, seconds.isFinite ? seconds : 0)
        // A literal real in AppleScript source always uses a full stop.
        return wrap("set player position to \(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), s))")
    }

    /// Plays a track by its `spotify:` URI. Returns `nil` for a URI with
    /// characters that a Spotify URI does not have (the URI comes from a
    /// file and must not change the script).
    public static func playTrack(uri: String) -> String? {
        guard isValidURI(uri) else { return nil }
        return wrap("play track \"\(uri)\"")
    }

    public static func isValidURI(_ uri: String) -> Bool {
        guard uri.hasPrefix("spotify:"), uri.count <= 200 else { return false }
        return uri.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ":" || $0 == "-" || $0 == "_") }
    }

    private static func wrap(_ body: String, handlers: String = "", timeout: Int = timeoutSeconds) -> String {
        """
        if application id "\(spotifyBundleId)" is not running then return "\(notRunningResult)"
        with timeout of \(timeout) seconds
            tell application id "\(spotifyBundleId)"
        \(body)
            end tell
        end timeout
        \(handlers)
        """
    }
}

/// Reads the result of `SpotifyScript.read`.
public enum SpotifyScriptOutput {
    public enum Result: Equatable, Sendable {
        case snapshot(SpotifySnapshot)
        case notRunning
        /// The text has a shape this version does not know.
        case unreadable(String)
    }

    /// Fields: state, position in milliseconds, shuffling, repeating, then
    /// optionally `track`, name, artist, album, duration, artwork URL,
    /// Spotify URI.
    ///
    /// Spotify reports `duration` in milliseconds although its dictionary
    /// says seconds (checked live on 2026-12-04 against the length Spotify
    /// shows); `durationSeconds(reported:)` converts it.
    public static func parse(_ text: String) -> Result {
        if text == SpotifyScript.notRunningResult { return .notRunning }
        let f = text.split(separator: SpotifyScript.separator, omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 4 else { return .unreadable("\(f.count) fields") }
        guard let playback = SpotifyPlayback(rawValue: f[0].trimmingCharacters(in: .whitespaces).lowercased()) else {
            return .unreadable("player state \"\(f[0])\"")
        }
        let position = (Double(f[1]) ?? 0) / 1000
        var snapshot = SpotifySnapshot(playback: playback, position: max(0, position),
                                       shuffling: f[2] == "true", repeating: f[3] == "true")
        if f.count >= 11, f[4] == "track" {
            let name = f[5], artist = f[6]
            // Spotify has a current track object with empty fields after a
            // start with nothing queued.
            if !(name.isEmpty && artist.isEmpty) {
                snapshot.track = SpotifyTrack(name: name, artist: artist, album: f[7],
                                              duration: durationSeconds(reported: Double(f[8]) ?? 0),
                                              artworkURL: f[9].isEmpty ? nil : f[9],
                                              uri: f[10].isEmpty ? nil : f[10])
            }
        }
        return .snapshot(snapshot)
    }

    /// Converts Spotify's `duration` (milliseconds) to seconds.
    public static func durationSeconds(reported: Double) -> Double {
        guard reported.isFinite, reported > 0 else { return 0 }
        return reported / 1000
    }
}

/// Why a script failed, from the AppleScript error number.
public enum SpotifyScriptFailure: Error, Equatable, Sendable {
    /// -1743: the user did not allow FreeDesk to control Spotify
    /// (System Settings › Privacy & Security › Automation).
    case notPermitted
    /// -1712: Spotify did not answer within `SpotifyScript.timeoutSeconds`.
    case noAnswer
    /// -600, -609: Spotify quit while the script ran.
    case notRunning
    case other(code: Int, message: String)

    public static func classify(code: Int, message: String) -> SpotifyScriptFailure {
        switch code {
        case -1743, -1744: return .notPermitted
        case -1712: return .noAnswer
        case -600, -609: return .notRunning
        default: return .other(code: code, message: message)
        }
    }
}

// MARK: - State and display

/// Everything the widget shows, from the app's point of view.
public enum SpotifyStatus: Equatable, Sendable {
    /// No app with the bundle id is installed.
    case notInstalled
    /// Spotify does not run; `last` is the last track FreeDesk saw.
    case notRunning(last: SpotifyLastTrack?)
    /// The Play button started Spotify; FreeDesk waits until it answers.
    case starting(last: SpotifyLastTrack?)
    /// Spotify runs and FreeDesk waits for the user's answer to the
    /// Automation prompt (or has not read the state yet).
    case waiting
    /// The user did not allow FreeDesk to control Spotify.
    case permissionDenied
    /// Spotify did not answer the last read.
    case noAnswer
    /// A read failed for another reason.
    case failed(String)
    case running(SpotifySnapshot)

    public var isRunning: Bool {
        switch self {
        case .notInstalled, .notRunning, .starting: return false
        default: return true
        }
    }
}

/// The color of the tile's second line.
public enum SpotifyTone: Equatable, Sendable {
    /// Normal text: a track that plays.
    case normal
    /// Faint: paused, stopped, not running, waiting.
    case faint
    /// Amber: FreeDesk needs a permission.
    case warn
    /// Red: Spotify does not answer or a read failed.
    case bad
}

/// The two lines of the Dock tile: the label `SPOTIFY` (after the Spotify
/// mark, which the tile draws) and the play glyph with the track
/// (`❚❚ Track · Artist`), as in the approved mock.
public struct SpotifyTileText: Equatable, Sendable {
    public var label: String
    /// `❚❚` while Spotify plays, `▶` when it does not; `nil` when the tile
    /// shows a state without a track or a play button.
    public var glyph: String?
    public var value: String
    public var tone: SpotifyTone
    /// Spotify plays: the tile draws the glyph and the position bar in
    /// Spotify green.
    public var playing: Bool

    /// The value in two parts for a tile that is too narrow for it
    /// (`TileTextFit`): the track name, and the artist, which is dropped
    /// first. For a state without a track: the value and no detail.
    public var title: String
    public var detail: String?

    public init(label: String, glyph: String? = nil, value: String, tone: SpotifyTone, playing: Bool = false,
                title: String? = nil, detail: String? = nil) {
        self.label = label
        self.glyph = glyph
        self.value = value
        self.tone = tone
        self.playing = playing
        self.title = title ?? value
        self.detail = detail
    }

    /// The text of a track with its name and artist as title and detail.
    static func track(label: String, glyph: String?, _ t: SpotifyTrack, tone: SpotifyTone, playing: Bool = false) -> SpotifyTileText {
        let name = t.name.isEmpty ? t.artist : t.name
        let artist = t.name.isEmpty || t.artist.isEmpty ? nil : t.artist
        return SpotifyTileText(label: label, glyph: glyph, value: SpotifyDisplay.trackLine(t), tone: tone, playing: playing,
                               title: name, detail: artist)
    }
}

/// The buttons of the panel and their state.
public struct SpotifyControls: Equatable, Sendable {
    /// The middle button: `❚❚` while Spotify plays, `▶` otherwise.
    public var playGlyph: String
    public var canPlay: Bool
    /// Previous, next, shuffle, repeat and the position bar.
    public var canControl: Bool
    public var shuffleOn: Bool
    public var repeatOn: Bool
}

public enum SpotifyDisplay {
    public static let pauseGlyph = "❚❚"
    public static let playGlyph = "▶"

    /// The tile's text for `status`. The glyph before the track is `❚❚`
    /// while Spotify plays and `▶` when it does not (the same glyphs as the
    /// panel's middle button, as in the approved mock).
    public static func tile(_ status: SpotifyStatus) -> SpotifyTileText {
        let label = "Spotify"
        switch status {
        case .notInstalled:
            return SpotifyTileText(label: label, value: "not installed", tone: .faint)
        case .notRunning(let last):
            if let last { return .track(label: "\(label) · closed", glyph: playGlyph, last.track, tone: .faint) }
            return SpotifyTileText(label: "\(label) · closed", glyph: playGlyph, value: "not running", tone: .faint)
        case .starting(let last):
            if let last {
                return .track(label: "\(label) · starting", glyph: playGlyph, last.track, tone: .faint)
            }
            return SpotifyTileText(label: "\(label) · starting", value: "starting…", tone: .faint)
        case .waiting:
            return SpotifyTileText(label: label, value: "waiting for Spotify…", tone: .faint)
        case .permissionDenied:
            return SpotifyTileText(label: label, value: "needs Automation", tone: .warn)
        case .noAnswer:
            return SpotifyTileText(label: label, value: "no answer", tone: .bad)
        case .failed:
            return SpotifyTileText(label: label, value: "cannot read", tone: .bad)
        case .running(let s):
            guard let track = s.track else {
                return SpotifyTileText(label: label, glyph: playGlyph, value: "nothing playing", tone: .faint)
            }
            let playing = s.playback == .playing
            return .track(label: label, glyph: playing ? pauseGlyph : playGlyph, track,
                          tone: playing ? .normal : .faint, playing: playing)
        }
    }

    /// The share of the shown track that has played (0 to 1) for the
    /// tile's position bar, or `nil` when no track with a known length is
    /// shown.
    public static func tileProgress(_ status: SpotifyStatus, readAt: Date, now: Date) -> Double? {
        let position: Double
        let duration: Double
        switch status {
        case .running(let s):
            guard let d = s.track?.duration else { return nil }
            (position, duration) = (self.position(s, readAt: readAt, now: now), d)
        case .notRunning(let last?), .starting(let last?):
            (position, duration) = (last.position, last.track.duration)
        default:
            return nil
        }
        guard duration > 0, duration.isFinite, position.isFinite else { return nil }
        return min(1, max(0, position / duration))
    }

    /// `Name · Artist`, or the one that is not empty.
    public static func trackLine(_ t: SpotifyTrack) -> String {
        [t.name, t.artist].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The tool tip of the tile.
    public static func toolTip(_ status: SpotifyStatus) -> String {
        switch status {
        case .notInstalled: return "Spotify is not installed"
        case .notRunning(let last):
            return "Spotify is not running" + (last.map { ". Last track: \(trackLine($0.track)). Play starts Spotify" } ?? "")
        case .starting: return "Spotify is starting"
        case .waiting: return "Waiting for Spotify to answer (or for your answer to the Automation prompt)"
        case .permissionDenied: return "FreeDesk may not control Spotify: allow it in System Settings › Privacy & Security › Automation"
        case .noAnswer: return "Spotify did not answer within \(SpotifyScript.timeoutSeconds) seconds"
        case .failed(let reason): return "Spotify state cannot be read: \(reason)"
        case .running(let s):
            guard let t = s.track else { return "Spotify: nothing playing" }
            return "\(s.playback.rawValue.capitalized): \(trackLine(t))" + (t.album.isEmpty ? "" : " (\(t.album))")
        }
    }

    public static func controls(_ status: SpotifyStatus) -> SpotifyControls {
        switch status {
        case .running(let s):
            return SpotifyControls(playGlyph: s.playback == .playing ? pauseGlyph : playGlyph, canPlay: true,
                                   canControl: true, shuffleOn: s.shuffling, repeatOn: s.repeating)
        case .notRunning:
            // Play starts Spotify and plays.
            return SpotifyControls(playGlyph: playGlyph, canPlay: true, canControl: false, shuffleOn: false, repeatOn: false)
        default:
            return SpotifyControls(playGlyph: playGlyph, canPlay: false, canControl: false, shuffleOn: false, repeatOn: false)
        }
    }

    /// The text the panel shows in place of the track, or `nil` when it
    /// shows a track.
    public static func panelMessage(_ status: SpotifyStatus) -> String? {
        switch status {
        case .notInstalled: return "Spotify is not installed."
        case .notRunning(let last): return last == nil ? "Spotify is not running. Play starts it." : nil
        case .starting(let last): return last == nil ? "Spotify is starting…" : nil
        case .waiting: return "Waiting for Spotify. If macOS asks whether FreeDesk may control Spotify, click Allow."
        case .permissionDenied:
            return "FreeDesk may not control Spotify. Allow FreeDesk › Spotify in System Settings › Privacy & Security › Automation."
        case .noAnswer: return "Spotify did not answer within \(SpotifyScript.timeoutSeconds) seconds. FreeDesk tries again on the next change."
        case .failed(let reason): return "Spotify state cannot be read: \(reason)"
        case .running(let s): return s.track == nil ? "Nothing is playing. Play resumes Spotify's last queue." : nil
        }
    }

    /// The track and position the panel shows: the running track, or the
    /// last one while Spotify does not run.
    public static func shownTrack(_ status: SpotifyStatus) -> (track: SpotifyTrack, position: Double)? {
        switch status {
        case .running(let s): return s.track.map { ($0, s.position) }
        case .notRunning(let last), .starting(let last): return last.map { ($0.track, $0.position) }
        default: return nil
        }
    }

    /// The position at `now` for a read at `readAt`: it advances while
    /// Spotify plays, up to the track's length.
    public static func position(_ s: SpotifySnapshot, readAt: Date, now: Date) -> Double {
        var p = s.position
        if s.playback == .playing { p += max(0, now.timeIntervalSince(readAt)) }
        if let d = s.track?.duration, d > 0 { p = min(p, d) }
        return max(0, p)
    }

    /// `m:ss`, or `h:mm:ss` from one hour.
    public static func time(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// The position for a click at `fraction` (0…1) of the position bar.
    public static func seekTarget(fraction: Double, duration: Double) -> Double? {
        guard duration > 0, fraction.isFinite else { return nil }
        return min(max(0, fraction), 1) * duration
    }
}

// MARK: - Play while not running

/// The steps after Play was pressed while Spotify did not run: FreeDesk
/// starts Spotify and reads its state until it answers, then sends `play`;
/// when Spotify is still stopped after that (nothing queued after the
/// start) and the last track is known, it sends `play track` with that
/// track. It stops when Spotify plays or after `limit` seconds.
public struct SpotifyStartPlan: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        /// Read again after a short wait.
        case waitAndRead
        case sendPlay
        case sendPlayTrack(String)
        /// Spotify plays.
        case done
        /// Spotify did not play within the limit.
        case gaveUp
    }

    public static let limit: TimeInterval = 20

    public let startedAt: Date
    public let lastURI: String?
    public private(set) var sentPlay = false
    public private(set) var sentPlayTrack = false

    public init(startedAt: Date, lastURI: String?) {
        self.startedAt = startedAt
        self.lastURI = lastURI.flatMap { SpotifyScript.isValidURI($0) ? $0 : nil }
    }

    /// When FreeDesk stops waiting for Spotify to play, whether or not a
    /// read or a command is still waiting for Spotify's answer (the first
    /// read can wait up to `SpotifyScript.promptTimeoutSeconds` for the
    /// Automation prompt). The widget ends the plan at this time with its
    /// own timer.
    public var deadline: Date { startedAt.addingTimeInterval(Self.limit) }

    public func isExpired(at now: Date) -> Bool { now > deadline }

    /// The next step for the result of a read at `now` (`nil`: Spotify does
    /// not answer yet).
    public mutating func next(after read: SpotifySnapshot?, now: Date) -> Step {
        if let s = read, s.playback == .playing { return .done }
        if isExpired(at: now) { return .gaveUp }
        guard let s = read else { return .waitAndRead }
        if !sentPlay {
            sentPlay = true
            if s.track == nil, let uri = lastURI {
                sentPlayTrack = true
                return .sendPlayTrack(uri)
            }
            return .sendPlay
        }
        if s.playback == .stopped, !sentPlayTrack, let uri = lastURI {
            sentPlayTrack = true
            return .sendPlayTrack(uri)
        }
        return .waitAndRead
    }
}
