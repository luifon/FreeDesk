import AppKit
import AVFoundation
import Combine
import FreeDeskCore

/// The quick-actions widget (W7): one button per `quickActions` entry of
/// `config.json`, in that order, each with its SF Symbols icon and label.
///
/// - A built-in action calls the part that owns it: dictation and mic mute
///   through `ControlsCenter` (W8), focus start through
///   `FocusWidget.start()` (W4), workspace switch and save layout through
///   the `WorkspaceManager` (P5).
/// - A program, a shell command line (`/bin/sh -c`) or a shortcut
///   (`/usr/bin/shortcuts run <name>`) runs through `CommandRunner` with the
///   button's time limit. The output goes to FreeDesk's log; the first line
///   shows on the button's result line. A program that is running cannot be
///   started a second time.
///
/// The panel shows each button's state (running, result, failure) and the
/// last result in a line under the buttons. A failure that arrives while the
/// panel is closed turns the tile red until the panel opens. The rules are
/// in `FreeDeskCore` (`QuickActionResolver`, `QuickActionBoard`).
///
/// With `FREEDESK_MOCK=1` the widget shows synthetic buttons and runs
/// nothing; a click shows a synthetic result.
@MainActor
final class QuickActionsWidget: BuiltInWidgetProvider, HostAwareWidget {
    let id = BuiltInWidget.actions.rawValue
    static let panelWidth: CGFloat = 300
    /// The mock's panel height; more buttons make the panel taller.
    static let minPanelHeight: CGFloat = 220

    weak var host: WidgetHost?
    private(set) var board = QuickActionBoard()
    private var mock = false
    /// The body of the panel that opened last. The panel is open while
    /// this view is in a visible window.
    private weak var panelView: NSView?
    private var panelOpen: Bool { panelView?.window?.isVisible == true }
    private var workspaces: [Workspace] = []

    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when a button's state changes; the open panel redraws.
    let stateChanged = PassthroughSubject<Void, Never>()
    /// Publishes when the number of buttons changes; the panel's height
    /// changes with it.
    let heightChanged = PassthroughSubject<Void, Never>()
    private var controlsSubscription: AnyCancellable?
    private var workspaceSubscription: AnyCancellable?
    private nonisolated(unsafe) var expiryTimer: Timer?

