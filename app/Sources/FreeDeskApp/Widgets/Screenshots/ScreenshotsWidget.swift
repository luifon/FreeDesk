import AppKit
import Combine
import FreeDeskCore

/// The recent-screenshots widget (W10): a 46-point Dock tile and a
/// 440 × 320-point panel with the newest screenshots of the screenshot
/// folder, as in the approved mock.
///
/// While a workspace lists `screenshots` (or `dock.appWidgets` names it),
/// FreeDesk:
///
/// - makes the folder (`widgets.screenshots.folder`) when it is missing;
/// - with `changeMacOSSettings`, makes macOS save screenshots to it with no
///   floating preview (`ScreenCaptureSettings`), so the file exists 0.4 s
///   after ⇧⌘4; turning the setting off, or removing the widget from every
///   workspace, restores the earlier macOS settings;
/// - watches the folder (`FolderWatcher`) and, with `copyToClipboard`,
///   copies each new screenshot to the clipboard once it is completely
///   written (`ScreenshotTracker`), so ⌘V right after ⇧⌘4 pastes it.
///
/// The widget does this work also while no Dock shows its tile (it is in
/// `WidgetRegistry.background`). In the panel, a click on a thumbnail copies
/// that screenshot again; dragging a thumbnail drops the file into another
/// app (a copy; the file stays in the folder).
///
/// With `FREEDESK_MOCK=1` the widget shows synthetic screenshots and changes
/// nothing on the Mac.
@MainActor
final class ScreenshotsWidget: BuiltInWidgetProvider {
    let id = BuiltInWidget.screenshots.rawValue
    static let tileWidth: CGFloat = 46
    static let panelSize = NSSize(width: 440, height: 320)

