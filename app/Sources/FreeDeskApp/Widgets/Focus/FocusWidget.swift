import AppKit
import Combine
import FreeDeskCore
import UserNotifications

/// The focus timer widget (W4): the cycle of the Home focus timer (25-minute
/// focus, 5-minute break, 15-minute break after every 4th focus of the day;
/// lengths from `widgets.focus` in `config.json`). At the end of a phase
/// FreeDesk shows a notification, plays a sound and flashes the tile, and
/// the next phase waits for Start. The tile shows the phase and the remaining time; the panel has
/// Start / Pause, Reset and Skip break, and the count of focus sessions
/// finished today. The rules are in `FreeDeskCore` (`FocusTimer`).
///
/// The state is saved in `focus.json` after every change, with the end time
/// of a running phase, so a running timer continues through a FreeDesk
/// restart; a phase that ended while FreeDesk was not running is reported
/// when FreeDesk starts. The host makes this widget at start
/// (`WidgetRegistry.background`), so a phase end is reported also when no
/// Dock shows the focus tile.
///
/// With `FREEDESK_MOCK=1` the state is in `focus.mock.json` (the real state
/// is not touched) and `FREEDESK_MOCK_FOCUS_MINUTE_SECONDS=<n>` makes each
/// configured minute last `n` seconds, to check phase ends quickly.
@MainActor
final class FocusWidget: BuiltInWidgetProvider {
    let id = BuiltInWidget.focus.rawValue
    static let panelWidth: CGFloat = 300
    /// The mock's panel height; a longer text makes the panel taller.
    static let minPanelHeight: CGFloat = 200

    private(set) var state: FocusTimerState
    private(set) var cycle = FocusCycle(settings: FocusSettings())
    private var store: FocusStore?
    let alerts = FocusAlerts()
    /// The tile flashes until this moment after a phase end, or until the
    /// panel opens.
    private var flashUntil: Date?
    /// The current half of the flash: the tile is drawn in the phase color.
    private(set) var flashOn = false
    private nonisolated(unsafe) var flashTimer: Timer?
    static let flashDuration: TimeInterval = 30
    // Read in `deinit`, which is not isolated to the main actor. The host
    // keeps each widget for the life of the app, so `deinit` runs on the
    // main thread in practice.
    private nonisolated(unsafe) var timer: Timer?
    private nonisolated(unsafe) var observers: [(NotificationCenter, NSObjectProtocol)] = []

    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when the state or the shown time changes; the open panel
    /// redraws.
    let stateChanged = PassthroughSubject<Void, Never>()
    /// Publishes when the panel's height changes (the notifications row
    /// appears or goes); the open panel lays itself out again.
    let heightChanged = PassthroughSubject<Void, Never>()

