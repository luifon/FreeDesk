import Foundation
import Testing
@testable import FreeDeskCore

/// W5 Spotify: how the read script's result is read, how a script error is
/// classified, what the tile and the panel show for each state, the steps
/// after Play while Spotify does not run, the last-track file, and the
/// clicks on the Spotify tile.

private let sep = String(SpotifyScript.separator)

private func output(_ fields: [String]) -> String { fields.joined(separator: sep) }

private let exampleTrack = SpotifyTrack(name: "Example Track", artist: "Example Artist", album: "Example Album",
                                        duration: 215, artworkURL: "https://example.com/cover.jpg",
                                        uri: "spotify:track:0000000000000000000000")

@Suite("Spotify script output")
struct SpotifyScriptOutputTests {
    @Test("A playing track with every field")
    func playing() {
        let text = output(["playing", "83250", "true", "false", "track", "Example Track", "Example Artist", "Example Album",
                           "215000", "https://example.com/cover.jpg", "spotify:track:0000000000000000000000"])
        #expect(SpotifyScriptOutput.parse(text) == .snapshot(SpotifySnapshot(
            playback: .playing, position: 83.25, shuffling: true, repeating: false, track: exampleTrack)))
    }

    @Test("Paused, stopped and the state names")
    func states() {
        for (raw, state) in [("paused", SpotifyPlayback.paused), ("stopped", .stopped), ("Playing", .playing)] {
            guard case .snapshot(let s) = SpotifyScriptOutput.parse(output([raw, "0", "false", "false"])) else {
                Issue.record("\(raw) not read"); continue
            }
            #expect(s.playback == state)
            #expect(s.track == nil)
        }
    }

    @Test("Empty fields: no cover, no URI; a track without name and artist is no track")
    func emptyFields() {
        let partial = output(["paused", "0", "false", "false", "track", "Local File", "", "", "0", "", ""])
        guard case .snapshot(let s) = SpotifyScriptOutput.parse(partial) else { Issue.record("not read"); return }
        #expect(s.track == SpotifyTrack(name: "Local File", artist: "", album: "", duration: 0, artworkURL: nil, uri: nil))

        let empty = output(["stopped", "0", "false", "false", "track", "", "", "", "0", "", ""])
        guard case .snapshot(let e) = SpotifyScriptOutput.parse(empty) else { Issue.record("not read"); return }
        #expect(e.track == nil)
    }

    @Test("Not running, and results this version does not know")
    func otherResults() {
        #expect(SpotifyScriptOutput.parse(SpotifyScript.notRunningResult) == .notRunning)
        #expect(SpotifyScriptOutput.parse("") == .unreadable("1 fields"))
        #expect(SpotifyScriptOutput.parse(output(["buffering", "0", "false", "false"])) == .unreadable("player state \"buffering\""))
    }

    @Test("A negative or unreadable position is 0; duration is milliseconds")
    func numbers() {
        guard case .snapshot(let s) = SpotifyScriptOutput.parse(output(["paused", "-5", "false", "false"])) else {
            Issue.record("not read"); return
        }
        #expect(s.position == 0)
        #expect(SpotifyScriptOutput.durationSeconds(reported: 187_000) == 187)
        #expect(SpotifyScriptOutput.durationSeconds(reported: -1) == 0)
        #expect(SpotifyScriptOutput.durationSeconds(reported: .nan) == 0)
    }
}

@Suite("Spotify scripts")
struct SpotifyScriptTests {
    @Test("Every script checks that Spotify runs before it talks to it")
    func guardFirst() {
        for script in [SpotifyScript.read, SpotifyScript.playPause, SpotifyScript.next, SpotifyScript.previous,
                       SpotifyScript.setShuffling(true), SpotifyScript.seek(to: 10)] {
            let first = script.split(separator: "\n").first.map(String.init) ?? ""
            #expect(first.hasPrefix("if application id \"com.spotify.client\" is not running then return"))
            #expect(script.contains("with timeout of \(SpotifyScript.timeoutSeconds) seconds"))
        }
        // The first read waits for the answer to the Automation prompt.
        #expect(SpotifyScript.readWaitingForPermission.contains("with timeout of \(SpotifyScript.promptTimeoutSeconds) seconds"))
        #expect(SpotifyScript.readWaitingForPermission.hasPrefix("if application id \"com.spotify.client\" is not running"))
    }

