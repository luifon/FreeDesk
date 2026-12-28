import AppKit
import Combine
import FreeDeskCore

/// The Spotify widget (W5): a 132-point Dock tile with the track and a
/// 340 × 210-point panel with the cover, the track, the position bar and the
/// buttons shuffle, previous, play / pause, next and repeat, as in the
/// approved mock.
///
/// Spotify is controlled through its AppleScript dictionary
/// (`SpotifyScript`), which needs the Automation permission (FreeDesk ›
/// Spotify). The first read, when the tile is first shown while Spotify
/// runs, makes macOS show its prompt. Scripts run on a background queue
/// (`SpotifyScriptRunner`), so a Spotify that does not answer cannot block
/// the Dock.
///
/// The state is read again:
/// - on Spotify's distributed notification
///   `com.spotify.client.PlaybackStateChanged` (track, play, pause);
/// - when Spotify starts or quits;
/// - every second while the panel is open (position, shuffle, repeat);
/// - after each button.
/// Nothing is read while no Dock shows the tile.
///
/// The last track is saved in `spotify.json` (`SpotifyStore`), so while
/// Spotify does not run the tile shows that track, and Play starts Spotify
/// and plays (`SpotifyStartPlan`).
///
/// The tile usually replaces Spotify's Dock icon (`dock.appWidgets`): a
/// click opens the panel, a double click brings Spotify forward or starts
/// it, hover shows its window previews and a right click its app menu (the
/// Dock and the widget host do this for every app tile).
///
/// Lyrics (`SpotifyLyricsSource`): the open panel always shows a lyrics area
/// when the track has timed lyrics. The switch "Lyrics on the Dock tile"
/// (`widgets.spotify.showLyrics`) controls only the closed tile: on, it shows
/// the line sung now and the next line in place of the track. Lyrics are
/// looked up while the panel is open or the switch is on. The line follows the position interpolated from the last
/// read (`SpotifyDisplay.position`): a one-shot timer fires at each line
/// change, and while the tile shows lyrics and Spotify plays, Spotify is read
/// every `SpotifyLyricsPoll.interval` seconds so a seek in Spotify moves the
/// lyrics. The switch is in the panel, in the tile's right-click menu and in
/// Settings › Widgets; it writes `config.json`.
///
/// With `FREEDESK_MOCK=1` no Apple event is sent: the widget shows a
/// synthetic track, and `FREEDESK_MOCK_SPOTIFY=<playing|paused|stopped|
/// closed|starting|waiting|denied|noanswer|notinstalled>` picks the state
/// (default `playing`). The buttons change the synthetic state.
@MainActor
final class SpotifyWidget: BuiltInWidgetProvider, UsageAwareWidget, HostAwareWidget, TileMenuWidget {
    let id = BuiltInWidget.spotify.rawValue
    static let tileWidth: CGFloat = 132
    static let panelSize = NSSize(width: 340, height: 210)
    /// How often the start of Spotify after Play is checked.
    static let startPollInterval: TimeInterval = 0.7

    private(set) var status: SpotifyStatus = .notRunning(last: nil)
    /// When `status` was read (for the position of a playing track).
    private(set) var readAt = Date()

    private let runner = SpotifyScriptRunner()
    private var store: SpotifyStore?
    private var last: SpotifyLastTrack?
    private var mock: SpotifyMock?

    private var inUse = false
    /// The Automation permission, learned from the scripts' results: the
    /// first Apple event makes macOS show its prompt, and error -1743 means
    /// the user did not allow it. (`AEDeterminePermissionToAutomateTarget`
    /// with its prompt option blocked without showing a prompt on macOS 27
    /// while Spotify ran, checked live on 2026-12-04.)
    private enum PermissionState { case unknown, granted, denied }
    private var permission: PermissionState = .unknown
    private var readInFlight = false
    private var readAgain = false
    private var startPlan: SpotifyStartPlan?
    /// Changes when a start plan begins or ends; callbacks of an earlier
    /// plan do nothing.
    private var startGeneration = 0
    private var openPanels = 0
    /// When the open panel reads again (`SpotifyPanelPoll`).
    private var poll = SpotifyPanelPoll()

    private nonisolated(unsafe) var panelTimer: Timer?
    /// Redraws the tile while Spotify plays and a Dock shows the tile, so
    /// its position bar advances.
    private nonisolated(unsafe) var tileTimer: Timer?
    private nonisolated(unsafe) var observers: [(NotificationCenter, NSObjectProtocol)] = []

    weak var host: WidgetHost?

