import Foundation
import FreeDeskCore

/// The timed lyrics of the track that Spotify plays, for the panel's lyrics
/// area and the tile switch (`widgets.spotify.showLyrics`).
///
/// For a new track it reads the disk cache (`LyricsCache`), and on a miss
/// sends one request to LRCLIB (`LRCLIB.lookup`) and caches the answer. The
/// cache read, the request and the cache write run in a background task, not
/// on the main thread. While lyrics are not wanted (the panel is closed and
/// the tile switch is off), or no track plays, nothing is read or requested
/// and a running request is cancelled. A lookup that
/// failed (no connection, a timeout, a server error) is tried again after
/// `RequestRetry.lyrics` (30 seconds, doubling up to 10 minutes).
///
/// With `FREEDESK_MOCK=1` no request is sent: `FREEDESK_MOCK_LYRICS=
/// <timed|none|failed|loading>` picks the state, and `timed` gives invented
/// lines.
@MainActor
final class SpotifyLyricsSource {
    private(set) var state: LyricsState = .off
    /// Called on the main thread when `state` changes.
    var onChange: (() -> Void)?

    private let cache: LyricsCache
    private let session: URLSession
    private let userAgent: String
    private let mock: String?

    private var key: LyricsTrackKey?
    private var task: Task<Void, Never>?
    /// Changes with each lookup; the result of an earlier lookup is dropped.
    private var generation = 0
    private var retry = RequestRetry.lyrics()
    private var retryWork: DispatchWorkItem?

    init(mock: String?) {
        cache = LyricsCache(directory: FreeDeskPaths.standard.supportDirectory.appendingPathComponent(LyricsCache.folderName))
        session = LRCLIB.makeSession()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        userAgent = LRCLIB.userAgent(version: version)
        self.mock = mock
    }

    /// Whether lyrics are wanted (panel open or tile switch on) and the track
    /// shown now (`nil`: nothing plays). Called after every Spotify read; a lookup starts only for a
    /// track that differs from the last one, or for a failed one whose wait
    /// ended.
    func update(enabled: Bool, track: SpotifyTrack?) {
        guard enabled, let track, let k = LyricsTrackKey(track) else {
            stop()
            return
        }
        if k == key {
            if case .failed = state, retry.mayLoad(k.cacheName, at: Date()) { lookUp(k) }
            return
        }
        key = k
        lookUp(k)
    }

    private func stop() {
        cancel()
        key = nil
        set(.off)
    }

    private func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        retryWork?.cancel()
        retryWork = nil
    }

    private func lookUp(_ k: LyricsTrackKey) {
        cancel()
        set(.loading)
        if let mock {
            set(Self.mockState(mock, key: k))
            return
        }
        let generation = self.generation
        let cache = self.cache
        let session = self.session
        let userAgent = self.userAgent
        task = Task.detached(priority: .utility) { [weak self] in
            let result: Result<LyricsAnswer, LyricsLookupError>
            var fromCache = false
            if let cached = cache.load(k) {
                result = .success(cached)
                fromCache = true
            } else {
                result = await LRCLIB.lookup(k, userAgent: userAgent) { request in
                    try await session.data(for: request)
                }
                if Task.isCancelled { return }
                if case .success(let answer) = result {
                    do { try cache.save(answer, for: k) } catch {
                        let message = error.localizedDescription
                        await MainActor.run { freedeskLog("spotify: lyrics cache not written: \(message)") }
                    }
                }
            }
            let cached = fromCache
            await MainActor.run { [weak self] in
                self?.finish(result, key: k, generation: generation, fromCache: cached)
            }
        }
    }

    private func finish(_ result: Result<LyricsAnswer, LyricsLookupError>, key k: LyricsTrackKey,
                        generation: Int, fromCache: Bool) {
        guard generation == self.generation, k == key else { return }
        task = nil
        switch result {
        case .success(.timed(let text)):
            retry.succeeded(k.cacheName)
            if let lyrics = LRCParser.parse(text) { set(.timed(lyrics)) } else { set(.none) }
            if !fromCache { freedeskLog("spotify: timed lyrics found on LRCLIB (\(lyricsCount) lines)") }
        case .success(.none):
            retry.succeeded(k.cacheName)
            set(.none)
            if !fromCache { freedeskLog("spotify: LRCLIB has no timed lyrics for the track") }
        case .failure(let error):
            let now = Date()
            retry.failed(k.cacheName, at: now)
            let retryAt = retry.retryAt(k.cacheName)
            set(.failed(error, retryAt: retryAt))
            freedeskLog("spotify: lyrics lookup failed: \(error)")
            if let retryAt { scheduleRetry(at: retryAt, key: k) }
        }
    }

    private var lyricsCount: Int { state.lyrics?.lines.count ?? 0 }

    /// Tries a failed lookup again at `date` while the same track is shown.
    private func scheduleRetry(at date: Date, key k: LyricsTrackKey) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.key == k, case .failed = self.state else { return }
                self.lookUp(k)
            }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, date.timeIntervalSinceNow) + 0.05, execute: work)
    }

    private func set(_ new: LyricsState) {
        guard new != state else { return }
        state = new
        onChange?()
    }

    // MARK: Mock

    private static func mockState(_ mock: String, key: LyricsTrackKey) -> LyricsState {
        switch mock {
        case "none": return .none
        case "failed": return .failed(.network("mock"), retryAt: Date().addingTimeInterval(30))
        case "loading": return .loading
        default:
            // Invented lines, one every 4 seconds across the track.
            let words = ["Example line one of the song", "A second line, sung a bit later", "",
                         "The third line comes after a pause", "And a fourth line to close the verse",
                         "Chorus line with a longer text than the tile can show", "Last example line"]
            let lines = stride(from: 0, to: max(8, key.duration), by: 4).enumerated().map { i, t in
                LyricLine(time: Double(t), text: words[i % words.count])
            }
            return SyncedLyrics(lines: lines).map { .timed($0) } ?? .none
        }
    }
}
