import AppKit
import Combine
import FreeDeskCore

/// The state of one file-fed widget.
enum WidgetFileState: Equatable {
    /// The file does not exist (yet). The widget shows no notch page and its
    /// tile says "no data".
    case missing
    /// The file is usable.
    case valid(WidgetDocument, warnings: [ConfigIssue])
    /// The file cannot be shown; the tile and the panel show the first error.
    case invalid([ConfigIssue])

    var document: WidgetDocument? {
        if case .valid(let d, _) = self { return d }
        return nil
    }
}

/// The owner of every file-fed widget (`widgets.custom` in `config.json`).
///
/// - Watches each widget's file in `~/Library/Application Support/FreeDesk/
///   widgets/` and decodes it with `WidgetDecoder` on every change.
/// - Keeps each widget's outbox records (for the votes and opens a ranked
///   list shows before its producer reads them) and appends new records.
/// - Keeps the dismissals of "dismiss until changed" in
///   `widget-dismissals.json`.
/// - Runs configured actions: the command comes from `config.json`; the
///   widget file only names the action id.
///
/// Everything runs on the main thread. `changes` publishes the id of a widget
/// whose state, records, dismissals or item status changed.
@MainActor
final class WidgetLibrary {
    let paths: FreeDeskPaths
    private(set) var widgets: [CustomWidget] = []
    private(set) var actions: [ConfiguredAction] = []
    private(set) var states: [String: WidgetFileState] = [:]
    private(set) var records: [String: [OutboxRecord]] = [:]
    private(set) var dismissals = WidgetDismissals()
    private(set) var itemStatus: [String: [String: WidgetItemStatus]] = [:]
    /// A short message per widget that the panel header shows for a while
    /// (for example a vote that could not be saved).
    private(set) var notices: [String: String] = [:]
    /// The tag filter of each list widget (`tagFilter`). Kept while FreeDesk
    /// runs, so the notch page and the Dock panel show the same filter and
    /// a panel opens with the filter it had.
    private(set) var tagFilters: [String: String] = [:]

    let changes = PassthroughSubject<String, Never>()

    private var watchers: [String: FileWatcher] = [:]
    /// Files are read and decoded on this queue, never on the main thread.
    private let decodeQueue = DispatchQueue(label: "dev.freedesk.widgets.decode", qos: .userInitiated)
    /// The number of the latest read per widget; an older read's result is
    /// dropped when it arrives after a newer one.
    private var readGeneration: [String: Int] = [:]
    /// Documents given by `inject` (mock mode); files are not watched then.
    private var injected = false
    private var pruneTimer: Timer?
    private var staleTimer: Timer?

    private var dayObservers: [NSObjectProtocol] = []