    /// The folder as configured (`~/…`), for display.
    private(set) var folderText = ""
    /// The folder being watched.
    private(set) var folderURL: URL?
    private(set) var recent: [ScreenshotFile] = []
    private(set) var todayCount = 0
    /// A problem with the folder (cannot be made, watched or read).
    private var folderProblem: String?
    /// A problem with the macOS screenshot settings.
    private var settingsProblem: String?
    /// What the user must see; shown in red in the tile and the panel.
    var problem: String? {
        let parts = [settingsProblem, folderProblem].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    private(set) var copiesToClipboard = true
    private(set) var changesMacOSSettings = true
    private(set) var isActive = false
    private var keep = 9
    private var mock = false

    let thumbnails = ScreenshotThumbnails()
    let clipboard = ScreenshotClipboard()

    private var watcher: FolderWatcher?
    private let scanQueue = DispatchQueue(label: "dev.freedesk.screenshots", qos: .userInitiated)
    private var session: ScanSession?
    /// The macOS settings last applied: (managed, absolute folder).
    private var appliedMacOS: (manage: Bool, folder: String)?
    private nonisolated(unsafe) var dayObserver: NSObjectProtocol?

    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when the list or the clipboard state changes; the open
    /// panel redraws.
    let stateChanged = PassthroughSubject<Void, Never>()

    private lazy var face = ScreenshotsTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        thumbnails.onLoad = { [weak self] in self?.stateChanged.send() }
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCounts() }
        }
    }

    deinit {
        if let dayObserver { NotificationCenter.default.removeObserver(dayObserver) }
    }

    func makePanel() -> WidgetPanelSource { ScreenshotsPanelSource(widget: self) }

    // MARK: Configuration

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        let s = config.widgets.screenshots
        keep = s.keep
        copiesToClipboard = s.copyToClipboard
        changesMacOSSettings = s.changeMacOSSettings
        folderText = s.folder
        isActive = config.usesScreenshots
        if mock {
            self.mock = true
            showMock()
            return
        }
        applyMacOSSettings(manage: config.managesMacOSScreenshots, folder: s.folder)
        if isActive {
            let path = ScreenCaptureSettings.expand(s.folder)
            if folderURL?.path != path || watcher == nil { startWatching(s.folder) } else { republish() }
        } else {
            stopWatching()
            folderProblem = nil
            allFiles = []
            republish()
        }
    }

    /// Sets or restores the macOS screenshot settings when what FreeDesk
    /// should do changed, and at the first call.
    private func applyMacOSSettings(manage: Bool, folder: String) {
        let absolute = ScreenCaptureSettings.expand(folder)
        if let a = appliedMacOS, a.manage == manage, a.folder == absolute, settingsProblem == nil { return }
        settingsProblem = nil
        let settings = ScreenCaptureSettings(supportDirectory: FreeDeskPaths.standard.supportDirectory,
                                             store: CFPreferenceStore(domain: ScreenCaptureSettings.domain),
                                             log: { freedeskLog($0) })
        let lock = FileLock(url: settings.lockURL)
        guard lock.lock(timeout: 2) else {
            settingsProblem = "Another process changes the macOS screenshot settings (\(ScreenCaptureSettings.lockFileName)); FreeDesk did not change them."
            freedeskLog("screenshots: another process holds \(ScreenCaptureSettings.lockFileName); macOS settings not changed")
            return
        }
        defer { lock.unlock() }
        do {
            if manage {
                let path = try ScreenCaptureSettings.prepareFolder(folder)
                try settings.apply(folder: path, ownerPid: getpid())
            } else if try settings.restore() {
                freedeskLog("screenshots: macOS screenshot settings restored (the setting is off or no workspace shows the widget)")
            }
            appliedMacOS = (manage, absolute)
        } catch {
            settingsProblem = "macOS screenshot settings: \(error)."
            freedeskLog("screenshots: \(error)")
        }
    }

    /// Sets the macOS settings again when something else changed them (the
    /// Options menu of ⇧⌘5, `defaults write`). Called when the panel opens.
    func reapplyIfChanged() {
        guard !mock, isActive, changesMacOSSettings, let a = appliedMacOS, a.manage else { return }
        let settings = ScreenCaptureSettings(supportDirectory: FreeDeskPaths.standard.supportDirectory,
                                             store: CFPreferenceStore(domain: ScreenCaptureSettings.domain))
        guard !settings.isApplied(folder: a.folder) else { return }
        freedeskLog("screenshots: the macOS screenshot settings were changed outside FreeDesk; setting them again")
        appliedMacOS = nil
        applyMacOSSettings(manage: true, folder: folderText)
        stateChanged.send()
    }

    // MARK: Watching

    /// The tracker of one watch, used only on `scanQueue`.
    private final class ScanSession: @unchecked Sendable {
        let url: URL
        var tracker: ScreenshotTracker?
        var recheckPending = false
        var stopped = false
        init(url: URL) { self.url = url }
    }

    private func startWatching(_ folder: String) {
        stopWatching()
        let path: String
        do { path = try ScreenCaptureSettings.prepareFolder(folder) } catch {
            folderProblem = "\(error)."
            freedeskLog("screenshots: \(error)")
            republish()
            return
        }
        folderProblem = nil
        let url = URL(fileURLWithPath: path, isDirectory: true)
        folderURL = url
        let s = ScanSession(url: url)
        session = s
        let w = FolderWatcher(url: url, queue: scanQueue) { [weak self] event in
            switch event {
            case .changed: self?.scan(s)
            case .folderGone:
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.folderGone(s) }
                }
            }
        }
        // The watch starts before the first listing, so no file written in
        // between is missed; both run on `scanQueue` in this order.
        guard w.start() else {
            folderProblem = "The folder \(path) cannot be watched."
            freedeskLog("screenshots: cannot open \(path) to watch it")
            republish()
            return
        }
        watcher = w
        scanQueue.async {
            let existing = (try? ScreenshotFolder.scan(url)) ?? []
            s.tracker = ScreenshotTracker(existing: existing, startedAt: Date())
            self.scan(s)
        }
        freedeskLog("screenshots: watching \(path)")
    }

    private func stopWatching() {
        watcher?.stop()
        watcher = nil
        if let s = session { scanQueue.async { s.stopped = true } }
        session = nil
        folderURL = nil
    }

    private func folderGone(_ s: ScanSession) {
        guard session === s else { return }
        freedeskLog("screenshots: the folder \(s.url.path) was removed or renamed; making it again")
        startWatching(folderText)
    }

    /// Lists the folder and gives the listing to the tracker. Runs on
    /// `scanQueue`.
    private nonisolated func scan(_ s: ScanSession) {
        guard !s.stopped, var tracker = s.tracker else { return }
        let listing: [ScreenshotFile]
        do { listing = try ScreenshotFolder.scan(s.url) } catch {
            let message = "\(error.localizedDescription)"
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in self?.scanFailed(s, message) }
            }
            return
        }
        let update = tracker.update(listing, now: Date())
        s.tracker = tracker
        if update.waiting && !s.recheckPending {
            s.recheckPending = true
            scanQueue.asyncAfter(deadline: .now() + ScreenshotTracker.recheckAfter) { [weak self] in
                s.recheckPending = false
                self?.scan(s)
            }
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { [weak self] in self?.received(listing, update, from: s) }
        }
    }

    private func scanFailed(_ s: ScanSession, _ message: String) {
        guard session === s else { return }
        folderProblem = "The folder \(s.url.path) cannot be read: \(message)."
        freedeskLog("screenshots: cannot read \(s.url.path): \(message)")
        republish()
    }

    private var allFiles: [ScreenshotFile] = []

    private func received(_ listing: [ScreenshotFile], _ update: ScreenshotTracker.Update, from s: ScanSession) {
        guard session === s else { return }
        folderProblem = nil
        allFiles = listing
        for f in update.gaveUp { freedeskLog("screenshots: \(f.name) kept changing for 30 s; listed, not copied") }
        if let files = update.clipboard, copiesToClipboard {
            if clipboard.copy(files, in: s.url) {
                freedeskLog("screenshots: copied to the clipboard: \(files.map(\.name).joined(separator: ", "))")
            }
        }
        republish()
    }

    /// Recomputes the list from the last listing and tells the tile and
    /// the panel.
    private func republish() {
        recent = ScreenshotFolder.recent(allFiles, keep: keep)
        if let url = folderURL { thumbnails.load(recent, in: url) }
        updateCounts()
        stateChanged.send()
    }

    private func updateCounts() {
        todayCount = ScreenshotFolder.countCreated(onDayOf: Date(), allFiles)
        // Also the problem state and the tooltip's newest file can change.
        tileSubject.send()
    }

    // MARK: Actions

    func url(of f: ScreenshotFile) -> URL? { folderURL?.appendingPathComponent(f.name) }

    /// A click on a thumbnail.
    func copyAgain(_ f: ScreenshotFile) {
        guard let folderURL else { return }
        if clipboard.copy([f], in: folderURL) {
            freedeskLog("screenshots: copied again: \(f.name)")
        }
        stateChanged.send()
    }

    func isOnClipboard(_ f: ScreenshotFile) -> Bool { clipboard.holds(f.identity) }

    // MARK: Mock

    private func showMock() {
        let now = Date()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("freedesk-mock-screenshots")
        folderURL = folder
        var files: [ScreenshotFile] = []
        let minutesAgo = [1, 29, 43, 95, 180, 300, 1500]
        for (i, m) in minutesAgo.enumerated() {
            let created = now.addingTimeInterval(TimeInterval(-m * 60))
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let file = ScreenshotFile(name: "Screenshot \(f.string(from: created)).png",
                                      identity: ScreenshotIdentity(inode: UInt64(i + 1), created: created.timeIntervalSince1970),
                                      size: 1000, modified: created)
            files.append(file)
            thumbnails.set(Self.mockImage(index: i), for: file)
        }
        allFiles = files
        recent = ScreenshotFolder.recent(files, keep: keep)
        updateCounts()
        stateChanged.send()
    }

    private static func mockImage(index: Int) -> NSImage {
        let size = NSSize(width: 320, height: 200)
        let image = NSImage(size: size)
        image.lockFocus()
        let hues: [CGFloat] = [0.58, 0.08, 0.33, 0.75, 0.0, 0.45, 0.15]
        let base = NSColor(hue: hues[index % hues.count], saturation: 0.35, brightness: 0.35, alpha: 1)
        NSGradient(starting: base, ending: base.blended(withFraction: 0.6, of: .black) ?? base)?
            .draw(in: NSRect(origin: .zero, size: size), angle: -45)
        NSColor(white: 1, alpha: 0.18).setFill()
        for row in 0..<5 {
            NSBezierPath(roundedRect: NSRect(x: 24, y: 150 - CGFloat(row) * 26, width: CGFloat(120 + (row * 37 + index * 23) % 150), height: 12),
                         xRadius: 3, yRadius: 3).fill()
        }
        image.unlockFocus()
        return image
    }
}

