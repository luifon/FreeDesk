import AppKit
import Combine
import FreeDeskCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case gallery = "Widget gallery"
    case workspaces = "Workspaces"
    case dock = "Dock"
    case widgets = "Widgets"
    case quickActions = "Quick actions"
    case dictation = "Dictation"
    case layout = "Layout"
    case permissions = "Permissions"
    case about = "About"

    var id: String { rawValue }

    /// The tab named by `FREEDESK_OPEN_SETTINGS` (raw value or a short form
    /// such as `quick-actions`).
    init?(argument: String) {
        let a = argument.lowercased().replacingOccurrences(of: "-", with: " ")
        guard let tab = SettingsTab.allCases.first(where: { $0.rawValue.lowercased() == a }) else { return nil }
        self = tab
    }
}

/// The state behind the Settings window.
///
/// `draft` holds the values the window shows; `base` is the value of the file
/// that `draft` started from. A change to `draft` is checked and, when valid,
/// written 0.3 seconds after the last change (one write per pause in typing).
/// The store compares the file on disk with `base` before it writes, so an
/// edit made in another editor meanwhile is merged, or reported as a conflict
/// when both changed the same setting; it is never overwritten without the
/// operator's choice. A problem in `draft` is shown at its field and nothing
/// is written until it is fixed.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var draft: FreeDeskConfig {
        didSet { if !applyingFile, draft != oldValue { scheduleSave() } }
    }
    /// Problems in `draft` (not yet written).
    @Published private(set) var draftIssues: [ConfigIssue] = []
    /// Settings changed both here and in the file; nothing is written until
    /// the operator chooses which values to keep.
    @Published private(set) var conflict: [JSONPath]?
    @Published var tab: SettingsTab = .workspaces
    /// Shows the welcome note on the gallery (the first start of a new
    /// install).
    @Published var showWelcome = false
    /// Which file the right-hand pane shows.
    @Published var paneFile: PaneFile = .config
    /// The time of the last write from Settings, for the "saved" note.
    @Published private(set) var lastSaved: Date?
    /// Set when the file changed on disk while the window was open.
    @Published private(set) var lastReload: Date?
    /// The result of the last layout action.
    @Published private(set) var layoutMessage: String?
    /// The active workspace id (from the workspace manager).
    @Published private(set) var activeWorkspace: String?
    private var activeObserver: NSObjectProtocol?

    enum PaneFile: String, CaseIterable { case config = "config.json", layouts = "layouts.json" }

    let app: AppConfig
    /// The file's value that `draft` started from.
    private(set) var base: FreeDeskConfig
    private var applyingFile = false
    private var saving = false
    private var saveWork: DispatchWorkItem?
    private var subscription: AnyCancellable?
    /// Workspaces removed in `draft`; their saved layouts are deleted after
    /// the removal is written.
    private var removedWorkspaces: Set<String> = []

    init(app: AppConfig) {
        self.app = app
        draft = app.active
        base = app.active
        subscription = app.configChanges.sink { [weak self] state, origin in
            self?.storeChanged(state, origin)
        }
        activeWorkspace = DockRuntime.shared.workspaces?.activeId
        activeObserver = NotificationCenter.default.addObserver(forName: WorkspaceManager.activeChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activeWorkspace = DockRuntime.shared.workspaces?.activeId }
        }
    }

    /// The file's current problems (it does not parse or is invalid). While
    /// there are any, Settings does not write.
    var fileIssues: [ConfigIssue] { app.config.fileIssues }

    var hasUnsavedChanges: Bool { draft != base }

    /// Problems at exactly `path`.
    func issues(_ path: JSONPath) -> [ConfigIssue] {
        draftIssues.filter { $0.path == path }
    }

    func issues(_ path: String) -> [ConfigIssue] { issues(JSONPath(path)) }

    /// Problems at `path` or inside it.
    func issues(under path: JSONPath) -> [ConfigIssue] {
        draftIssues.filter { $0.path.hasPrefix(path) }
    }

    func hasIssue(_ path: String) -> Bool { !issues(path).isEmpty }

    private func scheduleSave() {
        saveWork?.cancel()
        // Show problems at once; write after the pause.
        draftIssues = ConfigValidator.validate(draft)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// Writes `draft` now when it has changes, no conflict is open and the
    /// file has no problems.
    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        guard conflict == nil, fileIssues.isEmpty, hasUnsavedChanges else { return }
        saving = true
        let result = app.save(draft, base: base)
        saving = false
        handle(result)
    }

    private func handle(_ result: AppConfig.ConfigSave) {
        switch result {
        case .saved:
            base = draft
            draftIssues = []
            lastSaved = Date()
            retireRemovedLayouts()
        case .merged(let merged):
            applyingFile = true
            draft = merged
            applyingFile = false
            base = merged
            draftIssues = []
            lastSaved = Date()
            lastReload = Date()
            retireRemovedLayouts()
        case .invalid(let issues):
            draftIssues = issues
        case .conflict(let paths):
            conflict = paths
        case .fileHasProblems:
            // The banner shows the file's problems; the draft is kept.
            objectWillChange.send()
        }
    }

    /// Conflict: write the values shown here over the file.
    func keepMine() {
        conflict = nil
        handle(app.save(draft, base: base, force: true))
    }

    /// Conflict: discard the edits here and show the file's values.
    func useFile() {
        conflict = nil
        revertDraft()
    }

    /// Replaces the broken file with the values shown in Settings.
    func replaceFileWithDraft() {
        conflict = nil
        handle(app.save(draft, base: base, force: true))
    }

    /// Discards edits that were not written and shows the values in use.
    func revertDraft() {
        saveWork?.cancel()
        applyingFile = true
        draft = app.active
        applyingFile = false
        base = app.active
        draftIssues = []
        removedWorkspaces = []
    }

    private func storeChanged(_ state: AppConfig.ConfigState, _ origin: AppConfig.Origin) {
        // A reload inside a save is handled by the save's result.
        guard origin != .update, !saving else { return }
        guard state.fileIssues.isEmpty else { objectWillChange.send(); return }
        if !hasUnsavedChanges {
            applyingFile = true
            draft = state.active
            applyingFile = false
            base = state.active
            draftIssues = []
            if origin == .file { lastReload = Date() }
            return
        }
        // Unsaved edits here and a new file: keep both where they touch
        // different settings.
        let m = JSONMerge.threeWay(base: base.json(), ours: draft.json(), theirs: state.active.json())
        guard m.conflicts.isEmpty else {
            saveWork?.cancel()
            conflict = m.conflicts
            return
        }
        let sink = IssueSink()
        let merged = FreeDeskConfig.read(m.value, sink: sink)
        applyingFile = true
        draft = merged
        applyingFile = false
        base = state.active
        lastReload = Date()
        if sink.issues.isEmpty { scheduleSave() } else { draftIssues = sink.issues }
    }

    // MARK: Workspaces

    /// Adds a workspace with an id that no workspace and no saved layout uses.
    func addWorkspace() {
        let id = ConfigIds.newWorkspaceId(config: draft, layouts: app.layouts.active)
        let used = Set(draft.workspaces.compactMap { try? Hotkey.parse($0.shortcut) })
        let shortcut = (1...9).map { "cmd+opt+\($0)" }
            .first { (try? Hotkey.parse($0)).map { !used.contains($0) } ?? false } ?? ""
        var n = draft.workspaces.count + 1
        let names = Set(draft.workspaces.map { $0.name.lowercased() })
        while names.contains("workspace \(n)") { n += 1 }
        draft.workspaces.append(Workspace(id: id, name: "Workspace \(n)", shortcut: shortcut,
                                          apps: ["com.apple.finder"], widgets: ["workspace"]))
    }

    /// Removes a workspace. Its saved layout is deleted after the removal is
    /// written, so a later workspace can never show it.
    func removeWorkspace(at index: Int) {
        guard draft.workspaces.indices.contains(index) else { return }
        let id = draft.workspaces[index].id
        removedWorkspaces.insert(id)
        draft.workspaces.remove(at: index)
        // A rule for a workspace that no longer exists would not be valid.
        draft.windowRules.removeAll { $0.workspace == id }
    }

    /// A new window rule for `app`, for a workspace that is not active (the
    /// usual reason for a rule: keep a window out of the workspace in use).
    /// It is not added to the configuration: the Settings card adds it when
    /// the operator presses "Add rule".
    func newWindowRule(app: AppRef) -> WindowRule {
        let ids = Set(draft.windowRules.map(\.id))
        var n = draft.windowRules.count + 1
        while ids.contains("rule-\(n)") { n += 1 }
        let workspace = draft.workspaces.first { $0.id != activeWorkspace }?.id ?? draft.workspaces.first?.id ?? ""
        return WindowRule(id: "rule-\(n)", app: app, workspace: workspace)
    }

    private func retireRemovedLayouts() {
        let gone = removedWorkspaces.filter { id in !base.workspaces.contains { $0.id == id } }
        removedWorkspaces.subtract(gone)
        let layouts = app.layouts.active
        guard gone.contains(where: { layouts.layout(for: $0) != nil }) else { return }
        var updated = layouts
        for id in gone { updated.remove(workspace: id) }
        saveLayouts(updated, base: layouts)
    }

    // MARK: Layouts

    /// True when layouts.json can be written (it has no problems).
    var layoutsWritable: Bool { app.layouts.fileIssues.isEmpty }

    func switchTo(workspace: String) {
        DockRuntime.shared.workspaces?.switchTo(workspace, source: "Settings")
    }

    /// "Save layout": records the workspace's windows (display, position,
    /// size) in layouts.json through the workspace manager.
    func saveLayout(workspace: String) {
        guard let manager = DockRuntime.shared.workspaces else {
            layoutMessage = "Not saved: workspaces are off (FREEDESK_DOCK=off)."
            return
        }
        layoutMessage = nil
        manager.saveLayout(workspace: workspace) { [weak self] message in
            self?.layoutMessage = message
        }
    }

    func deleteLayout(workspace: String) {
        let current = app.layouts.active
        var updated = current
        updated.remove(workspace: workspace)
        saveLayouts(updated, base: current)
    }

    private func saveLayouts(_ layouts: SavedLayouts, base: SavedLayouts) {
        switch app.saveLayouts(layouts, base: base) {
        case .saved, .merged: layoutMessage = nil
        case .invalid(let issues): layoutMessage = "Not saved: " + issues.map(\.description).joined(separator: "; ")
        case .conflict(let paths):
            layoutMessage = "layouts.json changed on disk at the same place (\(paths.map(\.description).joined(separator: ", "))); nothing was deleted."
        case .fileHasProblems:
            layoutMessage = "layouts.json has problems; nothing was deleted. Fix the file first."
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openInEditor(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