    private lazy var face = FocusTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        state = FocusTimer.initial(cycle: cycle, day: FocusTimer.dayKey(Date()))
        let changed: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.systemTimeChanged() }
        }
        let local = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (local, local.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main, using: changed)),
            (local, local.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main, using: changed)),
            (workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: changed)),
        ]
        alerts.onPermissionChange = { [weak self] in
            self?.stateChanged.send()
            self?.heightChanged.send()
        }
    }

    deinit {
        timer?.invalidate()
        flashTimer?.invalidate()
        for (center, token) in observers { center.removeObserver(token) }
    }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        var secondsPerMinute: TimeInterval = 60
        if mock, let raw = ProcessInfo.processInfo.environment["FREEDESK_MOCK_FOCUS_MINUTE_SECONDS"] {
            if let n = Int(raw), (1...60).contains(n) {
                secondsPerMinute = TimeInterval(n)
            } else {
                freedeskLog("focus: FREEDESK_MOCK_FOCUS_MINUTE_SECONDS \"\(raw)\" is not a number from 1 to 60")
            }
        }
        cycle = FocusCycle(settings: config.widgets.focus, secondsPerMinute: secondsPerMinute)
        if store == nil { load(mock: mock) }
        refresh()
    }

    func makePanel() -> WidgetPanelSource {
        // Opening the panel shows the phase end, so the flash stops; the
        // notification permission may have changed in System Settings.
        stopFlash()
        alerts.readPermission()
        return FocusPanelSource(widget: self)
    }

    // MARK: Actions

    /// Start: the current phase runs. Also used by the quick action
    /// `focus-start` (W7). `fromPanel` is true for a click on the panel's
    /// Start button: only that click may make macOS ask for the
    /// notification permission, so the request never comes from a start or
    /// restart of FreeDesk.
    func start(fromPanel: Bool = false) {
        if fromPanel { alerts.requestPermissionIfUndetermined() }
        control(.start)
    }

    func pause() { control(.pause) }
    func reset() { control(.reset) }
    func skipBreak() { control(.skipBreak) }

    func startOrPause() { state.isRunning ? pause() : start(fromPanel: true) }

    /// Applies a control at one moment. When the running phase ended before
    /// the click (the timer event had not run yet), the click is ignored and
    /// the end is reported and counted (`FocusTimer.apply`).
    private func control(_ c: FocusControl) {
        let now = Date()
        let (next, end) = FocusTimer.apply(c, to: state, now: now, cycle: cycle)
        if next != state {
            state = next
            save()
        }
        if let end { phaseEnded(end, now: now) }
        refresh()
    }

    private func phaseEnded(_ end: FocusPhaseEnd, now: Date) {
        alerts.phaseEnded(end, now: now)
        startFlash(now: now)
    }

    // MARK: Flash

    private func startFlash(now: Date) {
        flashUntil = now.addingTimeInterval(Self.flashDuration)
        flashOn = true
        flashTimer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flashStep() }
        }
        RunLoop.main.add(t, forMode: .common)
        flashTimer = t
        tileSubject.send()
    }

    private func flashStep() {
        guard let until = flashUntil, Date() < until else { return stopFlash() }
        flashOn.toggle()
        tileSubject.send()
    }

    private func stopFlash() {
        guard flashUntil != nil || flashOn else { return }
        flashTimer?.invalidate()
        flashTimer = nil
        flashUntil = nil
        flashOn = false
        tileSubject.send()
    }

    // MARK: State

    private func load(mock: Bool) {
        let folder = FreeDeskPaths.standard.supportDirectory
        let store = FocusStore(url: folder.appendingPathComponent(mock ? "focus.mock.json" : FocusStore.fileName))
        self.store = store
        switch store.load() {
        case .missing:
            state = FocusTimer.initial(cycle: cycle, day: FocusTimer.dayKey(Date()))
        case .loaded(let saved):
            state = saved
        case .unreadable(let reason, let keptAt):
            freedeskLog("focus: \(store.url.lastPathComponent) cannot be read (\(reason)); "
                        + (keptAt.map { "kept as \($0.lastPathComponent); " } ?? "")
                        + "the timer starts from a stopped focus phase")
            state = FocusTimer.initial(cycle: cycle, day: FocusTimer.dayKey(Date()))
        }
    }

    private func save() {
        guard let store else { return }
        do { try store.save(state) } catch { freedeskLog("focus: cannot save \(store.url.lastPathComponent): \(error)") }
    }

    private func systemTimeChanged() {
        NSTimeZone.resetSystemTimeZone()
        refresh()
    }

    /// Brings the state to the current time (a phase end, a new day, a new
    /// configured length), reports a phase end, redraws, and schedules the
    /// next update.
    private func refresh() {
        timer?.invalidate()
        timer = nil
        let now = Date()
        let (next, end) = FocusTimer.update(state, now: now, cycle: cycle)
        if next != state {
            state = next
            save()
        }
        if let end { phaseEnded(end, now: now) }
        tileSubject.send()
        stateChanged.send()

        let fire = FocusTimer.nextUpdate(state, now: now)
        let t = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Display

    /// The time the tile and the panel show.
    var clockText: String { FocusText.clock(state.remaining(at: Date())) }

    /// `running until 14:25`, `paused`, `waits for Start`.
    var statusText: String {
        if let endsAt = state.endsAt {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            return "running until \(f.string(from: endsAt))"
        }
        return state.isUntouched ? "waits for Start" : "paused"
    }

    /// The color of the phase name: the faint gray of every tile label. The
    /// phase has no color code: red means a problem in FreeDesk, and a
    /// focus phase or a break is not one. The clock color shows whether the
    /// timer runs (`clockColor`).
    static let labelColor = Theme.faint

    /// The color of the flash after a phase end (the next phase waits for
    /// Start): the ink color, an event that is not a warning or a problem.
    static let flashColor = Theme.ink

    /// The color of the remaining time: bright while the timer runs, faint
    /// while it is stopped.
    var clockColor: NSColor { state.isRunning ? Theme.ink : Theme.faint }
}

