import AppKit
import FreeDeskCore

/// Makes and updates the panel content view of one widget and handles what
/// the person does in it: votes, reasons and opens in a ranked list, opens
/// and buttons in a list. The notch pages and the panels above the Dock use
/// the same binder, so a widget behaves the same on both surfaces.
@MainActor
final class WidgetPanelBinder {
    enum Surface { case notch, dock }

    let widgetId: String
    let surface: Surface
    private unowned let library: WidgetLibrary

    /// The content view for the current state. Replaced when the panel kind
    /// changes; `onViewReplaced` tells the container.
    private(set) var view: NSView & WidgetPanelContent
    var onViewReplaced: (() -> Void)?
    /// A URL was opened (the notch collapses then).
    var onOpenedURL: (() -> Void)?
    /// The free-text editor for a reason opened (true) or closed (false); the
    /// surface must stay open meanwhile.
    var onFreeTextEditing: ((Bool) -> Void)?
    var onScrollActivity: ((Bool) -> Void)?
    /// The content height changed without new data (a card was expanded or
    /// collapsed); the surface sizes itself again.
    var onContentHeightChanged: (() -> Void)?
    /// The screen frame of the surface, for placing the free-text editor.
    var surfaceFrame: () -> NSRect = { .zero }

    private var feedback: FeedbackEditor?

    init(widgetId: String, surface: Surface, library: WidgetLibrary) {
        self.widgetId = widgetId
        self.surface = surface
        self.library = library
        view = MessagePanelView(frame: .zero)
        refresh()
    }

    /// The panel title (the document's title, or the widget id).
    var title: String { library.states[widgetId]?.document?.title ?? widgetId }

    /// Text at the right of the panel header.
    var headerRight: String? {
        // A failed write (a vote that was not saved) shows here for a while.
        if let notice = library.notices[widgetId] { return notice }
        guard let d = library.states[widgetId]?.document else { return nil }
        var text: String?
        switch d.panel {
        case .rankedList(let p)?:
            text = p.header ?? RankedListOverlay.defaultHeader(count: p.items.count, asOf: d.asOf, now: Date())
        case let p?:
            text = p.header
        case nil:
            text = nil
        }
        if WidgetFreshness.isStale(d, now: Date()), let asOf = d.asOf {
            let age = "data \(WidgetFreshness.ageText(Date().timeIntervalSince(asOf))) old"
            text = text.map { "\($0) · \(age)" } ?? age
        }
        return text
    }

    /// Updates the view from the library's current state.
    func refresh() {
        let state = library.states[widgetId] ?? .missing
        switch state {
        case .missing:
            if let m = WidgetCatalog.entry(widgetId)?.whenMissing {
                message(title: m.title, detail: m.detail, isError: false)
            } else {
                message(title: "No data yet", detail: "\(fileName) has not been written by its producer.", isError: false)
            }
        case .invalid(let errors):
            message(title: "\(fileName) cannot be shown", detail: errors.prefix(3).map(\.description).joined(separator: "\n"), isError: true)
        case .valid(let d, _):
            switch d.panel {
            case .list(let p)?: showList(p)
            case .rankedList(let p)?: showRanked(p, asOf: d.asOf)
            case .summary(let p)?:
                let v: SummaryPanelView = reuse { SummaryPanelView(frame: .zero) }
                v.show(p)
            case .forecast(let p)?:
                let v: ForecastPanelView = reuse { ForecastPanelView(frame: .zero) }
                v.show(p)
            case .unsupported(let kind)?:
                message(title: "Panel kind \"\(kind)\" is not supported",
                        detail: "This FreeDesk shows the panel kinds \(WidgetPanel.kinds.joined(separator: ", ")).", isError: true)
            case nil:
                message(title: d.title, detail: "This widget has no panel.", isError: false)
            }
        }
    }

    private var fileName: String { library.widget(widgetId)?.file ?? "\(widgetId).widget.json" }

    /// The current view when it has type `T`; otherwise a new one.
    private func reuse<T: NSView & WidgetPanelContent>(_ make: () -> T) -> T {
        if let v = view as? T { return v }
        let v = make()
        view = v
        onViewReplaced?()
        return v
    }

    private func message(title: String, detail: String, isError: Bool) {
        let v: MessagePanelView = reuse { MessagePanelView(frame: .zero) }
        v.show(title: title, detail: detail, isError: isError)
    }

    // MARK: List

