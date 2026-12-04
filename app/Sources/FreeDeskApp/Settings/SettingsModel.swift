import AppKit
import Combine
import FreeDeskCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case workspaces = "Workspaces"
    case dock = "Dock"
    case widgets = "Widgets"
    case quickActions = "Quick actions"
    case dictation = "Dictation"
    case layout = "Layout"
    case permissions = "Permissions"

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
/// `draft` holds the values the window shows. A change to it is checked and,
/// when valid, written to `config.json` 0.3 seconds after the last change (one
/// write per pause in typing, not per key). A problem is shown at its field
/// and nothing is written until it is fixed. A change of the file on disk
/// replaces `draft`.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var draft: FreeDeskConfig {
        didSet { if !applyingFile, draft != oldValue { scheduleSave() } }
    }
    /// Problems in `draft` (not yet written).
    @Published private(set) var draftIssues: [ConfigIssue] = []
    @Published var tab: SettingsTab = .workspaces
    /// Which file the right-hand pane shows.
    @Published var paneFile: PaneFile = .config
    /// The time of the last write from Settings, for the "saved" note.
    @Published private(set) var lastSaved: Date?
    /// Set when the file changed on disk while the window was open.
    @Published private(set) var lastReload: Date?

    enum PaneFile: String, CaseIterable { case config = "config.json", layouts = "layouts.json" }

    let app: AppConfig
    private var applyingFile = false
    private var saveWork: DispatchWorkItem?
    private var subscription: AnyCancellable?

    init(app: AppConfig) {
        self.app = app
        draft = app.active
        subscription = app.configChanges.sink { [weak self] state, origin in
            self?.storeChanged(state, origin)
        }
    }

    /// The file's current problems (it does not parse or is invalid). While
    /// there are any, Settings does not write.
    var fileIssues: [ConfigIssue] { app.config.fileIssues }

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

    /// Writes `draft` now when it is valid and the file has no problems.
    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        guard fileIssues.isEmpty else { return }
        draftIssues = app.save(draft)
        if draftIssues.isEmpty { lastSaved = Date() }
    }

    /// Replaces the broken file with the values shown in Settings.
    func replaceFileWithDraft() {
        draftIssues = app.save(draft)
        if draftIssues.isEmpty { lastSaved = Date() }
    }

    /// Discards edits that were not written (they have problems) and shows
    /// the values in use again.
    func revertDraft() {
        saveWork?.cancel()
        applyingFile = true
        draft = app.active
        applyingFile = false
        draftIssues = []
    }

    private func storeChanged(_ state: AppConfig.ConfigState, _ origin: AppConfig.Origin) {
        guard origin != .update else { return }
        guard state.fileIssues.isEmpty else { objectWillChange.send(); return }
        saveWork?.cancel()
        applyingFile = true
        draft = state.active
        applyingFile = false
        draftIssues = []
        if origin == .file { lastReload = Date() }
    }

    // MARK: Layouts

    func deleteLayout(workspace: String) {
        var l = app.layouts.active
        l.remove(workspace: workspace)
        app.saveLayouts(l)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openInEditor(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
