import AppKit
import Combine
import FreeDeskCore

/// The quick-note widget (W11): a text field in a panel above the Dock;
/// ⌘↩ adds the note to the queue file `quick-notes.jsonl` in FreeDesk's
/// support folder. The panel lists the queued notes, newest first, with
/// their time; the tile shows how many are queued.
///
/// FreeDesk is the only writer of the queue file. Another program (the
/// consumer that sorts the notes) marks notes as done in
/// `quick-notes-done.json`, which FreeDesk only reads; a note leaves the
/// panel when its id is in that file, and FreeDesk removes it from the
/// queue file 30 days after its done time. The format and the rules are in
/// `FreeDeskCore` (`QuickNoteQueue`, `QuickNoteStore`) and in
/// `docs/quick-note.md`.
///
/// Both files are watched, so a change by the consumer (or a hand edit)
/// shows at once. The text typed and not yet added stays while FreeDesk
/// runs, also when the panel closes.
///
/// `widgets.quickNote.enabled = false` removes the tile from every Dock
/// (`WidgetSettings.disabledWidgets`). The host makes this widget at start
/// (`WidgetRegistry.background`), so pruning runs also when no Dock shows
/// the tile.
///
/// With `FREEDESK_MOCK=1` the files are `quick-notes.mock.jsonl` and
/// `quick-notes-done.mock.json`, so the real queue is not touched.
@MainActor
final class QuickNoteWidget: BuiltInWidgetProvider {
    let id = BuiltInWidget.quickNote.rawValue
    static let tileWidth: CGFloat = 46
    /// The approved mock's panel size.
    static let panelSize = NSSize(width: 400, height: 330)
    /// How often the done times are checked for pruning while FreeDesk runs.
    static let pruneInterval: TimeInterval = 3600

    private(set) var store: QuickNoteStore?
    /// Queued notes that are not done, newest first.
    private(set) var pending: [QuickNote] = []
    /// Lines of the queue file that were skipped.
    private(set) var lineIssues: [QuickNoteLineIssue] = []
    /// The queue file cannot be read at all.
    private(set) var queueError: String?
    /// The done file exists and cannot be used; the last valid content
    /// stays in use.
    private(set) var doneError: String?
    /// The last add failed.
    private(set) var addError: String?
    /// Text typed in the panel and not added yet.
    var draft = ""
    /// The text field of the panel that is open or was open last. Its text
    /// is copied to `draft` when the next panel opens, because the field
    /// does not report every change (text inserted through the
    /// accessibility interface does not call `didChangeText`).
    weak var draftField: NSTextView?

    private var done: [String: QuickNoteDone] = [:]
    private var submission = QuickNoteSubmission()
    private var watchers: [FileWatcher] = []
    private nonisolated(unsafe) var pruneTimer: Timer?

    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when the list or a message changes; the open panel redraws.
    let changed = PassthroughSubject<Void, Never>()