    private lazy var face = QuickActionsTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        // The dictation and mute state of the controls part (W8) marks the
        // dictation and mic-mute buttons.
        controlsSubscription = ControlsCenter.shared.changed.sink { [weak self] in
            MainActor.assumeIsolated {
                self?.followDictation()
                self?.changed()
            }
        }
    }

    deinit { expiryTimer?.invalidate() }

    private var workspaceManager: WorkspaceManager? { DockRuntime.shared.workspaces }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        self.mock = mock
        workspaces = config.workspaces
        let before = board.actions.count
        board.configure(mock ? Self.mockActions : config.quickActions)
        if workspaceSubscription == nil, let manager = workspaceManager {
            workspaceSubscription = manager.changed.sink { [weak self] in self?.changed() }
        }
        changed()
        if board.actions.count != before { heightChanged.send() }
    }

    func makePanel() -> WidgetPanelSource {
        board.markSeen()
        tileSubject.send()
        let source = QuickActionsPanelSource(widget: self)
        panelView = source.view
        return source
    }

    private func changed() {
        tileSubject.send()
        stateChanged.send()
        scheduleExpiry()
    }

    /// Redraws when the next shown result expires.
    private func scheduleExpiry() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard let at = board.nextExpiry(after: Date()) else { return }
        let t = Timer(fire: at.addingTimeInterval(0.05), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
        RunLoop.main.add(t, forMode: .common)
        expiryTimer = t
    }

    // MARK: Button state for drawing

    enum Marker: Equatable {
        case none
        case running
        case done
        case failed
        /// A dictation button whose language records now.
        case recording
        /// The mic-mute button while the microphones are muted.
        case muted
    }

    /// The state a button shows: a live state of the controls part first
    /// (recording, muted), then the button's own status.
    func marker(_ index: Int, at now: Date) -> Marker {
        guard board.actions.indices.contains(index) else { return .none }
        let action = board.actions[index]
        if !mock, case .builtIn(let raw) = action.action, let b = BuiltInQuickAction(rawValue: raw) {
            let controls = ControlsCenter.shared
            let phase = controls.dictationPhase
            switch b {
            case .dictatePt where phase.isRecording && phase.language == .pt: return .recording
            case .dictateEn where phase.isRecording && phase.language == .en: return .recording
            case .micMute where controls.micMuted: return .muted
            default: break
            }
        }
        switch board.status(index, at: now) {
        case .idle: return .none
        case .running: return .running
        case .done: return .done
        case .failed: return .failed
        }
    }

    var hasUnseenFailure: Bool { board.showsUnseenFailure(at: Date()) }

    /// True for the built-in actions `dictate-pt` and `dictate-en`.
    func isDictation(_ index: Int) -> Bool {
        guard !mock, board.actions.indices.contains(index), case .builtIn(let raw) = board.actions[index].action else { return false }
        return raw == BuiltInQuickAction.dictatePt.rawValue || raw == BuiltInQuickAction.dictateEn.rawValue
    }

    /// True for the actions that give another window keyboard focus
    /// (dictation, `dock-settings`): the panel closes first.
    func closesPanelFirst(_ index: Int) -> Bool {
        guard !mock, board.actions.indices.contains(index), case .builtIn(let raw) = board.actions[index].action else { return false }
        return isDictation(index) || raw == BuiltInQuickAction.dockSettings.rawValue
    }

    // MARK: Running a button

    func run(_ index: Int) {
        guard board.actions.indices.contains(index) else { return }
        let action = board.actions[index]
        guard let run = board.begin(index, at: Date()) else { return }
        changed()
        if mock {
            finish(run, action, Self.mockOutcome(action))
            return
        }
        let home = NSHomeDirectory()
        let search = CommandLocator.searchPath(environmentPath: ProcessInfo.processInfo.environment["PATH"], home: home)
        let step = QuickActionResolver.step(for: action, searchPath: search, home: home)
        freedeskLog("quick actions: \(action.label): runs \(QuickActionText.describe(step))")
        switch step {
        case .unavailable(let why):
            finish(run, action, .failed(why))
        case .builtIn(let b, let workspace):
            runBuiltIn(b, workspace: workspace, run: run, action: action)
        case .process(let program, let arguments, let timeout):
            // Only the variables of `QuickActionEnvironment`, the search
            // path, and the home folder as working directory.
            let env = QuickActionEnvironment.make(from: ProcessInfo.processInfo.environment, searchPath: search, home: home)
            CommandRunner.run(program: program, arguments: arguments, environment: env, timeout: TimeInterval(timeout),
                              options: CommandRunner.Options(workingDirectory: home)) { [weak self] outcome in
                MainActor.assumeIsolated {
                    if case .success(let output) = outcome, !output.isEmpty {
                        freedeskLog("quick actions: \(action.label): output: \(QuickActionText.logOutput(output))")
                    }
                    var result = QuickActionOutcome(outcome)
                    if program == QuickActionResolver.shortcuts, case .failed(let message) = result {
                        result = .failed(QuickActionText.shortcutsFailure(message))
                    }
                    self?.finish(run, action, result)
                }
            }
        }
    }

    private func log(_ action: QuickAction, _ outcome: QuickActionOutcome) {
        switch outcome {
        case .done(let text): freedeskLog("quick actions: \(action.label): done: \(text)")
        case .failed(let text): freedeskLog("quick actions: \(action.label): failed: \(text)")
        }
    }

    private func finish(_ run: QuickActionRunID, _ action: QuickAction, _ outcome: QuickActionOutcome) {
        log(action, outcome)
        board.finish(run, outcome: outcome, at: Date(), panelOpen: panelOpen)
        changed()
    }

    private func runBuiltIn(_ b: BuiltInQuickAction, workspace: String?, run: QuickActionRunID, action: QuickAction) {
        switch b {
        case .dictatePt, .dictateEn:
            dictate(b == .dictatePt ? .pt : .en, run: run, action: action)
        case .micMute:
            let controls = ControlsCenter.shared
            controls.toggleMicMute()
            if let notice = controls.micNoticeVisible() {
                finish(run, action, notice.isError ? .failed(notice.text) : .done(notice.text))
            } else {
                finish(run, action, .done(controls.micMuted ? "microphone muted" : "microphone on"))
            }
        case .focusStart:
            guard let focus = host?.builtIn(BuiltInWidget.focus.rawValue) as? FocusWidget else {
                return finish(run, action, .failed("the focus timer is not available"))
            }
            if focus.state.isRunning {
                return finish(run, action, .done("\(focus.state.phase.name) already \(focus.statusText)"))
            }
            focus.start()
            finish(run, action, focus.state.isRunning
                   ? .done("\(focus.state.phase.name) \(focus.statusText)")
                   : .failed("the focus timer did not start"))
        case .switchWorkspace:
            guard let manager = workspaceManager else {
                return finish(run, action, .failed("workspaces are off (no FreeDesk Dock)"))
            }
            let ids = manager.workspaces.map(\.id)
            guard let target = QuickActionResolver.workspaceTarget(workspace, active: manager.activeId, workspaces: ids) else {
                return finish(run, action, .failed(workspace.map { "no workspace \"\($0)\"" } ?? "there is no other workspace"))
            }
            let name = manager.workspaces.first { $0.id == target }?.name ?? target
            // The button runs until the workspace manager reports the end
            // of the switch.
            manager.switchTo(target, source: "quick action") { [weak self] result in
                self?.finish(run, action, QuickActionWorkspaceText.outcome(result, name: name))
            }
        case .saveLayout:
            guard let manager = workspaceManager else {
                return finish(run, action, .failed("workspaces are off (no FreeDesk Dock)"))
            }
            manager.saveLayout(workspace: manager.activeId) { [weak self] message in
                let ok = message.hasPrefix("Saved")
                self?.finish(run, action, ok ? .done(message) : .failed(message))
            }
        case .dockSettings:
            finish(run, action, DockRuntime.shared.showSettings(.dock)
                   ? .done("Settings opened") : .failed("Settings cannot be opened yet"))
        }
    }

    // MARK: Dictation

    /// Dictations that a button started or stopped and whose end is not
    /// known yet (`QuickActionDictationWatch`).
    private var dictationWatches: [QuickActionDictationWatch] = []
    /// A start that shows no change and no notice after this long failed.
    static let dictationStartLimit: TimeInterval = 5

    /// The same as the dictation key: start, or stop the recording that
    /// runs. The button runs until the recording started, or until the
    /// transcript was pasted or kept; a later failure of the recorder shows
    /// on the button too.
    private func dictate(_ language: DictationLanguage, run: QuickActionRunID, action: QuickAction) {
        let controls = ControlsCenter.shared
        guard controls.commandConfigured else {
            return finish(run, action, .failed("dictation is off: set the command in Settings › Dictation"))
        }
        let before = controls.dictationPhase
        let now = Date()
        if before.isTranscribing {
            return finish(run, action, QuickActionDictationWatch.busyOutcome(before))
        }
        if before.isRecording, let i = dictationWatches.firstIndex(where: { $0.stage == .recording }) {
            dictationWatches[i].stopClicked(run: run, at: now)
        } else if let w = QuickActionDictationWatch(action: action, language: language, before: before, run: run, at: now) {
            dictationWatches.removeAll { $0.action == action }
            dictationWatches.append(w)
        }
        controls.toggleDictation(language)
        followDictation()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dictationStartLimit + 0.1) { [weak self] in
            MainActor.assumeIsolated { self?.followDictation() }
        }
    }

    /// Reads the dictation state after each change of the controls widget.
    private func followDictation() {
        guard !dictationWatches.isEmpty else { return }
        let controls = ControlsCenter.shared
        let now = Date()
        let permissionPending = AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        var kept: [QuickActionDictationWatch] = []
        for var w in dictationWatches {
            let step = w.step(phase: controls.dictationPhase, notice: controls.dictationNotice(now: now), now: now,
                              startLimit: Self.dictationStartLimit, permissionPending: permissionPending)
            if let outcome = step.outcome {
                if let run = step.run {
                    finish(run, w.action, outcome)
                } else {
                    log(w.action, outcome)
                    board.record(w.action, outcome: outcome, at: now, panelOpen: panelOpen)
                }
            }
            if step.keep { kept.append(w) }
        }
        dictationWatches = kept
    }

    // MARK: Mock mode

    /// Synthetic buttons: one of each kind, as in the approved mock.
    static let mockActions: [QuickAction] = [
        QuickAction(label: "Dictate pt", icon: "mic", action: .builtIn(BuiltInQuickAction.dictatePt.rawValue)),
        QuickAction(label: "Dictate en", icon: "mic", action: .builtIn(BuiltInQuickAction.dictateEn.rawValue)),
        QuickAction(label: "Start focus", icon: "timer", action: .builtIn(BuiltInQuickAction.focusStart.rawValue)),
        QuickAction(label: "Run backup", icon: "gearshape", action: .command(["example-backup"])),
        QuickAction(label: "Example shortcut", icon: "bolt", action: .shortcut("Example")),
        QuickAction(label: "Failing command", icon: "xmark.octagon", action: .shell("exit 3")),
    ]

    static func mockOutcome(_ action: QuickAction) -> QuickActionOutcome {
        if case .shell = action.action { return .failed("exit status 3 (mock mode: not run)") }
        return .done("mock mode: not run")
    }
}