    @Test("Seek uses a full stop whatever the language; negative positions become 0")
    func seek() {
        #expect(SpotifyScript.seek(to: 83.25).contains("set player position to 83.250"))
        #expect(SpotifyScript.seek(to: -3).contains("set player position to 0.000"))
        #expect(SpotifyScript.seek(to: .infinity).contains("set player position to 0.000"))
    }

    @Test("Play track takes only a Spotify URI")
    func playTrack() {
        #expect(SpotifyScript.playTrack(uri: "spotify:track:0000000000000000000000")?.contains("play track \"spotify:track:0000000000000000000000\"") == true)
        #expect(SpotifyScript.playTrack(uri: "spotify:track:x\" & (do shell script \"true\") & \"") == nil)
        #expect(SpotifyScript.playTrack(uri: "https://example.com") == nil)
        #expect(SpotifyScript.playTrack(uri: "spotify:" + String(repeating: "a", count: 300)) == nil)
    }

    @Test("Script errors")
    func failures() {
        #expect(SpotifyScriptFailure.classify(code: -1743, message: "") == .notPermitted)
        #expect(SpotifyScriptFailure.classify(code: -1744, message: "") == .notPermitted)
        #expect(SpotifyScriptFailure.classify(code: -1712, message: "") == .noAnswer)
        #expect(SpotifyScriptFailure.classify(code: -600, message: "") == .notRunning)
        #expect(SpotifyScriptFailure.classify(code: -609, message: "") == .notRunning)
        #expect(SpotifyScriptFailure.classify(code: -2741, message: "syntax") == .other(code: -2741, message: "syntax"))
    }
}

@Suite("Spotify display")
struct SpotifyDisplayTests {
    let last = SpotifyLastTrack(track: exampleTrack, position: 42, savedAt: Date(timeIntervalSince1970: 0))