    /// `widgets.spotify.showLyrics`. In mock mode it is not written to
    /// `config.json`: `FREEDESK_MOCK_LYRICS` turns it on and the switch
    /// changes only this value.
    private(set) var showLyrics = false
    private var lyricsSource: SpotifyLyricsSource?
    /// Fires at the next line change while the tile or the panel shows
    /// lyrics.
    private nonisolated(unsafe) var lyricsLineTimer: Timer?
    /// Reads Spotify while the tile shows lyrics and Spotify plays (seeks).
    private nonisolated(unsafe) var lyricsPollTimer: Timer?

    let artwork = SpotifyArtwork()
    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when the state changes; the open panel redraws.
    let stateChanged = PassthroughSubject<Void, Never>()
    private(set) lazy var library: SpotifyLibrarySource = {
        let source = SpotifyLibrarySource()
        source.onChange = { [weak self] in self?.stateChanged.send() }
        return source
    }()

    private lazy var face = SpotifyTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        artwork.onLoad = { [weak self] in self?.stateChanged.send() }
    }

    deinit {
        panelTimer?.invalidate()
        tileTimer?.invalidate()
        lyricsLineTimer?.invalidate()
        lyricsPollTimer?.invalidate()
        for (center, token) in observers { center.removeObserver(token) }
    }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        if lyricsSource == nil {
            let mockLyrics = mock ? (ProcessInfo.processInfo.environment["FREEDESK_MOCK_LYRICS"] ?? "") : nil
            let source = SpotifyLyricsSource(mock: mockLyrics)
            source.onChange = { [weak self] in self?.lyricsChanged() }
            lyricsSource = source
            if let mockLyrics, !mockLyrics.isEmpty { showLyrics = true }
        }
        if !mock, config.widgets.spotify.showLyrics != showLyrics {
            showLyrics = config.widgets.spotify.showLyrics
            freedeskLog("spotify: lyrics on the Dock tile \(showLyrics ? "on" : "off")")
            updateLyrics()
        }
        if store == nil {
            let folder = FreeDeskPaths.standard.supportDirectory
            let s = SpotifyStore(url: folder.appendingPathComponent(mock ? "spotify.mock.json" : SpotifyStore.fileName))
            store = s
            if mock {
                self.mock = SpotifyMock(state: ProcessInfo.processInfo.environment["FREEDESK_MOCK_SPOTIFY"] ?? "playing")
                library.enableMock()
            } else {
                last = s.load()
            }
            refresh()
        }
    }

    func makePanel() -> WidgetPanelSource { SpotifyPanelSource(widget: self) }

    // MARK: Use

    func setInUse(_ inUse: Bool) {
        guard inUse != self.inUse else { return }
        self.inUse = inUse
        if inUse { startObserving() } else { stopObserving() }
        refresh()
        updateTileTimer()
        updateLyricsTimers()
    }

    /// Starts or stops `tileTimer`. It fires about once per point of the
    /// position bar (between 1 and 5 seconds).
    private func updateTileTimer() {
        var interval: TimeInterval?
        if inUse, case .running(let s) = status, s.playback == .playing, let d = s.track?.duration, d > 0 {
            let barWidth = Self.tileWidth - 2 * SpotifyTileFace.inset
            interval = min(5, max(1, d / Double(barWidth)))
        }
        if let interval, let t = tileTimer, t.isValid, abs(t.timeInterval - interval) < 0.01 { return }
        tileTimer?.invalidate()
        tileTimer = nil
        guard let interval else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tileSubject.send() }
        }
        t.tolerance = interval / 4
        RunLoop.main.add(t, forMode: .common)
        tileTimer = t
    }

    private func startObserving() {
        guard observers.isEmpty, mock == nil else { return }
        let distributed = DistributedNotificationCenter.default()
        let playback = distributed.addObserver(forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let appChanged: @Sendable (Notification) -> Void = { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == spotifyBundleId else { return }
            let launched = note.name == NSWorkspace.didLaunchApplicationNotification
            MainActor.assumeIsolated { self?.spotifyLaunched(launched) }
        }
        observers = [
            (distributed, playback),
            (workspace, workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil,
                                              queue: .main, using: appChanged)),
            (workspace, workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil,
                                              queue: .main, using: appChanged)),
            // Back from System Settings (or any other app): a denied
            // permission may have been allowed there.
            (workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                              queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recheckDenied() }
            }),
        ]
    }

    /// Reads again while FreeDesk may not control Spotify. A denied Apple
    /// event returns at once without a prompt, so this only shows a
    /// permission that was allowed in System Settings.
    private func recheckDenied() {
        guard permission == .denied, isRunning else { return }
        read()
    }

    private func stopObserving() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    private func spotifyLaunched(_ launched: Bool) {
        if launched {
            // A denied permission can have been allowed in System Settings
            // while Spotify did not run.
            if permission == .denied { permission = .unknown }
            refresh()
        } else {
            // A process with Spotify's bundle id can quit while Spotify
            // starts; `refresh` keeps "starting" during a start and checks
            // that no Spotify process is left.
            saveLast()
            refresh()
        }
    }

    // MARK: Panel

    func panelOpened() {
        openPanels += 1
        guard openPanels == 1 else { return }
        // Restore after the view has been installed. A restored login changes panel height.
        Task { @MainActor [weak self] in
            guard let self, self.openPanels > 0 else { return }
            self.library.panelOpened()
            self.library.checkIfDue()
        }
        if permission == .denied { permission = .unknown }
        refresh()
        poll.start(at: Date())
        updateLyrics()
        updateLibrary()
        let t = Timer(timeInterval: SpotifyPanelPoll.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.poll.isDue(at: Date()), self.isRunning {
                    self.poll.readStarted()
                    self.read()
                }
                self.library.checkIfDue()
                self.stateChanged.send()
            }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        panelTimer = t
    }

    func panelClosed() {
        openPanels = max(0, openPanels - 1)
        guard openPanels == 0 else { return }
        panelTimer?.invalidate()
        panelTimer = nil
        updateLyrics()
        library.panelClosed()
    }

    // MARK: State

    private var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: spotifyBundleId) != nil }
    private var isRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: spotifyBundleId).contains { !$0.isTerminated }
    }

    /// Works out the state from what macOS reports, then reads Spotify when
    /// it runs and FreeDesk may control it.
    private func refresh() {
        if let mock {
            set(mock.status)
            return
        }
        guard isInstalled else { set(.notInstalled); return }
        guard isRunning else {
            set(startPlan != nil ? .starting(last: last) : .notRunning(last: last))
            return
        }
        guard inUse || openPanels > 0 || startPlan != nil else { return }
        if permission == .denied { set(.permissionDenied); return }
        // Spotify runs: until a read answers, the tile says it waits (not
        // the "closed" state of a Spotify that was not running before).
        switch status {
        case .notRunning, .notInstalled: if startPlan == nil { set(.waiting) }
        default: break
        }
        read()
    }

    /// Reads Spotify's state. A read while one runs is done once after it.
    func read() {
        if mock != nil { refresh(); return }
        if readInFlight { readAgain = true; return }
        readInFlight = true
        let script = permission == .granted ? SpotifyScript.read : SpotifyScript.readWaitingForPermission
        runner.run(script) { [weak self] result in
            guard let self else { return }
            self.readInFlight = false
            self.handleRead(result)
            if self.readAgain {
                self.readAgain = false
                self.read()
            }
        }
    }

    private func handleRead(_ result: Result<String, SpotifyScriptFailure>) {
        var snapshot: SpotifySnapshot?
        switch result {
        case .success(let text):
            switch SpotifyScriptOutput.parse(text) {
            case .snapshot(let s):
                permission = .granted
                snapshot = s
                readAt = Date()
                remember(s)
                set(.running(s))
            case .notRunning:
                set(startPlan != nil ? .starting(last: last) : .notRunning(last: last))
            case .unreadable(let reason):
                freedeskLog("spotify: unexpected script result (\(reason))")
                set(.failed("unexpected result"))
            }
        case .failure(let failure):
            switch failure {
            case .notPermitted:
                permission = .denied
                set(.permissionDenied)
            case .noAnswer:
                if permission == .unknown {
                    // The macOS prompt is probably open; read again until the
                    // user answers it.
                    set(.waiting)
                    retryWhileWaiting()
                } else if startPlan == nil {
                    set(.noAnswer)
                }
            case .notRunning:
                set(startPlan != nil ? .starting(last: last) : .notRunning(last: last))
            case .other(let code, let message):
                freedeskLog("spotify: script error \(code): \(message)")
                if startPlan == nil { set(.failed("error \(code)")) }
            }
        }
        if openPanels > 0 { poll.recorded(status, at: Date()) }
        if startPlan != nil { continueStart(after: snapshot) }
    }

    private var retryScheduled = false

    private func retryWhileWaiting() {
        guard !retryScheduled else { return }
        retryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.retryScheduled = false
                if self.inUse || self.openPanels > 0 { self.refresh() }
            }
        }
    }

    private func set(_ new: SpotifyStatus) {
        if new != status {
            status = new
            tileSubject.send()
        }
        updateTileTimer()
        updateLyrics()
        updateLibrary()
        if let url = SpotifyDisplay.shownTrack(status)?.track.artworkURL { artwork.load(url) }
        stateChanged.send()
    }

    private func updateLibrary() {
        library.update(track: openPanels > 0 ? SpotifyLibraryTrack(status) : nil)
    }

    func spotifyLibraryAction(_ action: SpotifyLibrarySource.Action, selection: SpotifyLibrarySelection?,
                              window: NSWindow?, editing: @escaping (Bool) -> Void) {
        guard openPanels > 0 else { return }
        library.perform(action, for: selection, window: window, editing: editing) { [weak self] in
            guard let self, self.isRunning, self.permission == .granted else { return nil }
            return await withCheckedContinuation { continuation in
                self.runner.run(SpotifyScript.currentSongURI) { result in
                    let track = (try? result.get()).flatMap(SpotifyLibraryTrack.init(uri:))
                    continuation.resume(returning: track)
                }
            }
        }
    }

    /// Keeps the last track; writes `spotify.json` when the track or the
    /// play state changes (not on every position read).
    private func remember(_ s: SpotifySnapshot) {
        guard let track = s.track else { return }
        let changed = last?.track != track || lastSavedPlayback != s.playback
        last = SpotifyLastTrack(track: track, position: s.position, savedAt: Date())
        if changed {
            lastSavedPlayback = s.playback
            saveLast()
        }
    }

    private var lastSavedPlayback: SpotifyPlayback?

    private func saveLast() {
        guard let store, let last, mock == nil else { return }
        do { try store.save(last) } catch { freedeskLog("spotify: cannot save \(store.url.lastPathComponent): \(error)") }
    }

    // MARK: Buttons

    func playPause() {
        if let mock { mock.playPause(); refresh(); return }
        switch status {
        case .running: command(SpotifyScript.playPause)
        case .notRunning: startAndPlay()
        default: break
        }
    }

    func next() {
        library.update(track: nil, changingTrack: true)
        mockOr({ $0.skip(1) }) { command(SpotifyScript.next) }
    }

    func previous() {
        library.update(track: nil, changingTrack: true)
        mockOr({ $0.skip(-1) }) { command(SpotifyScript.previous) }
    }

    func toggleShuffle() {
        guard case .running(let s) = status else { return }
        mockOr({ $0.shuffling.toggle() }) { command(SpotifyScript.setShuffling(!s.shuffling)) }
    }

    func toggleRepeat() {
        guard case .running(let s) = status else { return }
        mockOr({ $0.repeating.toggle() }) { command(SpotifyScript.setRepeating(!s.repeating)) }
    }

    func seek(fraction: Double) {
        guard case .running(let s) = status, let d = s.track?.duration,
              let target = SpotifyDisplay.seekTarget(fraction: fraction, duration: d) else { return }
        mockOr({ $0.position = target }) { command(SpotifyScript.seek(to: target), cache: false) }
    }

    private func mockOr(_ change: (SpotifyMock) -> Void, _ real: () -> Void) {
        if let mock { change(mock); readAt = Date(); refresh() } else { real() }
    }

    /// Runs a command, then reads the state at once and again shortly
    /// after (Spotify reports some changes a moment later).
    private func command(_ source: String, cache: Bool = true) {
        guard permission != .denied else { refresh(); return }
        runner.run(source, cache: cache) { [weak self] result in
            guard let self else { return }
            if case .failure(let f) = result {
                freedeskLog("spotify: command failed: \(f)")
                if f == .notPermitted { self.permission = .denied }
            }
            self.read()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                MainActor.assumeIsolated { self?.read() }
            }
        }
    }

    // MARK: Play while Spotify does not run

    /// Starts Spotify without bringing it forward, waits until it answers,
    /// and plays (`SpotifyStartPlan`).
    private func startAndPlay() {
        guard startPlan == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spotifyBundleId) else { return }
        let plan = SpotifyStartPlan(startedAt: Date(), lastURI: last?.track.uri)
        startPlan = plan
        startGeneration += 1
        let generation = startGeneration
        set(.starting(last: last))
        // The plan's own deadline: it ends also while a read or a command
        // still waits for Spotify (or for the Automation prompt).
        DispatchQueue.main.asyncAfter(deadline: .now() + plan.deadline.timeIntervalSinceNow + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.startGeneration == generation, self.startPlan != nil else { return }
                self.endStart(gaveUp: true)
            }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            guard let error else { return }
            let message = error.localizedDescription
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    freedeskLog("spotify: cannot start Spotify: \(message)")
                    guard let self, self.startGeneration == generation else { return }
                    self.endStart(gaveUp: false)
                }
            }
        }
        scheduleStartRead()
    }

    private func scheduleStartRead() {
        let generation = startGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startPollInterval) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.startGeneration == generation, self.startPlan != nil else { return }
                guard self.isRunning else { self.continueStart(after: nil); return }
                if self.permission == .denied {
                    self.endStart(gaveUp: false)
                } else {
                    self.read()
                }
            }
        }
    }

    /// Ends the start plan; callbacks of the plan do nothing afterwards.
    private func endStart(gaveUp: Bool) {
        if gaveUp { freedeskLog("spotify: Spotify did not play within \(Int(SpotifyStartPlan.limit)) s after Play") }
        startPlan = nil
        startGeneration += 1
        refresh()
    }

    private func continueStart(after snapshot: SpotifySnapshot?) {
        guard var plan = startPlan else { return }
        let generation = startGeneration
        let step = plan.next(after: snapshot, now: Date())
        startPlan = plan
        switch step {
        case .waitAndRead:
            scheduleStartRead()
        case .sendPlay:
            runner.run(SpotifyScript.play) { [weak self] _ in
                guard let self, self.startGeneration == generation else { return }
                self.scheduleStartRead()
            }
        case .sendPlayTrack(let uri):
            if let script = SpotifyScript.playTrack(uri: uri) {
                runner.run(script, cache: false) { [weak self] _ in
                    guard let self, self.startGeneration == generation else { return }
                    self.scheduleStartRead()
                }
            } else {
                scheduleStartRead()
            }
        case .done:
            startPlan = nil
            startGeneration += 1
        case .gaveUp:
            endStart(gaveUp: true)
        }
    }

    // MARK: Lyrics

    /// The tile switch on or off, from the panel's switch or the right-click
    /// menu: written to `config.json`, which configures the widget again.
    func toggleShowLyrics() {
        freedeskLog("spotify: lyrics switch pressed (now \(showLyrics ? "on" : "off"))")
        if mock != nil {
            showLyrics.toggle()
            updateLyrics()
            return
        }
        guard let editConfig = host?.editConfig else {
            freedeskLog("spotify: the lyrics tile switch cannot be saved (no config writer)")
            return
        }
        let on = !showLyrics
        editConfig { config in
            var c = config
            c.widgets.spotify.showLyrics = on
            return c
        }
    }

    /// The switch's text in the panel, the right-click menu and Settings.
    static let lyricsSwitchTitle = "Lyrics on the Dock tile"

    func tileMenuItems() -> [NSMenuItem] {
        let item = ClosureMenuItem(title: SpotifyWidget.lyricsSwitchTitle) { [weak self] in self?.toggleShowLyrics() }
        item.state = showLyrics ? .on : .off
        return [item]
    }

    /// The track that lyrics are looked up for: the one Spotify has now
    /// (playing or paused), not the last track of a Spotify that does not run.
    private var lyricsTrack: SpotifyTrack? {
        if case .running(let s) = status { return s.track }
        return nil
    }

    private func updateLyrics() {
        lyricsSource?.update(enabled: lyricsWanted, track: lyricsTrack)
        updateLyricsTimers()
    }

    private func lyricsChanged() {
        tileSubject.send()
        stateChanged.send()
        updateLyricsTimers()
    }

    /// The lyrics state shown now; `.off` while lyrics are not wanted or no
    /// track plays.
    /// Lyrics are looked up while the panel is open (it always shows them)
    /// or the tile switch is on.
    private var lyricsWanted: Bool { showLyrics || openPanels > 0 }

    var lyricsState: LyricsState {
        guard lyricsWanted, lyricsTrack != nil else { return .off }
        return lyricsSource?.state ?? .off
    }

    /// The timed lyrics and the position shown now (a track in Spotify,
    /// timed lyrics found, the panel open or the tile switch on).
    var shownLyrics: (lyrics: SyncedLyrics, position: Double)? {
        guard let lyrics = lyricsState.lyrics, case .running(let s) = status else { return nil }
        return (lyrics, SpotifyDisplay.position(s, readAt: readAt, now: Date()))
    }

    /// Starts or stops the line timer and the position reads.
    private func updateLyricsTimers() {
        lyricsLineTimer?.invalidate()
        lyricsLineTimer = nil
        var playing = false
        if case .running(let s) = status { playing = s.playback == .playing }
        let shown = ((inUse && showLyrics) || openPanels > 0) ? shownLyrics : nil

        // The next line change: redraw the tile and the panel then.
        if playing, let (lyrics, position) = shown, let next = lyrics.nextChange(after: position) {
            let delay = max(0.02, next - position + 0.01)
            let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.tileSubject.send()
                    self.stateChanged.send()
                    self.updateLyricsTimers()
                }
            }
            t.tolerance = 0.02
            RunLoop.main.add(t, forMode: .common)
            lyricsLineTimer = t
        }

        // Position reads while only the tile shows lyrics (the open panel
        // reads every second already).
        let poll = playing && inUse && showLyrics && openPanels == 0 && shown != nil && mock == nil
        if poll, lyricsPollTimer?.isValid == true { return }
        lyricsPollTimer?.invalidate()
        lyricsPollTimer = nil
        guard poll else { return }
        let t = Timer(timeInterval: SpotifyLyricsPoll.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        lyricsPollTimer = t
    }

    // MARK: Display

    /// The position shown now.
    var shownPosition: Double {
        switch status {
        case .running(let s): return SpotifyDisplay.position(s, readAt: readAt, now: Date())
        default: return SpotifyDisplay.shownTrack(status)?.position ?? 0
        }
    }
}