    private func showList(_ p: ListPanel) {
        let isNew = !(view is ListPanelView)
        let v: ListPanelView = reuse { ListPanelView(frame: .zero) }
        if isNew {
            // Above the Dock the panel's bottom edge is fixed: a lower panel
            // would move the badges away from the pointer after each click.
            v.keepsHeightWhileFiltered = surface == .dock
            v.onOpen = { [weak self] _, url in self?.open(url) }
            v.onAction = { [weak self] item, action in
                guard let self else { return }
                self.library.perform(action, item: item, widget: self.widgetId)
            }
            v.onEditSave = { [weak self] item, action, fields in
                guard let self else { return }
                self.library.perform(action, item: item, widget: self.widgetId, fields: fields)
            }
            v.onPanelAction = { [weak self] action in
                guard let self else { return }
                self.library.perform(action, item: ListPanel.panelItem, widget: self.widgetId)
            }
            v.onScrollActivity = { [weak self] in self?.onScrollActivity?($0) }
            v.onContentHeightChanged = { [weak self] in self?.onContentHeightChanged?() }
            v.onFilter = { [weak self] tag in
                guard let self else { return }
                self.library.toggleTagFilter(tag, widget: self.widgetId)
            }
        }
        let w = library.widget(widgetId)
        // Mock and demo mode answer every button (`WidgetLibrary.perform`).
        var configured = library.answersEveryAction
            ? Set(p.allItems.flatMap { $0.actions.map(\.id) } + p.actions.map(\.id))
            : Set(library.actions.map(\.id))
        // A local list's own buttons are answered by FreeDesk.
        if w?.source == .localList { configured.formUnion(LocalListAction.allCases.map(\.rawValue)) }
        let groups = w?.dateGroups ?? DateGroupSettings()
        v.show(library.visibleList(widgetId, p).grouped(by: DateGroupPlan(groups, now: Date())), configured: configured,
               dismissEnabled: w?.dismissUntilChanged == true, status: library.itemStatus[widgetId] ?? [:],
               tagColors: library.tagColors(widgetId), filter: library.tagFilters[widgetId] ?? [],
               foldingId: p.groupsBySchedule || widgetId == "needs-me" ? widgetId : nil,
               foldedByDefault: p.groupsBySchedule ? groups.collapsedKeys : [])
    }

    private func open(_ url: URL) {
        if NSWorkspace.shared.open(url) { onOpenedURL?() }
    }

    // MARK: Ranked list

    private func showRanked(_ p: RankedListPanel, asOf: Date?) {
        let isNew = !(view is RankedListPanelView)
        let v: RankedListPanelView = reuse { RankedListPanelView(frame: .zero) }
        if isNew {
            v.onVote = { [weak self] id, direction in self?.vote(id, direction) }
            v.onReason = { [weak self] id, key in self?.pickReason(id, key) }
            v.onReasonEdit = { [weak self] id in
                self?.closeFreeText()
                (self?.view as? RankedListPanelView)?.reasonRowID = id
            }
            v.onReasonDismiss = { [weak self] in self?.endReasonMode() }
            v.onOpen = { [weak self] id, url in self?.openRanked(id, url) }
            v.onScrollActivity = { [weak self] in self?.onScrollActivity?($0) }
        }
        let state = library.rankedState(widgetId, p)
        v.show(widgetId: widgetId, panel: p, asOf: asOf, votes: state.votes, opened: state.opened)
    }

    private var rankedView: RankedListPanelView? { view as? RankedListPanelView }

    /// The same button again clears the vote. A new down vote opens the
    /// reason strip on that row; clearing a vote or voting up does not.
    private func vote(_ id: String, _ direction: Int) {
        endReasonMode()
        let current = rankedView?.votes[id]?.vote ?? 0
        let next = RankedListOverlay.toggled(current: current, clicked: direction)
        guard library.vote(widget: widgetId, item: id, vote: next) else { return }
        if next == -1, rankedView?.panel.reasons.isEmpty == false { rankedView?.reasonRowID = id }
    }

    /// A reason chip was picked. A reason with free text opens the editor
    /// first; every other reason is recorded at once.
    private func pickReason(_ id: String, _ key: String) {
        rankedView?.reasonRowID = nil
        guard let reason = rankedView?.panel.reasons.first(where: { $0.key == key }) else { return }
        guard reason.freeText else {
            library.vote(widget: widgetId, item: id, vote: -1, reason: key)
            return
        }
        let editor = feedback ?? makeFeedback()
        editor.onSave = { [weak self] itemId, note in
            guard let self else { return }
            self.library.vote(widget: self.widgetId, item: itemId, vote: -1, reason: key, note: note)
            self.onFreeTextEditing?(false)
        }
        onFreeTextEditing?(true)
        switch surface {
        case .notch: editor.open(itemId: id, below: surfaceFrame())
        case .dock: editor.open(itemId: id, above: surfaceFrame())
        }
    }

    private func makeFeedback() -> FeedbackEditor {
        let f = FeedbackEditor()
        f.onCancel = { [weak self] _ in self?.onFreeTextEditing?(false) }
        feedback = f
        return f
    }

    private func closeFreeText() {
        if let f = feedback, f.isOpen { f.close(save: false) }
    }

    /// Leaves reason mode without recording anything; the vote stays.
    func endReasonMode() {
        rankedView?.reasonRowID = nil
        closeFreeText()
    }

    var isEditingFreeText: Bool { feedback?.isOpen == true }

    /// Opens a headline and records the open. Only an open that worked is
    /// recorded.
    private func openRanked(_ id: String, _ url: URL) {
        endReasonMode()
        if NSWorkspace.shared.open(url) {
            library.recordOpen(widget: widgetId, item: id, url: url)
            onOpenedURL?()
        }
    }
}