    @Test("Tile for each state")
    func tile() {
        let playing = SpotifySnapshot(playback: .playing, position: 10, track: exampleTrack)
        var paused = playing
        paused.playback = .paused
        let track = "Example Track · Example Artist"
        let name = "Example Track", artist = "Example Artist"
        let cases: [(SpotifyStatus, SpotifyTileText)] = [
            (.running(playing), .init(label: "Spotify", glyph: "❚❚", value: track, tone: .normal, playing: true, title: name, detail: artist)),
            (.running(paused), .init(label: "Spotify", glyph: "▶", value: track, tone: .faint, title: name, detail: artist)),
            (.running(SpotifySnapshot(playback: .stopped)), .init(label: "Spotify", glyph: "▶", value: "nothing playing", tone: .faint)),
            (.notRunning(last: last), .init(label: "Spotify · closed", glyph: "▶", value: track, tone: .faint, title: name, detail: artist)),
            (.notRunning(last: nil), .init(label: "Spotify · closed", glyph: "▶", value: "not running", tone: .faint)),
            (.starting(last: last), .init(label: "Spotify · starting", glyph: "▶", value: track, tone: .faint, title: name, detail: artist)),
            (.starting(last: nil), .init(label: "Spotify · starting", value: "starting…", tone: .faint)),
            (.waiting, .init(label: "Spotify", value: "waiting for Spotify…", tone: .faint)),
            (.permissionDenied, .init(label: "Spotify", value: "needs Automation", tone: .warn)),
            (.noAnswer, .init(label: "Spotify", value: "no answer", tone: .bad)),
            (.failed("x"), .init(label: "Spotify", value: "cannot read", tone: .bad)),
            (.notInstalled, .init(label: "Spotify", value: "not installed", tone: .faint)),
        ]
        for (status, expected) in cases { #expect(SpotifyDisplay.tile(status) == expected) }
    }

    @Test("Tile position bar")
    func tileProgress() {
        let read = Date(timeIntervalSince1970: 1000)
        var track = exampleTrack
        track.duration = 200
        let playing = SpotifySnapshot(playback: .playing, position: 50, track: track)
        #expect(SpotifyDisplay.tileProgress(.running(playing), readAt: read, now: read) == 0.25)
        // A playing track advances from the read, up to its end.
        #expect(SpotifyDisplay.tileProgress(.running(playing), readAt: read, now: read.addingTimeInterval(50)) == 0.5)
        #expect(SpotifyDisplay.tileProgress(.running(playing), readAt: read, now: read.addingTimeInterval(500)) == 1)
        var paused = playing
        paused.playback = .paused
        #expect(SpotifyDisplay.tileProgress(.running(paused), readAt: read, now: read.addingTimeInterval(50)) == 0.25)
        let closed = SpotifyLastTrack(track: track, position: 100, savedAt: read)
        #expect(SpotifyDisplay.tileProgress(.notRunning(last: closed), readAt: read, now: read) == 0.5)
        // No track, or a track without a length: no bar.
        #expect(SpotifyDisplay.tileProgress(.running(SpotifySnapshot(playback: .stopped)), readAt: read, now: read) == nil)
        var noLength = playing
        noLength.track?.duration = 0
        #expect(SpotifyDisplay.tileProgress(.running(noLength), readAt: read, now: read) == nil)
        #expect(SpotifyDisplay.tileProgress(.waiting, readAt: read, now: read) == nil)
    }

    @Test("Track line with a missing artist or name")
    func trackLine() {
        #expect(SpotifyDisplay.trackLine(SpotifyTrack(name: "Only Name", artist: "")) == "Only Name")
        #expect(SpotifyDisplay.trackLine(SpotifyTrack(name: "", artist: "Only Artist")) == "Only Artist")
    }

    @Test("Buttons: all while Spotify runs, only Play while it does not, none while FreeDesk may not control it")
    func controls() {
        let s = SpotifySnapshot(playback: .playing, shuffling: true, repeating: false, track: exampleTrack)
        #expect(SpotifyDisplay.controls(.running(s))
                == SpotifyControls(playGlyph: "❚❚", canPlay: true, canControl: true, shuffleOn: true, repeatOn: false))
        #expect(SpotifyDisplay.controls(.notRunning(last: last))
                == SpotifyControls(playGlyph: "▶", canPlay: true, canControl: false, shuffleOn: false, repeatOn: false))
        for status in [SpotifyStatus.permissionDenied, .waiting, .noAnswer, .notInstalled, .starting(last: last)] {
            let c = SpotifyDisplay.controls(status)
            #expect(!c.canPlay && !c.canControl)
        }
    }

    @Test("Panel shows the running track, or the last one while Spotify does not run")
    func shown() {
        let s = SpotifySnapshot(playback: .paused, position: 12, track: exampleTrack)
        #expect(SpotifyDisplay.shownTrack(.running(s))?.position == 12)
        #expect(SpotifyDisplay.shownTrack(.notRunning(last: last))?.track == exampleTrack)
        #expect(SpotifyDisplay.shownTrack(.notRunning(last: last))?.position == 42)
        #expect(SpotifyDisplay.shownTrack(.permissionDenied) == nil)
        #expect(SpotifyDisplay.panelMessage(.notRunning(last: last)) == nil)
        #expect(SpotifyDisplay.panelMessage(.permissionDenied)?.contains("Automation") == true)
    }

    @Test("Position advances only while playing and stops at the end")
    func position() {
        let at = Date(timeIntervalSince1970: 1000)
        let playing = SpotifySnapshot(playback: .playing, position: 200, track: exampleTrack)
        #expect(SpotifyDisplay.position(playing, readAt: at, now: at.addingTimeInterval(5)) == 205)
        #expect(SpotifyDisplay.position(playing, readAt: at, now: at.addingTimeInterval(60)) == 215)
        var paused = playing
        paused.playback = .paused
        #expect(SpotifyDisplay.position(paused, readAt: at, now: at.addingTimeInterval(5)) == 200)
        // A clock that went back does not move the position back.
        #expect(SpotifyDisplay.position(playing, readAt: at, now: at.addingTimeInterval(-5)) == 200)
    }

    @Test("Times and seek targets")
    func times() {
        #expect(SpotifyDisplay.time(0) == "0:00")
        #expect(SpotifyDisplay.time(83.9) == "1:23")
        #expect(SpotifyDisplay.time(3725) == "1:02:05")
        #expect(SpotifyDisplay.time(-4) == "0:00")
        #expect(SpotifyDisplay.seekTarget(fraction: 0.5, duration: 200) == 100)
        #expect(SpotifyDisplay.seekTarget(fraction: 1.3, duration: 200) == 200)
        #expect(SpotifyDisplay.seekTarget(fraction: -1, duration: 200) == 0)
        #expect(SpotifyDisplay.seekTarget(fraction: 0.5, duration: 0) == nil)
    }
}