/// The Dock tile: the Spotify mark and `SPOTIFY`, the play glyph and the
/// track, and a position bar along the bottom. With the lyrics switch on, while timed
/// lyrics are found, the two text lines are the line sung now (bright) and
/// the next line (dim), as in the approved mock. The mark is always in
/// Spotify green; the glyph and the bar are green while Spotify plays and
/// gray when it does not. The track text keeps the normal ink colors.
@MainActor
final class SpotifyTileFace: TileFace {
    private unowned let widget: SpotifyWidget
    init(widget: SpotifyWidget) { self.widget = widget }

    static let width = SpotifyWidget.tileWidth
    /// The approved width, wider (up to `WidgetTileView.itemMaxWidth`) for
    /// a long track name; the lyrics tile keeps the approved width, so the
    /// Dock does not move at every line.
    var tileWidth: CGFloat {
        if widget.showLyrics, widget.shownLyrics != nil { return Self.width }
        return trackFit(SpotifyDisplay.tile(widget.status), minWidth: Self.width).width
    }

    /// The value lines of the track tile: "name · artist", the name alone,
    /// or the name on two lines (`TileTextFit`).
    private func trackFit(_ text: SpotifyTileText, minWidth: CGFloat) -> TileTextFit.Layout {
        let glyph = text.glyph.map { PanelDrawing.width($0 + " ", WidgetTileView.valueFont) } ?? 0
        return TileTextFit.layout(title: text.title, detail: text.detail, minWidth: minWidth,
                                  maxWidth: WidgetTileView.itemMaxWidth, padding: 2 * Self.inset + glyph,
                                  measure: { PanelDrawing.width($0, WidgetTileView.valueFont) })
    }
    var toolTip: String? { SpotifyDisplay.toolTip(widget.status) }

