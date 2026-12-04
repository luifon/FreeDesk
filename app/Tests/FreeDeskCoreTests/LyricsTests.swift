import Foundation
import Testing
@testable import FreeDeskCore

/// Spotify lyrics mode: the LRC parser, the line at a position, the tile's
/// two lines, the LRCLIB request and answers, the disk cache and its
/// limits, the panel note, and the `widgets.spotify.showLyrics` key. Every
/// lyric line here is invented.

private let exampleLRC = """
[ti:Example Track]
[ar:Example Artist]
[length:03:35]
[00:01.00]First invented line
[00:04.50]Second invented line
[00:09.25]
[00:12.00]Fourth invented line
"""

@Suite("LRC parser")
struct LRCParserTests {
    @Test("Time tags, ID tags and an empty line")
    func basic() throws {
        let l = try #require(LRCParser.parse(exampleLRC))
        #expect(l.lines == [
            LyricLine(time: 1, text: "First invented line"),
            LyricLine(time: 4.5, text: "Second invented line"),
            LyricLine(time: 9.25, text: ""),
            LyricLine(time: 12, text: "Fourth invented line"),
        ])
    }

    @Test("Time tag forms: [mm:ss], one to three fraction digits, [mm:ss:xx], long minutes")
    func timestampForms() throws {
        let text = """
        [00:02]a
        [00:03.5]b
        [00:04.25]c
        [00:05.125]d
        [00:06:50]e
        [100:00.00]f
        """
        let l = try #require(LRCParser.parse(text))
        #expect(l.lines.map(\.time) == [2, 3.5, 4.25, 5.125, 6.5, 6000])
        #expect(l.lines.map(\.text) == ["a", "b", "c", "d", "e", "f"])
    }

    @Test("Several time tags on one line repeat the text at each time, sorted")
    func multipleTimestamps() throws {
        let l = try #require(LRCParser.parse("[00:10.00][00:30.00]Chorus line\n[00:20.00]Verse line"))
        #expect(l.lines == [
            LyricLine(time: 10, text: "Chorus line"),
            LyricLine(time: 20, text: "Verse line"),
            LyricLine(time: 30, text: "Chorus line"),
        ])
    }

    @Test("A positive offset shows lines earlier, a negative one later; no time goes below 0")
    func offsets() throws {
        let earlier = try #require(LRCParser.parse("[offset:+500]\n[00:00.20]a\n[00:02.00]b"))
        #expect(earlier.lines.map(\.time) == [0, 1.5])
        let later = try #require(LRCParser.parse("[00:02.00]b\n[offset:-250]"))
        #expect(later.lines.map(\.time) == [2.25])
        let plain = try #require(LRCParser.parse("[offset:300]\n[00:02.00]b"))
        #expect(abs(plain.lines[0].time - 1.7) < 0.0001)
    }

    @Test("Word time tags are removed; spaces, CR LF and a byte-order mark are handled")
    func enhancedAndWhitespace() throws {
        let l = try #require(LRCParser.parse("\u{FEFF}[00:01.00] <00:01.00>Word <00:01.50>by  <00:02.00>word \r\n[00:03.00]Text with <angle> brackets\r\n"))
        #expect(l.lines.map(\.text) == ["Word by word", "Text with <angle> brackets"])
    }

    @Test("Lines without a time tag, plain lyrics and malformed tags give no timed lyrics")
    func notSynced() {
        #expect(LRCParser.parse("") == nil)
        #expect(LRCParser.parse("Only plain text\nAnother plain line") == nil)
        #expect(LRCParser.parse("[ar:Example Artist]\n[ti:Example Track]") == nil)
        #expect(LRCParser.parse("[00:61.00]bad seconds\n[aa:bb]x\n[00:01.0000]too many digits") == nil)
    }

    @Test("A text that starts with a bracket after the time tag is kept")
    func bracketText() throws {
        let l = try #require(LRCParser.parse("[00:01.00][Intro] spoken part"))
        #expect(l.lines.map(\.text) == ["[Intro] spoken part"])
    }

    @Test("Text over the length limit is not read")
    func tooLong() {
        let long = String(repeating: "[00:01.00]x\n", count: LRCParser.maxLength / 12 + 10)
        #expect(LRCParser.parse(long) == nil)
    }
}

@Suite("Timed lyrics position")
struct SyncedLyricsPositionTests {
    let lyrics = LRCParser.parse(exampleLRC)!