@Suite("Spotify Play while not running")
struct SpotifyStartPlanTests {
    let t0 = Date(timeIntervalSince1970: 5000)
    let uri = "spotify:track:0000000000000000000000"

    @Test("Waits for Spotify, sends play, ends when it plays")
    func resumes() {
        var plan = SpotifyStartPlan(startedAt: t0, lastURI: uri)
        #expect(plan.next(after: nil, now: t0.addingTimeInterval(1)) == .waitAndRead)
        let paused = SpotifySnapshot(playback: .paused, track: exampleTrack)
        #expect(plan.next(after: paused, now: t0.addingTimeInterval(2)) == .sendPlay)
        #expect(plan.next(after: paused, now: t0.addingTimeInterval(3)) == .waitAndRead)
        #expect(plan.next(after: SpotifySnapshot(playback: .playing, track: exampleTrack), now: t0.addingTimeInterval(4)) == .done)
    }

    @Test("Spotify without a queued track plays the last track")
    func noTrack() {
        var plan = SpotifyStartPlan(startedAt: t0, lastURI: uri)
        #expect(plan.next(after: SpotifySnapshot(playback: .stopped), now: t0.addingTimeInterval(2)) == .sendPlayTrack(uri))
        #expect(plan.next(after: SpotifySnapshot(playback: .stopped), now: t0.addingTimeInterval(3)) == .waitAndRead)
    }

    @Test("Play leaves Spotify stopped: the last track is played once")
    func stoppedAfterPlay() {
        var plan = SpotifyStartPlan(startedAt: t0, lastURI: uri)
        let stoppedWithTrack = SpotifySnapshot(playback: .stopped, track: exampleTrack)
        #expect(plan.next(after: stoppedWithTrack, now: t0.addingTimeInterval(2)) == .sendPlay)
        #expect(plan.next(after: stoppedWithTrack, now: t0.addingTimeInterval(3)) == .sendPlayTrack(uri))
        #expect(plan.next(after: stoppedWithTrack, now: t0.addingTimeInterval(4)) == .waitAndRead)
    }

    @Test("Without a valid last URI only play is sent; it gives up after the limit")
    func givesUp() {
        var plan = SpotifyStartPlan(startedAt: t0, lastURI: "not a uri")
        #expect(plan.lastURI == nil)
        #expect(plan.next(after: SpotifySnapshot(playback: .stopped), now: t0.addingTimeInterval(2)) == .sendPlay)
        #expect(plan.next(after: SpotifySnapshot(playback: .stopped), now: t0.addingTimeInterval(3)) == .waitAndRead)
        #expect(plan.next(after: nil, now: t0.addingTimeInterval(SpotifyStartPlan.limit + 1)) == .gaveUp)
    }
}