/// The Dock tile, as the approved mock's icon tile: a bolt and "actions".
/// The bolt is amber while a button runs; the tile is red when a button
/// failed while the panel was closed, until the panel opens.
@MainActor
final class QuickActionsTileFace: TileFace {
    private unowned let widget: QuickActionsWidget
    init(widget: QuickActionsWidget) { self.widget = widget }

    var tileWidth: CGFloat { 46 }

    var toolTip: String? {
        let now = Date()
        var lines = widget.board.actions.map(\.label)
        if lines.isEmpty { lines = ["No buttons; add them in Settings › Quick actions"] }
        if let r = widget.board.resultLine(at: now) { lines.append(r.text) }
        return "Quick actions\n" + lines.joined(separator: "\n")
    }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let failed = widget.hasUnseenFailure
        let running = widget.board.anyRunning
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        if failed { Theme.down.withAlphaComponent(0.25).setFill(); shape.fill() }
        shape.lineWidth = open || failed ? 2 : 1
        (failed ? Theme.down : open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let color: NSColor = failed ? NSColor(hex: 0xff7b6e) : running ? Theme.amber : Theme.ink
        if let image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Quick actions")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) {
            let tinted = image.tinted(color)
            let s = tinted.size
            tinted.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - 2, width: s.width, height: s.height))
        }
        let font = Theme.mono(7)
        let label = failed ? "failed" : running ? "running" : "actions"
        let a = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: failed ? NSColor(hex: 0xff7b6e) : Theme.faint,
                                                               .kern: 0.3])
        a.draw(at: NSPoint(x: bounds.midX - a.size().width / 2, y: 5))
    }
}