    @Test("The current line is the last one at or before the position")
    func currentIndex() {
        #expect(lyrics.currentIndex(at: 0) == nil)
        #expect(lyrics.currentIndex(at: 0.999) == nil)
        #expect(lyrics.currentIndex(at: 1) == 0)
        #expect(lyrics.currentIndex(at: 4.49) == 0)
        #expect(lyrics.currentIndex(at: 4.5) == 1)
        #expect(lyrics.currentIndex(at: 11) == 2)
        #expect(lyrics.currentIndex(at: 500) == 3)
        #expect(lyrics.currentIndex(at: .nan) == nil)
    }

    @Test("The next change is the next line's time; none after the last line")
    func nextChange() {
        #expect(lyrics.nextChange(after: 0) == 1)
        #expect(lyrics.nextChange(after: 1) == 4.5)
        #expect(lyrics.nextChange(after: 10) == 12)
        #expect(lyrics.nextChange(after: 12) == nil)
    }

    @Test("Lines with the same time change together")
    func sameTime() throws {
        let l = try #require(LRCParser.parse("[00:01.00]a\n[00:05.00]b\n[00:05.00]c\n[00:08.00]d"))
        #expect(l.currentIndex(at: 5) == 2)
        #expect(l.nextChange(after: 1) == 5)
        #expect(l.nextChange(after: 5) == 8)
    }

    @Test("A seek backwards or forwards gives the line of the new position")
    func seek() {
        #expect(lyrics.currentIndex(at: 13) == 3)
        #expect(lyrics.currentIndex(at: 2) == 0)
        #expect(lyrics.nextChange(after: 2) == 4.5)
    }

    @Test("The tile shows the current and the next line; a pause mark before the first line and for empty lines")
    func tileLines() {
        #expect(LyricsDisplay.tileLines(lyrics, at: 0) == ("♪", "First invented line"))
        #expect(LyricsDisplay.tileLines(lyrics, at: 2) == ("First invented line", "Second invented line"))
        #expect(LyricsDisplay.tileLines(lyrics, at: 5) == ("Second invented line", "♪"))
        #expect(LyricsDisplay.tileLines(lyrics, at: 10) == ("♪", "Fourth invented line"))
        #expect(LyricsDisplay.tileLines(lyrics, at: 20) == ("Fourth invented line", nil))
    }

    @Test("The interpolated Spotify position selects the line between reads")
    func interpolation() {
        let readAt = Date(timeIntervalSince1970: 1000)
        let track = SpotifyTrack(name: "Example Track", artist: "Example Artist", duration: 215)
        let playing = SpotifySnapshot(playback: .playing, position: 3, track: track)
        let p = SpotifyDisplay.position(playing, readAt: readAt, now: readAt.addingTimeInterval(2))
        #expect(lyrics.currentIndex(at: p) == 1)
        // Paused: the position does not advance.
        let paused = SpotifySnapshot(playback: .paused, position: 3, track: track)
        let q = SpotifyDisplay.position(paused, readAt: readAt, now: readAt.addingTimeInterval(20))
        #expect(lyrics.currentIndex(at: q) == 0)
    }
}

@Suite("LRCLIB")
struct LRCLIBTests {
    let key = LyricsTrackKey(name: "Example Track", artist: "Example Artist", album: "Example Album", duration: 215)