    private lazy var face = QuickNoteTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    deinit { pruneTimer?.invalidate() }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        guard store == nil else { return }
        let folder = FreeDeskPaths.standard.supportDirectory
        let store = mock
            ? QuickNoteStore(queueURL: folder.appendingPathComponent("quick-notes.mock.jsonl"),
                             doneURL: folder.appendingPathComponent("quick-notes-done.mock.json"))
            : QuickNoteStore(folder: folder)
        self.store = store
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            freedeskLog("quick-note: cannot create \(folder.path): \(error.localizedDescription)")
        }
        for url in [store.queueURL, store.doneURL] {
            let w = FileWatcher(url: url, queue: .main) { [weak self] in
                MainActor.assumeIsolated { self?.reload() }
            }
            w.start()
            watchers.append(w)
        }
        let t = Timer(timeInterval: Self.pruneInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        pruneTimer = t
        reload()
    }

    func makePanel() -> WidgetPanelSource {
        if let field = draftField { draft = field.string }
        return QuickNotePanelSource(widget: self)
    }

    // MARK: Actions

    /// Adds `draft` to the queue. Returns true when the note is on disk;
    /// the draft is then cleared. After a failure the draft stays and the
    /// next ⌘↩ with the same text uses the same note id, so a note whose
    /// line reached the file is confirmed, not added twice.
    @discardableResult
    func addDraft() -> Bool {
        guard let store else { return false }
        let id = submission.id(for: draft)
        do {
            let note = try store.append(text: draft, id: id)
            freedeskLog("quick-note: queued note \(note.id) (\(note.text.count) characters)")
            submission.finished()
            draft = ""
            addError = nil
            reload()
            return true
        } catch QuickNoteStore.StoreError.text(.empty) {
            // ⌘↩ in an empty field does nothing.
            return false
        } catch QuickNoteStore.StoreError.notOnDisk(_, let reason) {
            addError = "Written, but not confirmed on disk (\(reason)). ⌘↩ again confirms it without adding a copy."
            freedeskLog("quick-note: note \(id): \(reason)")
            reload()
            return false
        } catch {
            addError = "Not added: \(error)"
            freedeskLog("quick-note: \(addError ?? "")")
            reload()
            return false
        }
    }

    /// Removes the note `id` from the queue (the panel's Remove, after its
    /// confirmation). The note is deleted from `quick-notes.jsonl`, so no
    /// consumer gets it. A failure shows in red in the panel.
    func removeNote(_ id: String) {
        guard let store else { return }
        do {
            let removed = try store.remove(id: id)
            if removed == 0 {
                addError = "Not removed: the note is no longer in \(QuickNoteQueue.queueFileName)."
                freedeskLog("quick-note: note \(id) to remove is not in the queue")
            } else {
                freedeskLog("quick-note: removed note \(id) from the queue (\(removed) line\(removed == 1 ? "" : "s"))")
                addError = nil
            }
        } catch {
            addError = "Not removed: \(error)"
            freedeskLog("quick-note: \(addError ?? "")")
        }
        reload()
    }

    // MARK: Files

    /// Reads both files, removes expired done notes from the queue file,
    /// and redraws.
    private func reload() {
        guard let store else { return }
        // A last line without a newline is the rest of a write that stopped
        // (FreeDesk is the only writer and is not writing now). Completing
        // it shows it: as a note when it is complete, else as an unreadable
        // line in amber. Its bytes stay in the file.
        do {
            if let tail = try store.repairTail() {
                freedeskLog("quick-note: completed an interrupted last line of \(store.queueURL.lastPathComponent) (\(tail.utf8.count) bytes)")
            }
        } catch {
            freedeskLog("quick-note: \(error)")
        }
        switch store.readDone() {
        case .missing:
            done = [:]
            doneError = nil
        case .valid(let d):
            done = d
            doneError = nil
        case .invalid(let message):
            if doneError != message { freedeskLog("quick-note: \(message); the last readable done list stays in use") }
            doneError = message
        }
        if doneError == nil {
            do {
                let removed = try store.prune(done: done)
                if removed > 0 { freedeskLog("quick-note: removed \(removed) done note(s) older than 30 days from the queue file") }
            } catch {
                freedeskLog("quick-note: cannot prune the queue file: \(error)")
            }
        }
        do {
            let contents = try store.readQueue()
            if contents.issues != lineIssues, !contents.issues.isEmpty {
                freedeskLog("quick-note: skipped lines in \(store.queueURL.lastPathComponent): "
                            + contents.issues.map(\.description).joined(separator: "; "))
            }
            lineIssues = contents.issues
            pending = QuickNoteQueue.pending(contents.notes, done: done)
            queueError = nil
        } catch {
            queueError = "\(error)"
        }
        publish()
    }

    private func publish() {
        tileSubject.send()
        changed.send()
    }

    // MARK: Display

    /// A problem with the files, for the panel and the tile: amber means
    /// FreeDesk works but one of its files needs a look.
    var problem: String? {
        if let queueError { return queueError }
        if let doneError { return "\(doneError); notes marked done before the error stay hidden" }
        if !lineIssues.isEmpty {
            let n = lineIssues.count
            return "\(n) line\(n == 1 ? "" : "s") of \(QuickNoteQueue.queueFileName) cannot be read and \(n == 1 ? "is" : "are") skipped "
                + "(\(lineIssues.prefix(3).map(\.description).joined(separator: "; ")))"
        }
        return nil
    }
}

/// The Dock tile, as in the approved mock: a note icon and `3 queued` (or
/// `note` when the queue is empty) below it. The icon is amber while one of
/// the files has a problem (the panel says which).
@MainActor
final class QuickNoteTileFace: TileFace {
    private unowned let widget: QuickNoteWidget

    init(widget: QuickNoteWidget) { self.widget = widget }

    var tileWidth: CGFloat { QuickNoteWidget.tileWidth }

    var toolTip: String? {
        let count = QuickNoteText.headerCount(pending: widget.pending.count)
        return widget.problem.map { "\(count)\n\($0)" } ?? count
    }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.surface.setFill(); shape.fill()
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? Theme.amber : Theme.border).setStroke()
        shape.stroke()

        let color = widget.problem == nil ? Theme.ink : Theme.amber
        if let image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Quick note")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) {
            let tinted = image.tinted(color)
            let s = tinted.size
            tinted.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - 2, width: s.width, height: s.height))
        }
        let font = Theme.mono(7)
        let text = PanelDrawing.truncate(QuickNoteText.tileLabel(pending: widget.pending.count), bounds.width - 4, font)
        let a = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: Theme.faint, .kern: 0.3])
        a.draw(at: NSPoint(x: bounds.midX - a.size().width / 2, y: 5))
    }
}

/// The panel's content for one opening.
@MainActor
final class QuickNotePanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    private unowned let widget: QuickNoteWidget
    var title: String { "Quick note" }
    var headerRight: String? { QuickNoteText.headerCount(pending: widget.pending.count) }
    var fixedSize: NSSize? { QuickNoteWidget.panelSize }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }
    private var subscription: AnyCancellable?

    init(widget: QuickNoteWidget) {
        self.widget = widget
        widgetId = widget.id
        view = QuickNotePanelView(widget: widget)
        // The header count changes with the list; the host draws the header
        // again when the panel's content is installed again.
        subscription = widget.changed.sink { [weak self] in self?.onViewReplaced?() }
    }

    func refresh() { (view as? QuickNotePanelView)?.reload() }
    func endReasonMode() {}
}
