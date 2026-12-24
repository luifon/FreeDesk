import AppKit
import FreeDeskCore
import SwiftUI

/// The local lists: every `widgets.custom` entry with `source:
/// "local-list"` (`docs/needs-me.md`). For each one FreeDesk
///
/// - keeps the list in `<id>.list.json` (`LocalListStore`), and reads it
///   again when the file changes (a hand edit);
/// - writes the widget file (`LocalListWidget.document`) at start, after
///   every change, and every 5 minutes, so the date groups follow the
///   clock; the file is written only when its content changed;
/// - answers the list's buttons: Done, Reopen and When at once; Add and
///   Edit open the item window (`LocalListEditorWindow`).
///
/// A list file that cannot be read is never written: the widget shows the
/// problem until the file is corrected or moved away. Nothing runs in mock
/// and demo mode (their lists are synthetic).
@MainActor
final class LocalListCenter {
    private let paths: FreeDeskPaths
    private var widgets: [String: CustomWidget] = [:]
    private var loaded: [String: LocalListStore.Loaded] = [:]
    private var watchers: [String: FileWatcher] = [:]
    /// The last written widget content per list, without `asOf`.
    private var written: [String: String] = [:]
    private var timer: Timer?
    private var editor: LocalListEditorWindow?

    private var dayObservers: [NSObjectProtocol] = []

    init(paths: FreeDeskPaths = .standard) {
        self.paths = paths
        // The overdue texts and the counts change with the day.
        dayObservers = [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishAll() }
            }
        }
    }

    func configure(widgets all: [CustomWidget]) {
        let lists = all.filter { $0.source == .localList }
        let ids = Set(lists.map(\.id))
        for id in Array(watchers.keys) where !ids.contains(id) {
            watchers[id]?.stop()
            watchers[id] = nil
            loaded[id] = nil
            written[id] = nil
            widgets[id] = nil
        }
        for w in lists {
            let changedFile = widgets[w.id]?.file != w.file
            widgets[w.id] = w
            if watchers[w.id] == nil {
                let id = w.id
                let watcher = FileWatcher(url: store(id).url, queue: .main) { [weak self] in
                    MainActor.assumeIsolated { self?.reload(id) }
                }
                watchers[id] = watcher
                watcher.start()
                reload(id)
            } else if changedFile {
                written[w.id] = nil
                publish(w.id)
            }
        }
        openItemFromEnvironment()
        if !lists.isEmpty, timer == nil {
            let t = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishAll() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if lists.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func store(_ id: String) -> LocalListStore { LocalListStore(paths: paths, widgetId: id) }

    private func reload(_ id: String) {
        let state = store(id).load()
        if state != loaded[id], case .invalid(let message) = state { freedeskLog("local list \(id): \(message)") }
        loaded[id] = state
        publish(id)
    }

    private func publishAll() { for id in widgets.keys { publish(id) } }

    /// The list as loaded: an empty list for a missing file.
    private func list(_ id: String) -> LocalList? {
        switch loaded[id] {
        case .list(let l)?: return l
        case .missing?: return LocalList()
        default: return nil
        }
    }

    private func publish(_ id: String) {
        guard let w = widgets[id] else { return }
        var error: String?
        if case .invalid(let message)? = loaded[id] { error = message }
        let now = Date()
        // Under the widget file's size limit in every case, with the
        // panel's buttons (`fittingDocument`).
        let doc = LocalListWidget.fittingDocument(widgetId: id, list: list(id) ?? LocalList(), error: error, now: now)
        var withoutTime = doc
        withoutTime["asOf"] = .null
        let content = JSONPrinter.print(withoutTime)
        guard content != written[id] else { return }
        let url = paths.widgetFile(w.file)
        do {
            try FileManager.default.createDirectory(at: paths.widgetsDirectory, withIntermediateDirectories: true)
            try Data((JSONPrinter.print(doc) + "\n").utf8).write(to: url, options: .atomic)
            written[id] = content
        } catch {
            freedeskLog("local list \(id): cannot write \(url.lastPathComponent): \(error)")
        }
    }

    /// Applies `change` to the list file as it is now (`LocalListStore.modify`:
    /// read again under a lock, versions checked against the file, a widget
    /// over the size limit refused) and writes the widget. Returns a failure
    /// message, or nil. After a refusal the widget is written again from
    /// the file, so the panel shows the items as they are.
    private func change(_ id: String, _ change: (LocalList) throws -> LocalList) -> String? {
        do {
            let next = try store(id).modify(change, check: { LocalListWidget.sizeRefusal(widgetId: id, list: $0) })
            loaded[id] = .list(next)
            publish(id)
            return nil
        } catch {
            reload(id)
            return error.description
        }
    }

    // MARK: Buttons

    /// Answers a button of list `id`. Returns a failure message, or nil.
    func handle(_ action: LocalListAction, item: ListPanel.Item, widget id: String, fields: [String: String]) -> String? {
        guard widgets[id] != nil else { return "the list is not configured" }
        let now = Date()
        switch action {
        case .done:
            return change(id) { try $0.markingDone(item.id, version: item.version, now: now) }
        case .reopen:
            return change(id) { try $0.reopening(item.id, version: item.version, now: now) }
        case .when:
            return change(id) {
                try $0.settingDates(item.id, version: item.version, plannedOn: fields["planned"] ?? "", due: fields["due"] ?? "", now: now)
            }
        case .add:
            reload(id)
            if case .invalid(let m)? = loaded[id] { return "\(m); nothing can be added" }
            openEditor(id, item: nil)
            return nil
        case .edit:
            // The window opens with the item as the file has it now.
            reload(id)
            if case .invalid(let m)? = loaded[id] { return m }
            guard let it = list(id)?.items.first(where: { $0.id == item.id }) else { return LocalList.EditError.notFound.description }
            openEditor(id, item: it)
            return nil
        }
    }

    // MARK: Item window

    private var openedFromEnvironment = false

    /// `FREEDESK_OPEN_LIST_ITEM=<widget id>:<item id>` (or `:new`) opens the
    /// item window 1.5 seconds after the start; for screenshots.
    private func openItemFromEnvironment() {
        guard !openedFromEnvironment, let value = ProcessInfo.processInfo.environment["FREEDESK_OPEN_LIST_ITEM"] else { return }
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, widgets[parts[0]] != nil else { return }
        openedFromEnvironment = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let item = parts[1] == "new" ? nil : self.list(parts[0])?.items.first { $0.id == parts[1] }
                self.openEditor(parts[0], item: item)
            }
        }
    }

    private func openEditor(_ id: String, item: LocalList.Item?) {
        let tags = Array(Set((list(id) ?? LocalList()).items.compactMap(\.tag))).sorted()
        let window = editor ?? LocalListEditorWindow()
        editor = window
        window.show(listTitle: "Needs me", item: item, knownTags: tags) { [weak self] result in
            guard let self else { return "FreeDesk is closing" }
            return self.apply(result, list: id)
        }
    }

    /// Applies Save or Delete from the item window. Returns a failure
    /// message (the window stays open and shows it), or nil.
    private func apply(_ result: LocalListEditorWindow.Result, list id: String) -> String? {
        let now = Date()
        switch result {
        case .add(let draft):
            return change(id) { try $0.adding(draft, now: now).0 }
        case .update(let itemId, let version, let draft):
            return change(id) { try $0.updating(itemId, version: version, with: draft, now: now) }
        case .delete(let itemId, let version):
            return change(id) { try $0.deleting(itemId, version: version) }
        }
    }
}