    @Test("The key needs a name, an artist and a length; the length is rounded")
    func trackKey() {
        #expect(LyricsTrackKey(SpotifyTrack(name: "A", artist: "B", album: " C ", duration: 214.6)) ==
            LyricsTrackKey(name: "A", artist: "B", album: "C", duration: 215))
        #expect(LyricsTrackKey(SpotifyTrack(name: "", artist: "B", duration: 100)) == nil)
        #expect(LyricsTrackKey(SpotifyTrack(name: "A", artist: " ", duration: 100)) == nil)
        #expect(LyricsTrackKey(SpotifyTrack(name: "A", artist: "B", duration: 0)) == nil)
        #expect(key.cacheName.count == 64)
        #expect(key.cacheName != LyricsTrackKey(name: "Example Track", artist: "Example Artist", album: "Example Album",
                                                duration: 216).cacheName)
    }

    @Test("The request: /api/get with the four fields, encoded, and a User-Agent naming FreeDesk and its repository")
    func request() throws {
        let k = LyricsTrackKey(name: "Track & Name+1", artist: "Ärtist", album: "", duration: 99)
        let r = LRCLIB.request(for: k, userAgent: LRCLIB.userAgent(version: "1.2"))
        let url = try #require(r.url)
        #expect(url.host == "lrclib.net")
        #expect(url.path == "/api/get")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "track_name" }?.value == "Track & Name+1")
        #expect(items.first { $0.name == "artist_name" }?.value == "Ärtist")
        #expect(items.first { $0.name == "album_name" }?.value == "")
        #expect(items.first { $0.name == "duration" }?.value == "99")
        #expect(url.absoluteString.contains("Name%2B1"))
        #expect(r.value(forHTTPHeaderField: "User-Agent") == "FreeDesk/1.2 (https://github.com/luifon/FreeDesk)")
        #expect(r.httpMethod == "GET")
        #expect(r.timeoutInterval == LRCLIB.requestTimeout)
        #expect(r.httpShouldHandleCookies == false)
    }

    @Test("Answers: timed lyrics, plain only, instrumental, 404, server error, unreadable")
    func answers() {
        func json(_ o: [String: Any?]) -> Data { try! JSONSerialization.data(withJSONObject: o.mapValues { $0 ?? NSNull() }) }
        #expect(LRCLIB.interpret(status: 200, data: json(["syncedLyrics": "[00:01.00]Invented", "instrumental": false])) ==
            .success(.timed("[00:01.00]Invented")))
        #expect(LRCLIB.interpret(status: 200, data: json(["syncedLyrics": nil, "plainLyrics": "Invented"])) == .success(.none))
        #expect(LRCLIB.interpret(status: 200, data: json(["syncedLyrics": "no tags here"])) == .success(.none))
        #expect(LRCLIB.interpret(status: 200, data: json(["instrumental": true, "syncedLyrics": "[00:01.00]x"])) == .success(.none))
        #expect(LRCLIB.interpret(status: 404, data: Data("{}".utf8)) == .success(.none))
        #expect(LRCLIB.interpret(status: 500, data: Data()) == .failure(.http(500)))
        #expect(LRCLIB.interpret(status: 429, data: Data()) == .failure(.http(429)))
        #expect(LRCLIB.interpret(status: 200, data: Data("<html>".utf8)) == .failure(.badResponse))
    }

    @Test("A lookup through the transport: answer, transport error, non-HTTP response")
    func lookup() async {
        let ok = await LRCLIB.lookup(key, userAgent: "UA") { request in
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "UA")
            let body = Data(#"{"syncedLyrics":"[00:02.00]Invented line"}"#.utf8)
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(ok == .success(.timed("[00:02.00]Invented line")))
        let offline = await LRCLIB.lookup(key, userAgent: "UA") { _ in throw URLError(.notConnectedToInternet) }
        guard case .failure(.network) = offline else { Issue.record("expected a network failure"); return }
        let odd = await LRCLIB.lookup(key, userAgent: "UA") { r in (Data(), URLResponse(url: r.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)) }
        #expect(odd == .failure(.badResponse))
    }
}

@Suite("Lyrics cache")
struct LyricsCacheTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-lyrics-tests-\(UUID().uuidString)")
    }

    private func key(_ i: Int) -> LyricsTrackKey {
        LyricsTrackKey(name: "Track \(i)", artist: "Example Artist", album: "Example Album", duration: 200 + i)
    }

    @Test("Timed lyrics and a 'none' answer are saved and read back")
    func roundTrip() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = LyricsCache(directory: dir)
        #expect(cache.load(key(1)) == nil)
        try cache.save(.timed("[00:01.00]Invented"), for: key(1))
        try cache.save(.none, for: key(2))
        #expect(cache.load(key(1)) == .timed("[00:01.00]Invented"))
        #expect(cache.load(key(2)) == LyricsAnswer.none)
        #expect(cache.load(key(3)) == nil)
    }

    @Test("A 'none' answer expires after 7 days; timed lyrics do not")
    func expiry() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = LyricsCache(directory: dir)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try cache.save(.none, for: key(1), now: t0)
        try cache.save(.timed("[00:01.00]Invented"), for: key(2), now: t0)
        #expect(cache.load(key(1), now: t0.addingTimeInterval(6 * 24 * 3600)) == LyricsAnswer.none)
        #expect(cache.load(key(1), now: t0.addingTimeInterval(LyricsCache.noneLifetime + 1)) == nil)
        #expect(cache.load(key(2), now: t0.addingTimeInterval(400 * 24 * 3600)) == .timed("[00:01.00]Invented"))
    }

    @Test("A damaged file or a file of another track counts as missing")
    func damaged() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = LyricsCache(directory: dir)
        try cache.save(.timed("[00:01.00]Invented"), for: key(1))
        let file = dir.appendingPathComponent(key(1).cacheName + ".json")
        try Data("not json".utf8).write(to: file)
        #expect(cache.load(key(1)) == nil)
        // A file whose track fields differ from the key's.
        try cache.save(.timed("[00:01.00]Invented"), for: key(2))
        try FileManager.default.copyItem(at: dir.appendingPathComponent(key(2).cacheName + ".json"),
                                         to: dir.appendingPathComponent(key(3).cacheName + ".json"))
        #expect(cache.load(key(3)) == nil)
    }

    @Test("The folder keeps at most its file limit; the least recently used files go first")
    func boundedByCount() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = LyricsCache(directory: dir, maxFiles: 10, maxBytes: 10 * 1024 * 1024)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<10 { try cache.save(.timed("[00:01.00]Invented \(i)"), for: key(i), now: t0.addingTimeInterval(Double(i))) }
        // Reading track 0 makes it the most recently used.
        #expect(cache.load(key(0), now: t0.addingTimeInterval(100)) != nil)
        try cache.save(.timed("[00:01.00]Invented 10"), for: key(10), now: t0.addingTimeInterval(101))
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        #expect(files.count == 9)
        #expect(cache.load(key(0), now: t0.addingTimeInterval(102)) != nil)
        #expect(cache.load(key(10), now: t0.addingTimeInterval(102)) != nil)
        #expect(cache.load(key(1), now: t0.addingTimeInterval(102)) == nil)
        #expect(cache.load(key(2), now: t0.addingTimeInterval(102)) == nil)
    }

    @Test("The folder keeps at most its byte limit")
    func boundedBySize() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = LyricsCache(directory: dir, maxFiles: 1000, maxBytes: 20_000)
        let big = (0..<100).map { String(format: "[00:%02d.00]Invented line number %d", $0 % 60, $0) }.joined(separator: "\n")
        for i in 0..<20 { try cache.save(.timed(big), for: key(i)) }
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
        let total = urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        #expect(total <= 20_000)
        #expect(cache.load(key(19)) != nil)
    }
}

