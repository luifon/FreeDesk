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

    let changes = PassthroughSubject<String, Never>()

    private var watchers: [String: FileWatcher] = [:]
    /// Documents given by `inject` (mock mode); files are not watched then.
    private var injected = false
    private var pruneTimer: Timer?
    private var staleTimer: Timer?

    init(paths: FreeDeskPaths = .standard) {
        self.paths = paths
    }

    // MARK: Configuration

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
            if let o = old[w.id], o.file == w.file, watchers[w.id] != nil {
                if o != w { changes.send(w.id) }   // surfaces or dismissal setting changed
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

    private func reload(_ id: String) {
        guard let w = widget(id) else { return }
        let url = paths.widgetFile(w.file)
        let state: WidgetFileState
        if FileManager.default.fileExists(atPath: url.path) {
            switch WidgetDecoder.load(contentsOf: url, expectedId: id) {
            case .valid(let d, let warnings): state = .valid(d, warnings: warnings)
            case .invalid(let errors): state = .invalid(errors)
            }
        } else {
            state = .missing
        }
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

    /// Appends `record` to the widget's outbox and keeps it in memory.
    @discardableResult
    func append(_ record: OutboxRecord) -> Bool {
        records[record.widget, default: []].append(record)
        defer { changes.send(record.widget) }
        guard !injected else { return true }
        do {
            try WidgetOutbox.append(record, to: paths.widgetOutbox(record.widget))
            return true
        } catch {
            freedeskLog("widgets: \(record.widget): \(error)")
            return false
        }
    }

    // MARK: Ranked list

    /// The vote each item shows and the items opened.
    func rankedState(_ id: String, _ panel: RankedListPanel) -> (votes: [String: RankedVote], opened: Set<String>) {
        let r = records[id] ?? []
        return (RankedListOverlay.votes(panel, asOf: states[id]?.document?.asOf, records: r),
                RankedListOverlay.opened(panel, records: r))
    }

    func vote(widget id: String, item: String, vote: Int, reason: String? = nil, note: String? = nil) {
        append(OutboxRecord(at: Date(), widget: id, type: .vote, itemId: item, vote: vote, reason: reason, note: note))
    }

    func recordOpen(widget id: String, item: String, url: URL) {
        append(OutboxRecord(at: Date(), widget: id, type: .open, itemId: item, url: url.absoluteString))
    }

    // MARK: List

    /// The list without the items dismissed until they change.
    func visibleList(_ id: String, _ panel: ListPanel) -> ListPanel {
        guard widget(id)?.dismissUntilChanged == true else { return panel }
        return dismissals.visible(panel, widget: id)
    }

    /// Runs a button of a list item: records the dismissal (when asked and
    /// enabled), then the outbox record or the configured command.
    func perform(_ action: WidgetItemAction, item: ListPanel.Item, widget id: String) {
        let dismissEnabled = widget(id)?.dismissUntilChanged == true
        let resolved = WidgetActionResolver.resolve(action, itemId: item.id, itemVersion: item.version, configured: actions)
        if dismissEnabled && (action.dismiss || resolved == .dismissOnly) {
            dismissals.dismiss(widget: id, item: item.id, at: Date())
            saveDismissals()
            changes.send(id)
        }
        switch resolved {
        case .dismissOnly:
            break
        case .outbox:
            append(OutboxRecord(at: Date(), widget: id, type: .action, itemId: item.id, itemVersion: item.version,
                                actionId: action.id, label: action.label))
        case .notConfigured(let actionId):
            setStatus(id, item.id, .failed("\"\(actionId)\" is not defined in config.json"), clearAfter: 8)
        case .command(let argv):
            run(argv, label: action.label, widget: id, item: item.id)
        }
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

    /// Runs a configured command without a shell, with a time limit. Output
    /// goes to FreeDesk's log; a failure shows on the item for 8 seconds.
    private func run(_ argv: [String], label: String, widget id: String, item: String) {
        guard !injected else {
            setStatus(id, item, .failed("mock mode: \(argv.joined(separator: " ")) not run"), clearAfter: 8)
            return
        }
        let home = NSHomeDirectory()
        let search = CommandLocator.searchPath(environmentPath: ProcessInfo.processInfo.environment["PATH"], home: home)
        guard let program = CommandLocator.locate(argv[0], searchPath: search, home: home) else {
            setStatus(id, item, .failed("\(label): program \(argv[0]) not found"), clearAfter: 8)
            return
        }
        setStatus(id, item, .running(actionLabel: label))
        freedeskLog("widgets: \(id): running \(label) for item \(item)")
        CommandRunner.run(program: program, arguments: Array(argv.dropFirst()), path: search.joined(separator: ":"),
                          timeout: 30) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch result {
                case .success:
                    freedeskLog("widgets: \(id): \(label) for item \(item) done")
                    self.setStatus(id, item, nil)
                case .failure(let message):
                    freedeskLog("widgets: \(id): \(label) for item \(item) failed: \(message)")
                    self.setStatus(id, item, .failed("\(label) failed: \(message)"), clearAfter: 8)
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

/// Runs a program off the main thread and reports its result on the main
/// thread.
enum CommandRunner {
    enum Result: Equatable {
        case success
        /// The first line of the error output, or the exit status.
        case failure(String)
    }

    static func run(program: String, arguments: [String], path: String, timeout: TimeInterval,
                    completion: @escaping @Sendable (Result) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: program)
            p.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = path
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            do {
                try p.run()
            } catch {
                DispatchQueue.main.async { completion(.failure("cannot start: \(error.localizedDescription)")) }
                return
            }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            // Read before waiting, so a program with much output cannot block
            // on a full pipe.
            let stdout = out.fileHandleForReading.readDataToEndOfFile()
            let stderr = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            let outText = String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let errText = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !outText.isEmpty { freedeskLog("widgets: output: \(outText.prefix(500))") }
            let result: Result
            if p.terminationReason == .uncaughtSignal {
                result = .failure("stopped after \(Int(timeout)) s")
            } else if p.terminationStatus != 0 {
                let first = errText.split(separator: "\n").first.map(String.init) ?? ""
                result = .failure(first.isEmpty ? "exit status \(p.terminationStatus)" : first)
            } else {
                result = .success
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