    /// Spotify green (#1DB954).
    static let green = NSColor(hex: 0x1db954)
    /// The height of the position bar.
    static let barHeight: CGFloat = 2
    /// The space between the value line's descender and the position bar.
    static let barGap: CGFloat = 3
    /// The diameter of the Spotify mark (the size of the label icons).
    static let markSize = TileLabelIcon.size
    /// The left and right inset of the text and the position bar.
    static let inset: CGFloat = 8

    static func color(_ tone: SpotifyTone) -> NSColor {
        switch tone {
        case .normal: return Theme.ink
        case .faint: return Theme.faint
        case .warn: return Theme.warn
        case .bad: return Theme.down
        }
    }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let text = SpotifyDisplay.tile(widget.status)
        let stateColor = text.playing ? Self.green : Theme.faint
        if widget.showLyrics, let shown = widget.shownLyrics {
            drawLyrics(shown.lyrics, at: shown.position, in: bounds, playing: text.playing, stateColor: stateColor)
            return
        }
        let w = bounds.width - 2 * Self.inset
        let labelFont = WidgetTileView.labelFont
        let valueFont = WidgetTileView.valueFont
        let lines = trackFit(text, minWidth: bounds.width).lines
        let extra = CGFloat(max(0, lines.count - 1)) * WidgetTileView.secondLineDistance
        // The label line, the value lines and the position bar are one
        // block, centered vertically (`TileTextLayout`).
        let layout = TileTextLayout(in: bounds, x: bounds.minX + Self.inset, below: Self.barGap + Self.barHeight + extra)