@Suite("Spotify last track file")
struct SpotifyStoreTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-spotify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Save and load")
    func roundTrip() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SpotifyStore(url: dir.appendingPathComponent(SpotifyStore.fileName))
        #expect(store.load() == nil)
        let last = SpotifyLastTrack(track: exampleTrack, position: 42.5, savedAt: Date(timeIntervalSince1970: 1_764_820_800))
        try store.save(last)
        #expect(store.load() == last)
        let text = try String(contentsOf: store.url, encoding: .utf8)
        #expect(text.contains("\"format\" : \"freedesk.spotify/1\""))
    }

    @Test("Damaged, foreign or out-of-range files")
    func damaged() {
        #expect(SpotifyStore.decode(Data("{ broken".utf8)) == nil)
        #expect(SpotifyStore.decode(Data(#"{"format":"freedesk.spotify/2","savedAt":"2026-12-04T03:40:00.000Z","position":1,"track":{"name":"A","artist":"B","album":"","duration":10}}"#.utf8)) == nil)
        #expect(SpotifyStore.decode(Data(#"{"format":"freedesk.spotify/1","savedAt":"2026-12-04T03:40:00.000Z","position":1,"track":{"name":"","artist":"","album":"","duration":10}}"#.utf8)) == nil)
        let clamped = SpotifyStore.decode(Data(#"{"format":"freedesk.spotify/1","savedAt":"2026-12-04T03:40:00.000Z","position":99,"track":{"name":"A","artist":"B","album":"","duration":10,"uri":"spotify:x\" & y"}}"#.utf8))
        #expect(clamped?.position == 10)
        #expect(clamped?.track.uri == nil)
    }
}

@Suite("Spotify tile clicks")
struct SpotifyTileClickTests {
    let interval = 0.5

    @Test("Second click of a double click on an open panel brings Spotify forward without a second close")
    func doubleOnOpenPanel() {
        var m = TileClickMachine()
        _ = m.click(tile: "1/app:com.spotify.client", hasApp: true, at: 1, doubleClickInterval: interval)
        // Seconds later: a double click. Its first click closes the open panel,
        // its second brings Spotify forward.
        #expect(m.click(tile: "1/app:com.spotify.client", hasApp: true, at: 5, doubleClickInterval: interval)
                == [.closePanel(tile: "1/app:com.spotify.client")])
        #expect(m.click(tile: "1/app:com.spotify.client", hasApp: true, at: 5.2, doubleClickInterval: interval)
                == [.activateApp(tile: "1/app:com.spotify.client")])
        #expect(m.openTile == nil)
    }

    @Test("The Spotify tiles of two Docks are two tiles")
    func twoDisplays() {
        var m = TileClickMachine()
        _ = m.click(tile: "1/app:com.spotify.client", hasApp: true, at: 1, doubleClickInterval: interval)
        #expect(m.click(tile: "2/app:com.spotify.client", hasApp: true, at: 1.1, doubleClickInterval: interval)
                == [.closePanel(tile: "1/app:com.spotify.client"), .openPanel(tile: "2/app:com.spotify.client")])
    }

    @Test("A click time earlier than the last one is not a double click")
    func clockBack() {
        var m = TileClickMachine()
        _ = m.click(tile: "app:com.spotify.client", hasApp: true, at: 10, doubleClickInterval: interval)
        #expect(m.click(tile: "app:com.spotify.client", hasApp: true, at: 9.9, doubleClickInterval: interval)
                == [.closePanel(tile: "app:com.spotify.client")])
    }
}

@Suite("Spotify panel reads (review fixes)")
struct SpotifyPanelPollTests {
    let t0 = Date(timeIntervalSince1970: 9000)
    let playing = SpotifyStatus.running(SpotifySnapshot(playback: .playing, track: exampleTrack))

    @Test("A read that timed out is retried with backoff and the panel recovers without a notification")
    func timeoutThenRecovery() {
        var poll = SpotifyPanelPoll()
        poll.start(at: t0)
        #expect(poll.isDue(at: t0))
        poll.readStarted()
        #expect(!poll.isDue(at: t0.addingTimeInterval(5)))   // nothing due while the read waits
        poll.recorded(.noAnswer, at: t0.addingTimeInterval(3))
        #expect(!poll.isDue(at: t0.addingTimeInterval(4)))
        #expect(poll.isDue(at: t0.addingTimeInterval(5)))    // 2 s after the failure
        poll.readStarted()
        poll.recorded(.failed("error -1"), at: t0.addingTimeInterval(5))
        #expect(poll.nextReadAt == t0.addingTimeInterval(9)) // 4 s
        poll.readStarted()
        poll.recorded(playing, at: t0.addingTimeInterval(9)) // Spotify answers again
        #expect(poll.failures == 0)
        #expect(poll.nextReadAt == t0.addingTimeInterval(10))
    }

    @Test("Backoff stops at 16 seconds")
    func backoffCap() {
        var poll = SpotifyPanelPoll()
        var delays: [TimeInterval] = []
        for i in 0..<7 {
            let now = t0.addingTimeInterval(Double(i) * 100)
            poll.recorded(.noAnswer, at: now)
            delays.append(poll.nextReadAt!.timeIntervalSince(now))
        }
        #expect(delays == [2, 4, 8, 16, 16, 16, 16])
    }

    @Test("Denied is checked again every 3 seconds; nothing is read while Spotify does not run")
    func deniedAndClosed() {
        var poll = SpotifyPanelPoll()
        poll.recorded(.permissionDenied, at: t0)
        #expect(poll.nextReadAt == t0.addingTimeInterval(3))
        poll.recorded(.waiting, at: t0)
        #expect(poll.nextReadAt == t0.addingTimeInterval(2))
        poll.recorded(.notRunning(last: nil), at: t0)
        #expect(poll.nextReadAt == nil)
        #expect(!poll.isDue(at: t0.addingTimeInterval(3600)))
    }
}