/// The panel's content for one opening.
@MainActor
final class QuickActionsPanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    var title: String { "Quick actions" }
    var headerRight: String? { nil }
    var fixedSize: NSSize? {
        let bodyW = QuickActionsWidget.panelWidth - PanelChromeView.padX * 2
        let wanted = PanelDrawing.dockHeaderHeight + PanelChromeView.padTop
            + view.preferredHeight(width: bodyW) + PanelChromeView.padBottom
        return NSSize(width: QuickActionsWidget.panelWidth, height: max(QuickActionsWidget.minPanelHeight, ceil(wanted)))
    }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }
    private var subscription: AnyCancellable?

    init(widget: QuickActionsWidget) {
        widgetId = widget.id
        let body = QuickActionsPanelView(widget: widget)
        view = body
        body.closePanel = { [weak self] in self?.onOpenedURL?() }
        subscription = widget.heightChanged.sink { [weak self] in self?.onViewReplaced?() }
    }

    func refresh() { view.needsDisplay = true }
    func endReasonMode() {}
}

/// The panel body, as the approved mock: the buttons in two columns, then
/// the line with the last result, then the note about Settings.
///
/// Each button has its icon and label; its border and a second line show
/// its state: amber "running", green "done", red "failed", red "recording"
/// (a dictation button whose language records now) and red "muted" (the
/// mic-mute button while the microphones are muted).
final class QuickActionsPanelView: NSView, WidgetPanelContent {
    private unowned let widget: QuickActionsWidget
    private var subscription: AnyCancellable?
    private var rects: [NSRect] = []
    private var hover: Int?
    private var trackingArea: NSTrackingArea?
    /// Closes the panel; the app that had keyboard focus before it opened
    /// gets focus back.
    var closePanel: (() -> Void)?