        // Label line: the mark, centered on the label's capital letters, then
        // `SPOTIFY`.
        let labelOrigin = layout.labelOrigin
        let middle = layout.labelMiddle()
        let mark = NSRect(x: labelOrigin.x, y: middle - Self.markSize / 2, width: Self.markSize, height: Self.markSize)
        SpotifyMark.draw(in: mark, color: Self.green, ink: Theme.surface)
        let labelX = mark.maxX + TileLabelIcon.gap
        // "SPOTIFY · CLOSED": the state part is left out when it does not fit.
        let fullLabel = text.label.uppercased()
        let shownLabel = PanelDrawing.width(fullLabel, labelFont) * 1.08 <= w - (labelX - labelOrigin.x)
            ? fullLabel : (fullLabel.components(separatedBy: TileTextFit.separator).first ?? fullLabel)
        PanelDrawing.text(shownLabel, NSPoint(x: labelX, y: labelOrigin.y), labelFont, Theme.faint, kern: 0.7)

        // Value lines: the play glyph in the state color, then the track.
        var x = layout.valueOrigin.x
        let valueY = layout.valueOrigin.y
        if let glyph = text.glyph {
            let g = glyph + " "
            PanelDrawing.text(g, NSPoint(x: x, y: valueY), valueFont, stateColor)
            x += PanelDrawing.width(g, valueFont)
        }
        for (i, line) in lines.enumerated() {
            PanelDrawing.text(line, NSPoint(x: x, y: valueY - CGFloat(i) * WidgetTileView.secondLineDistance),
                              valueFont, Self.color(text.tone))
        }