@Suite("Spotify Play deadline (review fixes)")
struct SpotifyStartDeadlineTests {
    @Test("The deadline ends the plan while a read is still in flight")
    func deadline() {
        let t0 = Date(timeIntervalSince1970: 5000)
        let plan = SpotifyStartPlan(startedAt: t0, lastURI: nil)
        #expect(plan.deadline == t0.addingTimeInterval(SpotifyStartPlan.limit))
        // The first read can wait for the Automation prompt far longer.
        #expect(Double(SpotifyScript.promptTimeoutSeconds) > SpotifyStartPlan.limit)
        #expect(!plan.isExpired(at: t0.addingTimeInterval(SpotifyStartPlan.limit - 0.1)))
        #expect(plan.isExpired(at: t0.addingTimeInterval(SpotifyStartPlan.limit + 0.1)))
        var late = plan
        #expect(late.next(after: SpotifySnapshot(playback: .paused, track: exampleTrack),
                          now: t0.addingTimeInterval(SpotifyStartPlan.limit + 100)) == .gaveUp)
    }
}

@Suite("Spotify cover retries (review fixes)")
struct SpotifyArtworkRetryTests {
    let t0 = Date(timeIntervalSince1970: 7000)
    let url = "https://example.com/cover.jpg"

    @Test("A failed cover waits 5 s, then 10 s, then 20 s; a success clears it")
    func backoff() {
        var r = RequestRetry.spotifyArtwork()
        #expect(r.mayLoad(url, at: t0))
        r.failed(url, at: t0)
        #expect(!r.mayLoad(url, at: t0.addingTimeInterval(1)))   // the next panel read does not retry
        #expect(r.mayLoad(url, at: t0.addingTimeInterval(5)))
        r.failed(url, at: t0.addingTimeInterval(5))
        #expect(r.retryAt(url) == t0.addingTimeInterval(15))
        r.failed(url, at: t0.addingTimeInterval(15))
        #expect(r.retryAt(url) == t0.addingTimeInterval(35))
        r.succeeded(url)
        #expect(r.mayLoad(url, at: t0.addingTimeInterval(16)))
        #expect(r.mayLoad("https://example.com/other.jpg", at: t0))
    }

    @Test("The wait stops at 10 minutes and at most 32 URLs are kept")
    func limits() {
        var r = RequestRetry.spotifyArtwork()
        for i in 0..<30 { r.failed(url, at: t0.addingTimeInterval(Double(i))) }
        #expect(r.retryAt(url) == t0.addingTimeInterval(29 + r.maxDelay))
        for i in 0..<40 { r.failed("https://example.com/\(i).jpg", at: t0.addingTimeInterval(100 + Double(i))) }
        #expect(r.retryAt(url) == nil)                              // the oldest failure was dropped
        #expect(r.retryAt("https://example.com/39.jpg") != nil)
    }
}

@Suite("Spotify tile clicks use event times (review fixes)")
struct SpotifyEventTimeTests {
    @Test("Two clicks pressed 0.7 s apart are not a double click, even when handled back to back")
    func eventTimes() {
        var m = TileClickMachine()
        // The times are the mouse events' timestamps; the main thread may
        // handle both events at the same moment.
        _ = m.click(tile: "app:com.spotify.client", hasApp: true, at: 100.0, doubleClickInterval: 0.5)
        #expect(m.click(tile: "app:com.spotify.client", hasApp: true, at: 100.7, doubleClickInterval: 0.5)
                == [.closePanel(tile: "app:com.spotify.client")])
    }

    @Test("Two clicks pressed 0.3 s apart are a double click, even when the second is handled late")
    func lateHandling() {
        var m = TileClickMachine()
        _ = m.click(tile: "app:com.spotify.client", hasApp: true, at: 100.0, doubleClickInterval: 0.5)
        #expect(m.click(tile: "app:com.spotify.client", hasApp: true, at: 100.3, doubleClickInterval: 0.5)
                == [.closePanel(tile: "app:com.spotify.client"), .activateApp(tile: "app:com.spotify.client")])
    }
}