/// The notification and the sound at the end of a phase, and the state of
/// the notification permission for the panel.
///
/// macOS asks for permission only once per app, at the first request. The
/// request is made only on a click on the panel's Start button, only while
/// macOS reports the permission as not determined, and never after
/// FreeDesk began to quit: when FreeDesk exits while the macOS alert is
/// shown, macOS removes the alert and can record the permission as denied.
/// When notifications are off, the panel says so and has a button that
/// opens FreeDesk's page in System Settings › Notifications. The sound plays
/// and the tile flashes at every phase end, with or without permission.
@MainActor
final class FocusAlerts: NSObject, UNUserNotificationCenterDelegate {
    enum Permission: Equatable {
        /// Not read yet.
        case unknown
        /// macOS has not asked yet; it asks at the next Start in the panel.
        case notDetermined
        case allowed
        /// Turned off in System Settings, or the request was refused.
        case denied
        /// FreeDesk does not run from its app bundle (no bundle id).
        case unavailable
    }

    private static let notificationId = "freedesk.focus.phase-end"
    private var sound: NSSound?
    private var requesting = false
    private var quitting = false
    private var quitObserver: NSObjectProtocol?
    private(set) var permission: Permission = .unknown {
        didSet { if permission != oldValue { onPermissionChange?() } }
    }
    var onPermissionChange: (() -> Void)?

    /// `UNUserNotificationCenter` stops the process when the program has no
    /// bundle identifier (a binary run outside `FreeDesk.app`).
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    override init() {
        super.init()
        center?.delegate = self
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.quitting = true }
        }
        readPermission()
    }

    /// Reads the current permission (no prompt).
    func readPermission(then done: (() -> Void)? = nil) {
        guard let center else {
            permission = .unavailable
            done?()
            return
        }
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch status {
                    case .notDetermined: self.permission = .notDetermined
                    case .denied: self.permission = .denied
                    case .authorized, .provisional, .ephemeral: self.permission = .allowed
                    @unknown default: self.permission = .denied
                    }
                    done?()
                }
            }
        }
    }

    /// Asks macOS for the permission when it has not asked yet.
    func requestPermissionIfUndetermined() {
        guard !requesting, !quitting, let center else { return }
        requesting = true
        readPermission { [weak self] in
            guard let self else { return }
            guard self.permission == .notDetermined, !self.quitting else {
                self.requesting = false
                return
            }
            freedeskLog("focus: asking macOS for the notification permission")
            center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                if let error { freedeskLog("focus: notification permission request failed: \(error.localizedDescription)") }
                else if !granted { freedeskLog("focus: notifications are not allowed; phase ends play the sound and flash the tile") }
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.requesting = false
                        self?.readPermission()
                    }
                }
            }
        }
    }

    /// Opens FreeDesk's page in System Settings › Notifications.
    func openSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let page = "x-apple.systempreferences:com.apple.preference.notifications" + (id.isEmpty ? "" : "?id=\(id)")
        if let url = URL(string: page) { NSWorkspace.shared.open(url) }
    }

    func phaseEnded(_ end: FocusPhaseEnd, now: Date) {
        let text = FocusText.notification(end, now: now)
        freedeskLog("focus: \(text.title). \(text.body)")
        playSound()
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        // The sound is played by FreeDesk, so it also plays when
        // notifications are not allowed; the notification has none.
        let request = UNNotificationRequest(identifier: Self.notificationId, content: content, trigger: nil)
        center.add(request) { error in
            if let error { freedeskLog("focus: notification not shown: \(error.localizedDescription)") }
        }
        readPermission()
    }

    private func playSound() {
        // "Glass" is a macOS system sound (/System/Library/Sounds).
        sound?.stop()
        sound = NSSound(named: NSSound.Name("Glass"))
        if sound?.play() != true { freedeskLog("focus: the sound \"Glass\" cannot be played") }
    }

    // Show the notification also while FreeDesk is the active app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

/// The Dock tile: the phase name in the phase color and the remaining time,
/// as in the approved mock. The width is the wider of the current phase's
/// name and its time, with the padding on each side. The time is measured
/// with every digit as 0 at the phase's full length, so the width does not
/// change while the time counts down; it changes only with the phase.
@MainActor
final class FocusTileFace: TileFace {
    private unowned let widget: FocusWidget

    init(widget: FocusWidget) { self.widget = widget }

    static let labelFont = WidgetTileView.labelFont
    static let valueFont = WidgetTileView.valueFont
    /// Space from the tile's edge to its text, as in the other tiles.
    static let padding: CGFloat = 8
    static let labelKern: CGFloat = 0.7

    var tileWidth: CGFloat {
        let phase = widget.state.phase
        let label = PanelDrawing.width(phase.name.uppercased(), Self.labelFont, kern: Self.labelKern)
        let time = PanelDrawing.width(PanelDrawing.digitTemplate(FocusText.clock(widget.cycle.length(phase))), Self.valueFont)
        return ceil(max(label, time)) + 2 * Self.padding
    }