        drawBar(in: bounds, bottom: layout.bottom, stateColor: stateColor)
    }

    /// The font of the line sung now (the value line's font).
    static let lyricFont = WidgetTileView.valueFont
    /// The font of the next line.
    static let nextLyricFont = Theme.mono(9.5)
    /// The color of the line sung now while Spotify plays (the mock's white).
    static let lyricInk = NSColor.white
    /// The color of the next line (the mock's #6c6a63).
    static let nextLyricInk = NSColor(hex: 0x6c6a63)

    /// Lyrics on the tile: the line sung now in the value font, bright (muted while
    /// Spotify is paused), the next line below it in a smaller dim font, and
    /// the position bar.
    private func drawLyrics(_ lyrics: SyncedLyrics, at position: Double, in bounds: NSRect, playing: Bool, stateColor: NSColor) {
        let lines = LyricsDisplay.tileLines(lyrics, at: position)
        let x = bounds.minX + Self.inset
        let w = bounds.width - 2 * Self.inset
        // The same block as the normal tile, with the current line in the
        // place of the label line and the next line in the place of the value.
        let layout = TileTextLayout(in: bounds, x: x, below: Self.barGap + Self.barHeight, labelFont: Self.lyricFont)
        // No "…": a line sung now that is too wide takes both lines (the
        // next line is left out); a next line that is too wide is left out.
        let measure: (String) -> CGFloat = { PanelDrawing.width($0, Self.lyricFont) }
        let current = TileTextFit.layout(title: lines.current, detail: nil, minWidth: bounds.width, maxWidth: bounds.width,
                                         padding: 2 * Self.inset, measure: measure).lines
        let ink = playing ? Self.lyricInk : Theme.muted
        PanelDrawing.text(current[0], layout.labelOrigin, Self.lyricFont, ink)
        if current.count > 1 {
            PanelDrawing.text(current[1], layout.valueOrigin, Self.lyricFont, ink)
        } else if let next = lines.next, PanelDrawing.width(next, Self.nextLyricFont) <= w {
            PanelDrawing.text(next, layout.valueOrigin, Self.nextLyricFont, Self.nextLyricInk)
        }
        drawBar(in: bounds, bottom: layout.bottom, stateColor: stateColor)
    }

    /// Position bar: a gray track with the played part in the state color.
    private func drawBar(in bounds: NSRect, bottom: CGFloat, stateColor: NSColor) {
        guard let progress = SpotifyDisplay.tileProgress(widget.status, readAt: widget.readAt, now: Date()) else { return }
        let track = NSRect(x: bounds.minX + Self.inset, y: bottom, width: bounds.width - 2 * Self.inset, height: Self.barHeight)
        Theme.border.setFill()
        NSBezierPath(roundedRect: track, xRadius: 1, yRadius: 1).fill()
        stateColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: track.width * progress, height: track.height),
                     xRadius: 1, yRadius: 1).fill()
    }
}