    init(paths: FreeDeskPaths = .standard) {
        self.paths = paths
        // Date groups follow the clock: a new day, another time zone.
        dayObservers = [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.regroupLists() }
            }
        }
    }

    private func regroupLists(where included: (WidgetDocument) -> Bool = { _ in true }) {
        for (id, s) in states {
            if let d = s.document, case .list(let p)? = d.panel, p.groupsBySchedule, included(d) { changes.send(id) }
        }
    }

    // MARK: Configuration

    /// Mock and demo mode: the synthetic widgets take the date groups of
    /// `config.json`, so a change in Settings shows as in normal use.
    func applyDateGroups(of configured: [CustomWidget]) {
        guard injected else { return }
        for i in widgets.indices {
            guard let c = configured.first(where: { $0.id == widgets[i].id }), c.dateGroups != widgets[i].dateGroups else { continue }
            GroupFoldingStore.applyDefaults(c.id, c.dateGroups)
            widgets[i].dateGroups = c.dateGroups
            changes.send(c.id)
        }
    }

    /// Starts or updates the set of widgets. Watchers are kept for widgets
    /// whose id and file did not change.
    func configure(widgets: [CustomWidget], actions: [ConfiguredAction]) {
        self.actions = actions
        let old = Dictionary(self.widgets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.widgets = widgets
        guard !injected else { return }
        try? FileManager.default.createDirectory(at: paths.widgetsDirectory, withIntermediateDirectories: true)
        if dismissals == WidgetDismissals() { loadDismissals() }

        let ids = Set(widgets.map(\.id))
        for (id, w) in watchers where !ids.contains(id) {
            w.stop()
            watchers[id] = nil
            states[id] = nil
            records[id] = nil
        }
        for w in widgets {
            // Also at the start: the file can have changed while FreeDesk
            // did not run.
            GroupFoldingStore.applyDefaults(w.id, w.dateGroups)
            if let o = old[w.id], o.file == w.file, watchers[w.id] != nil {
                // Surfaces, the dismissal setting or the date groups changed.
                if o != w { changes.send(w.id) }
                continue
            }
            watchers[w.id]?.stop()
            let url = paths.widgetFile(w.file)
            let id = w.id
            let watcher = FileWatcher(url: url, queue: .main) { [weak self] in
                MainActor.assumeIsolated { self?.reload(id) }
            }
            watchers[w.id] = watcher
            watcher.start()
            records[w.id] = WidgetOutbox.read(paths.widgetOutbox(w.id))
            reload(w.id)
        }
        startTimers()
    }

    func widget(_ id: String) -> CustomWidget? { widgets.first { $0.id == id } }

    /// True in mock and demo mode: every list button is answered by the
    /// synthetic producer, so none is shown as not configured.
    var answersEveryAction: Bool { injected }

    /// Shows `documents` instead of files (`FREEDESK_MOCK=1`). Nothing is
    /// read from or written to the widgets folder afterwards.
    func inject(_ documents: [WidgetDocument], widgets: [CustomWidget]) {
        injected = true
        for w in watchers.values { w.stop() }
        watchers.removeAll()
        self.widgets = widgets
        for d in documents {
            states[d.id] = .valid(d, warnings: [])
            changes.send(d.id)
        }
    }

    /// Reads and decodes the widget's file on `decodeQueue`, then applies the
    /// result on the main thread.
    private func reload(_ id: String) {
        guard let w = widget(id) else { return }
        let url = paths.widgetFile(w.file)
        let generation = (readGeneration[id] ?? 0) + 1
        readGeneration[id] = generation
        decodeQueue.async { [weak self] in
            let state: WidgetFileState
            if FileManager.default.fileExists(atPath: url.path) {
                switch WidgetDecoder.load(contentsOf: url, expectedId: id) {
                case .valid(let d, let warnings): state = .valid(d, warnings: warnings)
                case .invalid(let errors): state = .invalid(errors)
                }
            } else {
                state = .missing
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.readGeneration[id] == generation, self.widget(id)?.file == w.file else { return }
                    self.apply(state, to: id)
                }
            }
        }
    }

    private func apply(_ state: WidgetFileState, to id: String) {
        guard state != states[id] else { return }
        let before = states[id]
        states[id] = state
        log(id, before: before, after: state)
        if case .valid(let d, _) = state, case .list(let p)? = d.panel,
           dismissals.prune(widget: id, listed: p, now: Date()) {
            saveDismissals()
        }
        changes.send(id)
    }

    private func log(_ id: String, before: WidgetFileState?, after: WidgetFileState) {
        switch after {
        case .missing:
            if before != nil, before != .missing { freedeskLog("widgets: \(id): file removed") }
        case .invalid(let errors):
            freedeskLog("widgets: \(id): file not usable: \(errors.first.map(\.description) ?? "")")
        case .valid(_, let warnings):
            if case .valid? = before {} else { freedeskLog("widgets: \(id): file loaded") }
            for w in warnings.prefix(3) { freedeskLog("widgets: \(id): warning: \(w)") }
        }
    }

    // MARK: Timers

    private func startTimers() {
        if pruneTimer == nil {
            pruneOutboxes()
            pruneTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pruneOutboxes() }
            }
        }
        if staleTimer == nil {
            // Tiles show the age of old data; ages change every minute.
            staleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for (id, s) in self.states where s.document?.staleAfter != nil { self.changes.send(id) }
                    // A deferral can end at any minute.
                    self.regroupLists { $0.staleAfter == nil }
                }
            }
        }
    }

    private func pruneOutboxes() {
        guard !injected else { return }
        for w in widgets {
            let url = paths.widgetOutbox(w.id)
            do {
                if try WidgetOutbox.prune(url, now: Date()) > 0 { records[w.id] = WidgetOutbox.read(url) }
            } catch {
                freedeskLog("widgets: \(w.id): outbox prune failed: \(error)")
            }
        }
    }

    // MARK: Outbox

    /// Appends `record` to the widget's outbox. The record counts (and shows)
    /// only after it was written; a failed write returns the message.
    @discardableResult
    func append(_ record: OutboxRecord) -> String? {
        if !injected {
            do {
                try WidgetOutbox.append(record, to: paths.widgetOutbox(record.widget))
            } catch {
                freedeskLog("widgets: \(record.widget): \(error)")
                changes.send(record.widget)
                return "\(error)"
            }
        }
        records[record.widget, default: []].append(record)
        changes.send(record.widget)
        return nil
    }

    /// Shows `text` in the widget's panel header for 8 seconds.
    func notify(_ id: String, _ text: String) {
        notices[id] = text
        changes.send(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.notices[id] == text else { return }
                self.notices[id] = nil
                self.changes.send(id)
            }
        }
    }

    // MARK: Ranked list

    /// The vote each item shows and the items opened.
    func rankedState(_ id: String, _ panel: RankedListPanel) -> (votes: [String: RankedVote], opened: Set<String>) {
        let r = records[id] ?? []
        return (RankedListOverlay.votes(panel, asOf: states[id]?.document?.asOf, records: r),
                RankedListOverlay.opened(panel, records: r))
    }

    /// Records a vote. Returns false when it could not be written; the
    /// panel then keeps the previous vote and its header says why.
    @discardableResult
    func vote(widget id: String, item: String, vote: Int, reason: String? = nil, note: String? = nil) -> Bool {
        let failure = append(OutboxRecord(at: Date(), widget: id, type: .vote, itemId: item, vote: vote, reason: reason, note: note))
        if let failure { notify(id, "vote not saved: \(failure)") }
        return failure == nil
    }

    func recordOpen(widget id: String, item: String, url: URL) {
        if let failure = append(OutboxRecord(at: Date(), widget: id, type: .open, itemId: item, url: url.absoluteString)) {
            notify(id, "open not saved: \(failure)")
        }
    }

    // MARK: List

    /// A filter tag was clicked: select it, or clear the filter when it was
    /// already selected.
    func toggleTagFilter(_ tag: String, widget id: String) {
        tagFilters[id] = ListPanel.toggledFilter(current: tagFilters[id], clicked: tag)
        changes.send(id)
    }

    /// The color of each row tag of a widget, from its `tagColors`.
    func tagColors(_ id: String) -> [String: NSColor] {
        var out: [String: NSColor] = [:]
        for t in widget(id)?.tagColors ?? [] {
            if let c = HexColor(hex: t.color) { out[t.tag] = CalendarStyle.color(c) }
        }
        return out
    }

    /// The list without the items dismissed until they change.
    func visibleList(_ id: String, _ panel: ListPanel) -> ListPanel {
        guard widget(id)?.dismissUntilChanged == true else { return panel }
        return dismissals.visible(panel, widget: id)
    }

    /// Runs a button of a list item. A dismissal (when asked and enabled)
    /// hides the item at once; when the outbox record or the configured
    /// command then fails, the dismissal is undone, so the item shows again
    /// with the failure.
    /// `fields`: the values of the button's inline editor after Save.
    func perform(_ action: WidgetItemAction, item: ListPanel.Item, widget id: String, fields: [String: String] = [:]) {
        let dismissEnabled = widget(id)?.dismissUntilChanged == true
        let resolved = WidgetActionResolver.resolve(action, itemId: item.id, itemVersion: item.version, configured: actions,
                                                    fields: fields, localList: widget(id)?.source == .localList)
        let dismisses = dismissEnabled && (action.dismiss || resolved == .dismissOnly)
        if dismisses {
            dismissals.dismiss(widget: id, item: item.id, at: Date())
            saveDismissals()
            changes.send(id)
        }
        if injected {
            if !dismisses { answerInjected(action, item: item, widget: id) }
            return
        }
        let failed: (String) -> Void = { [weak self] message in
            guard let self else { return }
            if dismisses { self.undoDismissal(id, item.id) }
            self.setStatus(id, item.id, .failed(message), clearAfter: 8)
        }
        switch resolved {
        case .dismissOnly:
            break
        case .outbox:
            if let failure = append(OutboxRecord(at: Date(), widget: id, type: .action, itemId: item.id, itemVersion: item.version,
                                                 actionId: action.id, label: action.label)) {
                failed("\(action.label) not saved: \(failure)")
            }
        case .notConfigured(let actionId):
            failed("\"\(actionId)\" is not defined in config.json")
        case .missingField(let key):
            failed("\(action.label): the command of \"\(action.id)\" in config.json uses {field:\(key)}, which this button's editor does not have")
        case .command(let argv):
            run(argv, label: action.label, widget: id, item: item.id, onFailure: failed)
        case .localList(let a):
            guard let handler = localListHandler else { return failed("\(action.label): the list is not available") }
            if let message = handler(a, item, id, fields) { failed("\(action.label) failed: \(message)") }
        }
    }

    /// Answers the buttons of local lists (`LocalListCenter`). Returns a
    /// failure message, or nil.
    var localListHandler: ((LocalListAction, ListPanel.Item, String, [String: String]) -> String?)?

    /// Mock and demo mode: no command runs and no outbox is written. The
    /// item shows the button as running for a moment, then the synthetic
    /// producer's answer replaces the document (`MockWidgets.answer`).
    private func answerInjected(_ action: WidgetItemAction, item: ListPanel.Item, widget id: String) {
        setStatus(id, item.id, .running(actionLabel: action.label))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.itemStatus[id]?[item.id] = nil
                // An edit keeps the item: the synthetic producer does not
                // store the edited values.
                if action.edit == nil, case .valid(let document, _) = self.states[id],
                   let next = MockWidgets.answer(document, removing: item.id) {
                    self.states[id] = .valid(next, warnings: [])
                }
                self.changes.send(id)
            }
        }
    }

    private func undoDismissal(_ widget: String, _ item: String) {
        dismissals.undo(widget: widget, item: item)
        saveDismissals()
        changes.send(widget)
    }

    private func setStatus(_ widget: String, _ item: String, _ status: WidgetItemStatus?, clearAfter: TimeInterval? = nil) {
        itemStatus[widget, default: [:]][item] = status
        changes.send(widget)
        guard let clearAfter, let status else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + clearAfter) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.itemStatus[widget]?[item] == status else { return }
                self.setStatus(widget, item, nil)
            }
        }
    }

    /// Runs a configured command without a shell, with a time limit
    /// (`CommandRunner`). Output goes to FreeDesk's log; a failure shows on
    /// the item for 8 seconds.
    private func run(_ argv: [String], label: String, widget id: String, item: String,
                     onFailure: @escaping (String) -> Void) {
        guard !injected else {
            onFailure("mock mode: \(argv.joined(separator: " ")) not run")
            return
        }
        let home = NSHomeDirectory()
        let search = CommandLocator.searchPath(environmentPath: ProcessInfo.processInfo.environment["PATH"], home: home)
        guard let program = CommandLocator.locate(argv[0], searchPath: search, home: home) else {
            onFailure("\(label): program \(argv[0]) not found")
            return
        }
        setStatus(id, item, .running(actionLabel: label))
        freedeskLog("widgets: \(id): running \(label) for item \(item)")
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = search.joined(separator: ":")
        CommandRunner.run(program: program, arguments: Array(argv.dropFirst()), environment: env,
                          timeout: 30) { [weak self] outcome in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch outcome {
                case .success(let output):
                    if !output.isEmpty { freedeskLog("widgets: output: \(output.prefix(500))") }
                    freedeskLog("widgets: \(id): \(label) for item \(item) done")
                    self.setStatus(id, item, nil)
                case .failure(let message):
                    freedeskLog("widgets: \(id): \(label) for item \(item) failed: \(message)")
                    onFailure("\(label) failed: \(message)")
                }
            }
        }
    }

    // MARK: Dismissals file

    private func loadDismissals() {
        guard let data = FileManager.default.contents(atPath: paths.widgetDismissals.path) else { return }
        dismissals = WidgetDismissals.decode(data)
    }

    private func saveDismissals() {
        guard !injected else { return }
        let url = paths.widgetDismissals
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try dismissals.encoded().write(to: temp)
            guard rename(temp.path, url.path) == 0 else {
                try? FileManager.default.removeItem(at: temp)
                freedeskLog("widgets: cannot replace \(url.lastPathComponent): \(String(cString: strerror(errno)))")
                return
            }
        } catch {
            freedeskLog("widgets: cannot write \(url.lastPathComponent): \(error)")
        }
    }
}