    var toolTip: String? {
        "\(widget.state.phase.name) · \(widget.statusText) · \(FocusText.doneToday(widget.state.done))"
    }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let phase = widget.state.phase
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        // After a phase end the tile flashes until the panel opens or 30
        // seconds pass; the next phase waits for Start.
        if widget.flashOn {
            FocusWidget.flashColor.withAlphaComponent(0.18).setFill(); shape.fill()
        }
        shape.lineWidth = open || widget.flashOn ? 2 : 1
        (widget.flashOn ? FocusWidget.flashColor : open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let layout = TileTextLayout(in: bounds, x: Self.padding, labelFont: Self.labelFont)
        PanelDrawing.text(phase.name.uppercased(), layout.labelOrigin, Self.labelFont,
                          FocusWidget.labelColor, kern: Self.labelKern)
        PanelDrawing.text(widget.clockText, layout.valueOrigin, Self.valueFont, widget.clockColor)
    }
}

/// The panel's content for one opening.
@MainActor
final class FocusPanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    var title: String { "Focus" }
    var headerRight: String? { nil }
    var fixedSize: NSSize? {
        let bodyW = FocusWidget.panelWidth - PanelChromeView.padX * 2
        let wanted = PanelDrawing.dockHeaderHeight + PanelChromeView.padTop
            + view.preferredHeight(width: bodyW) + PanelChromeView.padBottom
        return NSSize(width: FocusWidget.panelWidth, height: max(FocusWidget.minPanelHeight, ceil(wanted)))
    }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }
    private var subscription: AnyCancellable?

    init(widget: FocusWidget) {
        widgetId = widget.id
        view = FocusPanelView(widget: widget)
        // The permission is read when the panel opens and arrives later;
        // the notifications row then changes the height.
        subscription = widget.heightChanged.sink { [weak self] in self?.onViewReplaced?() }
    }

    func refresh() { view.needsDisplay = true }
    func endReasonMode() {}
}

/// The panel body, as in the approved mock: the remaining time in large
/// type, the buttons (Start or Pause, Reset, and Skip break during a break),
/// the phase with its state and the count of the day, and the cycle.
final class FocusPanelView: NSView, WidgetPanelContent {
    private unowned let widget: FocusWidget
    private var subscription: AnyCancellable?

    static let clockFont = Theme.mono(34, .light)
    static let buttonFont = Theme.mono(11)
    static let statusFont = Theme.mono(11)
    static let noteFont = Theme.mono(10)
    static let buttonH: CGFloat = 22
    static let buttonGap: CGFloat = 6
    static let settingsLabel = "Open settings"

    private enum Control { case startPause, reset, skipBreak, openSettings }
    private struct Button { let control: Control; let label: String; let rect: NSRect; let enabled: Bool }
    private var buttons: [Button] = []
    private var hover: Control?
    private var trackingArea: NSTrackingArea?