/// The Spotify mark drawn in code: a filled circle with three arcs that get
/// shorter and thinner from top to bottom.
enum SpotifyMark {
    static func draw(in rect: NSRect, color: NSColor, ink: NSColor) {
        color.setFill()
        NSBezierPath(ovalIn: rect).fill()
        let d = rect.width
        let cx = rect.midX
        // (center height of the arc's middle as a share of the diameter from
        // the bottom, half width as a share of the diameter, line width as
        // a share of the diameter)
        let arcs: [(CGFloat, CGFloat, CGFloat)] = [(0.66, 0.32, 0.12), (0.48, 0.27, 0.10), (0.32, 0.22, 0.08)]
        ink.setStroke()
        for (y, half, line) in arcs {
            let p = NSBezierPath()
            p.lineWidth = max(0.75, d * line)
            p.lineCapStyle = .round
            let top = rect.minY + d * y
            p.move(to: NSPoint(x: cx - d * half, y: top - d * 0.04))
            p.curve(to: NSPoint(x: cx + d * half, y: top - d * 0.08),
                    controlPoint1: NSPoint(x: cx - d * half * 0.4, y: top + d * 0.04),
                    controlPoint2: NSPoint(x: cx + d * half * 0.5, y: top + d * 0.02))
            p.stroke()
        }
    }
}