@Suite("Lyrics state and retries")
struct LyricsStateTests {
    let t0 = Date(timeIntervalSince1970: 9000)

    @Test("The panel note for each state")
    func notes() {
        #expect(LyricsState.off.panelNote(now: t0) == nil)
        #expect(LyricsState.timed(LRCParser.parse(exampleLRC)!).panelNote(now: t0) == nil)
        #expect(LyricsState.none.panelNote(now: t0) == "No timed lyrics for this song")
        #expect(LyricsState.loading.panelNote(now: t0) == "Looking up timed lyrics…")
        #expect(LyricsState.failed(.network("x"), retryAt: t0.addingTimeInterval(30)).panelNote(now: t0) ==
            "Lyrics lookup failed: no connection to LRCLIB · retry in 30 s")
        #expect(LyricsState.failed(.http(503), retryAt: t0.addingTimeInterval(120)).panelNote(now: t0) ==
            "Lyrics lookup failed: LRCLIB answered 503 · retry in 2 min")
    }

    @Test("A failed lookup waits 30 s, then 60 s, up to 10 minutes")
    func retry() {
        var r = RequestRetry.lyrics()
        let k = "track"
        r.failed(k, at: t0)
        #expect(!r.mayLoad(k, at: t0.addingTimeInterval(29)))
        #expect(r.mayLoad(k, at: t0.addingTimeInterval(30)))
        r.failed(k, at: t0.addingTimeInterval(30))
        #expect(r.retryAt(k) == t0.addingTimeInterval(90))
        for i in 0..<10 { r.failed(k, at: t0.addingTimeInterval(Double(100 + i))) }
        #expect(r.retryAt(k) == t0.addingTimeInterval(109 + 600))
    }
}

@Suite("Lyrics mode setting")
struct LyricsSettingTests {
    @Test("widgets.spotify.showLyrics is off by default, is read and written")
    func config() throws {
        #expect(FreeDeskConfig.defaults.widgets.spotify.showLyrics == false)
        var c = FreeDeskConfig.defaults
        c.widgets.spotify.showLyrics = true
        let text = JSONPrinter.print(c.json())
        #expect(text.contains("\"showLyrics\": true"))
        let back = try #require(load(text).document)
        #expect(back.widgets.spotify.showLyrics == true)
        let example = try #require(load(try exampleText()).document)
        #expect(example.widgets.spotify.showLyrics == false)
    }

    @Test("A wrong type is an issue and keeps the default")
    func wrongType() throws {
        let found = try issues { v in
            guard case .object(var root) = v, case .object(var w)? = root["widgets"] else { return }
            w["spotify"] = .object(JSONObject([("showLyrics", .string("yes"))]))
            root["widgets"] = .object(w)
            v = .object(root)
        }
        #expect(found.contains { "\($0.path)".contains("showLyrics") })
    }
}