    init(widget: FocusWidget) {
        self.widget = widget
        super.init(frame: .zero)
        subscription = widget.stateChanged.sink { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var clockH: CGFloat { ceil(Self.clockFont.boundingRectForFont.height) }
    private var statusH: CGFloat { ceil(Self.statusFont.boundingRectForFont.height) }
    private var noteH: CGFloat { ceil(Self.noteFont.boundingRectForFont.height) }

    private func noteLines(_ width: CGFloat) -> [String] {
        PanelDrawing.wrapped(FocusText.cycle(widget.cycle), width: width, font: Self.noteFont, maxLines: 3)
    }

    /// The notifications row is shown when macOS does not show FreeDesk's
    /// notifications.
    private var showsNotificationRow: Bool {
        [.denied, .unavailable].contains(widget.alerts.permission)
    }

    private var notificationRowH: CGFloat { showsNotificationRow ? Self.buttonH + 8 : 0 }

    func preferredHeight(width: CGFloat) -> CGFloat {
        buttonsY + Self.buttonH + 12 + (statusH + 4) * 2 + 4 + notificationRowH + CGFloat(noteLines(width).count) * (noteH + 2)
    }

    private var buttonsY: CGFloat { 4 + clockH + 8 }

    private func buttonWidth(_ label: String) -> CGFloat { ceil(PanelDrawing.width(label, Self.buttonFont)) + 20 }

    private func layoutButtons(y: CGFloat) -> [Button] {
        let s = widget.state
        var items: [(Control, String, Bool)] = [
            (.startPause, s.isRunning ? "Pause" : "Start", true),
            (.reset, "Reset", !s.isUntouched),
        ]
        if s.phase.isBreak { items.append((.skipBreak, "Skip break", true)) }
        let total = items.reduce(0) { $0 + buttonWidth($1.1) } + Self.buttonGap * CGFloat(items.count - 1)
        var x = floor((bounds.width - total) / 2)
        return items.map { control, label, enabled in
            let w = buttonWidth(label)
            defer { x += w + Self.buttonGap }
            return Button(control: control, label: label, rect: NSRect(x: x, y: y, width: w, height: Self.buttonH), enabled: enabled)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let s = widget.state
        PanelDrawing.centerText(widget.clockText, cx: w / 2, y: 4, Self.clockFont, widget.clockColor)

        buttons = layoutButtons(y: buttonsY)
        for b in buttons { drawButton(b, hover: hover == b.control && b.enabled) }
        var y = buttonsY + Self.buttonH + 12

        // "<Phase> · <state>", the phase name in ink; then the count.
        let status = NSMutableAttributedString(string: s.phase.name, attributes: [
            .font: Self.statusFont, .foregroundColor: Theme.ink])
        status.append(NSAttributedString(string: " · \(widget.statusText)", attributes: [
            .font: Self.statusFont, .foregroundColor: Theme.muted]))
        let ss = status.size()
        status.draw(at: NSPoint(x: max(0, (w - ss.width) / 2), y: y))
        y += statusH + 4
        PanelDrawing.centerText(FocusText.doneToday(s.done), cx: w / 2, y: y, Self.statusFont, Theme.muted)
        y += statusH + 8

        if showsNotificationRow {
            // Amber: phase ends give only the sound and the tile flash.
            let unavailable = widget.alerts.permission == .unavailable
            let text = unavailable ? "Notifications need FreeDesk.app" : "Notifications are off"
            let tw = ceil(PanelDrawing.width(text, Self.statusFont))
            if unavailable {
                PanelDrawing.centerText(text, cx: w / 2, y: y + (Self.buttonH - statusH) / 2, Self.statusFont, Theme.amber)
            } else {
                let bw = buttonWidth(Self.settingsLabel)
                let x0 = floor((w - tw - 8 - bw) / 2)
                PanelDrawing.text(text, NSPoint(x: x0, y: y + (Self.buttonH - statusH) / 2), Self.statusFont, Theme.amber)
                let b = Button(control: .openSettings, label: Self.settingsLabel,
                               rect: NSRect(x: x0 + tw + 8, y: y, width: bw, height: Self.buttonH), enabled: true)
                buttons.append(b)
                drawButton(b, hover: hover == .openSettings)
            }
            y += Self.buttonH + 8
        }

        for line in noteLines(w) {
            PanelDrawing.centerText(line, cx: w / 2, y: y, Self.noteFont, Theme.faint)
            y += noteH + 2
        }
    }

    private func drawButton(_ b: Button, hover: Bool) {
        let r = b.rect
        let fill = hover ? Theme.amber.withAlphaComponent(0.08) : NSColor(hex: 0x1b1b1b)
        fill.setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5); path.lineWidth = 1
        (hover ? Theme.amber : Theme.border2).setStroke(); path.stroke()
        let ink = b.enabled ? (hover ? Theme.amber : Theme.ink) : Theme.faint
        let a = NSAttributedString(string: b.label, attributes: [.font: Self.buttonFont, .foregroundColor: ink])
        let size = a.size()
        a.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseMoved(with e: NSEvent) { updateHover(convert(e.locationInWindow, from: nil)) }

    override func mouseExited(with e: NSEvent) {
        hover = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    private func updateHover(_ p: NSPoint) {
        let hit = buttons.first { $0.rect.contains(p) && $0.enabled }?.control
        if hit != hover {
            hover = hit
            needsDisplay = true
        }
        (hit != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let b = buttons.first(where: { $0.rect.contains(p) }), b.enabled else { return }
        MainActor.assumeIsolated {
            switch b.control {
            case .startPause: widget.startOrPause()
            case .reset: widget.reset()
            case .skipBreak: widget.skipBreak()
            case .openSettings: widget.alerts.openSettings()
            }
        }
        // The buttons change (Start or Pause, Skip break); the hover follows
        // the pointer at its current place.
        // The next draw lays the buttons out again; until then the hover
        // uses the control buttons at their new size.
        buttons = layoutButtons(y: buttonsY) + buttons.filter { $0.control == .openSettings }
        updateHover(p)
    }
}