    static let labelFont = Theme.mono(11)
    static let stateFont = Theme.mono(9)
    static let resultFont = Theme.mono(10.5)
    static let noteFont = Theme.mono(10)
    static let buttonH: CGFloat = 40
    static let gap: CGFloat = 6
    static let note = "Every button is set in Settings › Quick actions: a built-in action, your own command, or an Apple Shortcuts shortcut, each with its icon and label."
    static let empty = "No buttons yet."

    init(widget: QuickActionsWidget) {
        self.widget = widget
        super.init(frame: .zero)
        subscription = widget.stateChanged.sink { [weak self] in
            guard let self else { return }
            self.needsDisplay = true
            // A running button cannot be clicked; the cursor follows.
            if let w = self.window {
                self.updateHover(self.convert(w.mouseLocationOutsideOfEventStream, from: nil))
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var count: Int { MainActor.assumeIsolated { widget.board.actions.count } }
    private var rows: Int { max(1, (count + 1) / 2) }
    private var gridH: CGFloat { count == 0 ? 20 : CGFloat(rows) * Self.buttonH + CGFloat(rows - 1) * Self.gap }

    private func resultLines(_ width: CGFloat) -> (lines: [String], failed: Bool) {
        guard let r = MainActor.assumeIsolated({ widget.board.resultLine(at: Date()) }) else { return ([], false) }
        return (PanelDrawing.wrapped(r.text, width: width, font: Self.resultFont, maxLines: Self.resultLineCount), r.failed)
    }

    private func noteLines(_ width: CGFloat) -> [String] {
        PanelDrawing.wrapped(Self.note, width: width, font: Self.noteFont, maxLines: 4)
    }

    /// The result line has a fixed place of two lines, so the buttons do
    /// not move when a result appears or expires.
    static let resultLineCount = 2

    func preferredHeight(width: CGFloat) -> CGFloat {
        2 + gridH + 10 + CGFloat(Self.resultLineCount) * 15 + 6 + CGFloat(noteLines(width).count) * 14
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let now = Date()
        let actions = MainActor.assumeIsolated { widget.board.actions }
        let colW = floor((w - Self.gap) / 2)
        rects = []
        var y: CGFloat = 2
        if actions.isEmpty {
            PanelDrawing.text(Self.empty, NSPoint(x: 0, y: y), Self.labelFont, Theme.muted)
        }
        for (i, action) in actions.enumerated() {
            let col = CGFloat(i % 2), row = CGFloat(i / 2)
            let r = NSRect(x: col * (colW + Self.gap), y: y + row * (Self.buttonH + Self.gap), width: colW, height: Self.buttonH)
            rects.append(r)
            let marker = MainActor.assumeIsolated { widget.marker(i, at: now) }
            drawButton(action, marker: marker, in: r, hover: hover == i)
        }
        y += gridH + 10

        let result = resultLines(w)
        for (i, line) in result.lines.enumerated() {
            PanelDrawing.text(line, NSPoint(x: 0, y: y + CGFloat(i) * 15), Self.resultFont,
                              result.failed ? NSColor(hex: 0xff7b6e) : Theme.muted)
        }
        y += CGFloat(Self.resultLineCount) * 15 + 6
        for line in noteLines(w) {
            PanelDrawing.text(line, NSPoint(x: 0, y: y), Self.noteFont, Theme.faint)
            y += 14
        }
    }

    private static func color(_ m: QuickActionsWidget.Marker) -> NSColor? {
        switch m {
        case .none: return nil
        case .running: return Theme.amber
        case .done: return NSColor(hex: 0x73e9ac)
        case .failed, .recording, .muted: return NSColor(hex: 0xff7b6e)
        }
    }

    private static func stateText(_ m: QuickActionsWidget.Marker) -> String? {
        switch m {
        case .none: return nil
        case .running: return "running…"
        case .done: return "done"
        case .failed: return "failed"
        case .recording: return "recording"
        case .muted: return "muted"
        }
    }

    private func drawButton(_ action: QuickAction, marker: QuickActionsWidget.Marker, in r: NSRect, hover: Bool) {
        let stateColor = Self.color(marker)
        let fill = hover ? Theme.amber.withAlphaComponent(0.08) : NSColor(hex: 0x1b1b1b)
        fill.setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        path.lineWidth = 1
        (hover ? Theme.amber : stateColor ?? Theme.border2).setStroke(); path.stroke()

        let ink = hover ? Theme.amber : Theme.ink
        var x = r.minX + 10
        let iconName = NSImage(systemSymbolName: action.icon, accessibilityDescription: nil) != nil
            ? action.icon : "questionmark.square.dashed"
        if let image = NSImage(systemSymbolName: iconName, accessibilityDescription: action.label)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular)) {
            let tinted = image.tinted(stateColor ?? ink)
            let s = tinted.size
            tinted.draw(in: NSRect(x: x + (16 - s.width) / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
        }
        x += 22
        let textW = r.maxX - 8 - x
        let label = PanelDrawing.truncate(action.label, textW, Self.labelFont)
        let labelH = ceil(Self.labelFont.boundingRectForFont.height)
        if let state = Self.stateText(marker), let stateColor {
            let stateH = ceil(Self.stateFont.boundingRectForFont.height)
            let top = r.midY - (labelH + stateH) / 2
            PanelDrawing.text(label, NSPoint(x: x, y: top), Self.labelFont, ink)
            PanelDrawing.text(PanelDrawing.truncate(state, textW, Self.stateFont), NSPoint(x: x, y: top + labelH),
                              Self.stateFont, stateColor)
        } else {
            PanelDrawing.text(label, NSPoint(x: x, y: r.midY - labelH / 2), Self.labelFont, ink)
        }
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

    /// A running button shows no hover and the arrow cursor: a click on it
    /// does nothing.
    private func updateHover(_ p: NSPoint) {
        let hit = rects.firstIndex { $0.contains(p) }.flatMap { i in
            MainActor.assumeIsolated { widget.board.isRunning(i) } ? nil : i
        }
        if hit != hover {
            hover = hit
            needsDisplay = true
        }
        guard bounds.contains(p) else { return }
        (hit != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = rects.firstIndex(where: { $0.contains(p) }) else { return }
        MainActor.assumeIsolated {
            // The open panel has keyboard focus. A dictation pastes into the
            // focused field, so the panel closes first and the earlier app
            // gets focus back, as with the controls widget's pt / en buttons.
            if widget.closesPanelFirst(i) {
                closePanel?()
                DispatchQueue.main.async { [widget] in MainActor.assumeIsolated { widget.run(i) } }
                return
            }
            widget.run(i)
        }
        updateHover(p)
        needsDisplay = true
    }
}