/// The Dock tile: a picture symbol and how many screenshots were taken
/// today (`3 today`), as the mock's icon tile. The symbol is red while the
/// folder or the macOS settings have a problem (`problem`).
@MainActor
final class ScreenshotsTileFace: TileFace {
    private unowned let widget: ScreenshotsWidget
    init(widget: ScreenshotsWidget) { self.widget = widget }

    var tileWidth: CGFloat { ScreenshotsWidget.tileWidth }

    var toolTip: String? {
        if let p = widget.problem { return "Screenshots: \(p)" }
        var lines = ["Screenshots in \(widget.folderText)", "\(widget.todayCount) taken today"]
        if let newest = widget.recent.first { lines.append("Newest: \(newest.name)") }
        return lines.joined(separator: "\n")
    }

    static var label: (Int) -> String { { $0 == 1 ? "1 today" : "\($0) today" } }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let color: NSColor = widget.problem != nil ? Theme.down : Theme.ink
        if let image = NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: "Screenshots")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) {
            let tinted = image.tinted(color)
            let s = tinted.size
            tinted.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - 2, width: s.width, height: s.height))
        }
        let font = Theme.mono(7)
        let text = widget.problem != nil ? "problem" : Self.label(widget.todayCount)
        let a = NSAttributedString(string: PanelDrawing.truncate(text, bounds.width - 4, font),
                                   attributes: [.font: font, .foregroundColor: widget.problem != nil ? Theme.down : Theme.faint, .kern: 0.3])
        a.draw(at: NSPoint(x: bounds.midX - a.size().width / 2, y: 5))
    }
}