/// Album covers, loaded once per URL (only `https` URLs from Spotify). A
/// URL whose request failed is tried again only after a growing wait
/// (`RequestRetry.spotifyArtwork`), so an open panel does not request it on every
/// read.
@MainActor
final class SpotifyArtwork {
    private var images: [String: NSImage] = [:]
    private var order: [String] = []
    private var loading: Set<String> = []
    private var retry = RequestRetry.spotifyArtwork()
    var onLoad: (() -> Void)?

    static let keep = 8

    func image(_ url: String?) -> NSImage? { url.flatMap { images[$0] } }

    func load(_ url: String) {
        guard images[url] == nil, !loading.contains(url), retry.mayLoad(url, at: Date()),
              let u = URL(string: url), u.scheme == "https" else { return }
        loading.insert(url)
        URLSession.shared.dataTask(with: u) { data, _, error in
            let image = data.flatMap { NSImage(data: $0) }
            let message = error?.localizedDescription
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.loading.remove(url)
                    if let image {
                        self.retry.succeeded(url)
                        self.images[url] = image
                        self.order.append(url)
                        while self.order.count > Self.keep { self.images[self.order.removeFirst()] = nil }
                        self.onLoad?()
                    } else {
                        let now = Date()
                        self.retry.failed(url, at: now)
                        let wait = Int((self.retry.retryAt(url) ?? now).timeIntervalSince(now))
                        freedeskLog("spotify: cover not loaded" + (message.map { ": \($0)" } ?? "") + "; next try in \(wait) s")
                    }
                }
            }
        }.resume()
    }
}

/// The synthetic Spotify of `FREEDESK_MOCK=1` (no Apple events).
@MainActor
final class SpotifyMock {
    private let state: String
    var playing: Bool
    var position: Double = 83
    var shuffling = false
    var repeating = true
    private var index = 0

    static let tracks = [
        SpotifyTrack(name: "Example Track", artist: "Example Artist", album: "Example Album",
                     duration: 215, uri: "spotify:track:0000000000000000000000"),
        SpotifyTrack(name: "Second Example", artist: "Another Artist", album: "Another Album",
                     duration: 187, uri: "spotify:track:0000000000000000000001"),
        SpotifyTrack(name: "A Much Longer Example Track Name", artist: "Example Artist", album: "Example Album",
                     duration: 342, uri: "spotify:track:0000000000000000000002"),
    ]

    init(state: String) {
        self.state = state
        playing = state == "playing"
    }

    var last: SpotifyLastTrack { SpotifyLastTrack(track: Self.tracks[index], position: position, savedAt: Date()) }

    var status: SpotifyStatus {
        switch state {
        case "closed": return .notRunning(last: last)
        case "starting": return .starting(last: last)
        case "waiting": return .waiting
        case "denied": return .permissionDenied
        case "noanswer": return .noAnswer
        case "notinstalled": return .notInstalled
        case "stopped": return .running(SpotifySnapshot(playback: .stopped))
        default:
            return .running(SpotifySnapshot(playback: playing ? .playing : .paused, position: position,
                                            shuffling: shuffling, repeating: repeating, track: Self.tracks[index]))
        }
    }

    func playPause() { playing.toggle() }

    func skip(_ by: Int) {
        index = (index + by + Self.tracks.count) % Self.tracks.count
        position = 0
    }
}
