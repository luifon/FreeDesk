import SwiftUI
import FreeDeskCore

/// The Settings window: tab list on the left, the selected tab in the middle,
/// and the file as FreeDesk reads it on the right (as in the approved mock).
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppConfig
    let close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            nav
                .frame(width: 170)
            Rectangle().fill(SettingsStyle.line2).frame(width: 1)
            VStack(spacing: 0) {
                if !app.config.fileIssues.isEmpty { FileProblemBanner(model: model, app: app) }
                else if let paths = model.conflict { ConflictBanner(model: model, paths: paths) }
                if !app.config.warnings.isEmpty { UnknownKeysBanner(model: model, app: app) }
                ScrollView {
                    tabBody
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minWidth: 520, maxWidth: .infinity)
            Rectangle().fill(SettingsStyle.line2).frame(width: 1)
            FilePane(model: model, app: app)
                .frame(width: 380)
        }
        .background(SettingsStyle.bg)
        .font(SettingsStyle.body)
        .foregroundStyle(SettingsStyle.ink)
        .environment(\.colorScheme, .dark)
    }

    private var nav: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(SettingsTab.allCases) { tab in
                Button { model.tab = tab } label: {
                    HStack(spacing: 6) {
                        Text(tab.rawValue)
                        Spacer(minLength: 0)
                        let count = tabRoots(tab).reduce(0) { $0 + model.issues(under: $1).count }
                        if count > 0 {
                            Text("\(count)").font(SettingsStyle.mono(10, .semibold)).foregroundStyle(SettingsStyle.bad)
                                .help("\(count) problem(s) in this tab")
                        }
                    }
                }
                .buttonStyle(FDButtonStyle(selected: model.tab == tab, fullWidth: true))
            }
            Spacer()
            SaveStatus(model: model)
            Button("Close", action: close)
                .buttonStyle(FDButtonStyle(fullWidth: true))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
    }

    /// The parts of the file each tab edits, for the problem count.
    private func tabRoots(_ tab: SettingsTab) -> [JSONPath] {
        switch tab {
        case .gallery: return []
        case .workspaces: return [JSONPath("workspaces"), JSONPath("windowRules")]
        case .dock: return [JSONPath("dock")]
        case .widgets: return [JSONPath("widgets"), JSONPath("actions"), JSONPath("notch")]
        case .quickActions: return [JSONPath("quickActions")]
        case .dictation: return [JSONPath("dictation")]
        case .layout, .permissions, .about: return []
        }
    }

    @ViewBuilder private var tabBody: some View {
        switch model.tab {
        case .gallery: GalleryTab(model: model)
        case .workspaces: WorkspacesTab(model: model)
        case .dock: DockTab(model: model)
        case .widgets: WidgetsTab(model: model)
        case .quickActions: QuickActionsTab(model: model)
        case .dictation: DictationTab(model: model)
        case .layout: LayoutTab(model: model, app: app)
        case .permissions: PermissionsTab()
        case .about: AboutTab()
        }
    }
}

/// "Saved" / "Reloaded from the file" under the tab list.
private struct SaveStatus: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !model.draftIssues.isEmpty {
                Text("Not saved: \(model.draftIssues.count) problem(s)")
                    .foregroundStyle(SettingsStyle.bad)
                Button("Undo unsaved changes") { model.revertDraft() }
                    .buttonStyle(FDButtonStyle(fullWidth: true))
            } else if let t = model.lastReload, t >= (model.lastSaved ?? .distantPast) {
                Text("Reloaded from the file \(Self.time.string(from: t))").foregroundStyle(SettingsStyle.muted)
            } else if let t = model.lastSaved {
                Text("Saved \(Self.time.string(from: t))").foregroundStyle(SettingsStyle.muted)
            }
        }
        .font(SettingsStyle.mono(10))
        .padding(.bottom, 4)
    }

    static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

/// Shown while `config.json` does not parse or is invalid.
private struct FileProblemBanner: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("config.json has \(app.config.fileIssues.count == 1 ? "a problem" : "\(app.config.fileIssues.count) problems"). FreeDesk keeps using the last valid settings, shown here.")
                .font(SettingsStyle.mono(11, .semibold))
            ForEach(app.config.fileIssues.prefix(6), id: \.self) { issue in
                Text(issue.description).font(SettingsStyle.mono(10.5))
            }
            Text("Changes made here are not saved until the file is fixed.")
                .font(SettingsStyle.mono(10.5)).foregroundStyle(SettingsStyle.muted)
            HStack {
                Button("Open config.json") { model.openInEditor(app.configURL) }
                Button("Replace the file with the settings shown here") { model.replaceFileWithDraft() }
            }
            .buttonStyle(FDButtonStyle())
        }
        .foregroundStyle(SettingsStyle.ink)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsStyle.bad.opacity(0.18))
        .overlay(Rectangle().fill(SettingsStyle.bad).frame(height: 1), alignment: .bottom)
    }
}

/// Shown while `config.json` holds keys that this FreeDesk version does not
/// know. The file is valid; the keys are kept and written back on save.
private struct UnknownKeysBanner: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppConfig

    var body: some View {
        let warnings = app.config.warnings
        VStack(alignment: .leading, spacing: 4) {
            Text("config.json has \(warnings.count == 1 ? "a key" : "\(warnings.count) keys") that this FreeDesk version does not know.")
                .font(SettingsStyle.mono(11, .semibold))
            ForEach(warnings.prefix(6), id: \.self) { issue in
                Text(issue.description).font(SettingsStyle.mono(10.5))
            }
            if warnings.count > 6 {
                Text("and \(warnings.count - 6) more (marked in the file on the right)").font(SettingsStyle.mono(10.5))
            }
            Text("FreeDesk does not use them. Saving from Settings keeps them in the file with their values. Remove or correct them in the file if they are typing errors.")
                .font(SettingsStyle.mono(10.5)).foregroundStyle(SettingsStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open config.json") { model.openInEditor(app.configURL) }
            }
            .buttonStyle(FDButtonStyle())
        }
        .foregroundStyle(SettingsStyle.ink)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsStyle.amber.opacity(0.10))
        .overlay(Rectangle().fill(SettingsStyle.amber).frame(height: 1), alignment: .bottom)
    }
}

/// Shown when the same settings changed here and in the file.
private struct ConflictBanner: View {
    @ObservedObject var model: SettingsModel
    let paths: [JSONPath]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("config.json was changed by another program at the settings you are editing. Nothing was saved.")
                .font(SettingsStyle.mono(11, .semibold))
            ForEach(paths.prefix(6), id: \.self) { Text($0.description).font(SettingsStyle.mono(10.5)) }
            Text("Changes to other settings were kept from both sides.")
                .font(SettingsStyle.mono(10.5)).foregroundStyle(SettingsStyle.muted)
            HStack {
                Button("Keep the values shown here") { model.keepMine() }
                Button("Use the file's values") { model.useFile() }
            }
            .buttonStyle(FDButtonStyle())
        }
        .foregroundStyle(SettingsStyle.ink)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsStyle.amber.opacity(0.14))
        .overlay(Rectangle().fill(SettingsStyle.amber).frame(height: 1), alignment: .bottom)
    }
}

/// The file FreeDesk reads, with line numbers; lines with a problem are red,
/// lines with a key this version does not know are amber.
private struct FilePane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                ForEach(SettingsModel.PaneFile.allCases, id: \.self) { f in
                    Button(f.rawValue) { model.paneFile = f }
                        .buttonStyle(FDButtonStyle(selected: model.paneFile == f))
                }
                Spacer()
                Button("Open") { model.openInEditor(url) }.buttonStyle(FDButtonStyle())
                    .help("Open the file in the default editor")
                Button("Finder") { model.revealInFinder(url) }.buttonStyle(FDButtonStyle())
                    .help("Show the file in Finder")
            }
            .padding(8)
            Text("// " + SystemCatalog.abbreviate(url.path))
                .font(SettingsStyle.mono(10))
                .foregroundStyle(SettingsStyle.faint)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
                .lineLimit(1)
                .truncationMode(.head)
            // Long lines wrap inside the pane; the line number stays at the
            // start of the first row of each line.
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { n, line in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(n + 1)")
                                .foregroundStyle(SettingsStyle.faint.opacity(0.7))
                                .frame(width: 26, alignment: .trailing)
                            Text(line.isEmpty ? " " : line)
                                .foregroundStyle(lineBackground(n + 1) == .clear ? SettingsStyle.json : SettingsStyle.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.trailing, 8)
                        .background(lineBackground(n + 1))
                    }
                }
                .font(SettingsStyle.mono(10.5))
                .textSelection(.enabled)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(SettingsStyle.jsonBg)
    }

    private var url: URL { model.paneFile == .config ? app.configURL : app.layoutsURL }

    private var text: String {
        model.paneFile == .config ? app.config.fileText : app.layouts.fileText
    }

    private var lines: [String] {
        var l = text.components(separatedBy: "\n")
        if l.last == "" { l.removeLast() }
        return l
    }

    private var problemLines: Set<Int> {
        let issues = model.paneFile == .config ? app.config.fileIssues : app.layouts.fileIssues
        return Set(issues.compactMap(\.line))
    }

    /// Lines of unknown keys; shown only while the file has no problems
    /// (then `warnings` belong to the text in the pane).
    private var warningLines: Set<Int> {
        let state = model.paneFile == .config ? app.config.fileIssues.isEmpty ? app.config.warnings : []
                                              : app.layouts.fileIssues.isEmpty ? app.layouts.warnings : []
        return Set(state.compactMap(\.line))
    }

    private func lineBackground(_ line: Int) -> Color {
        if problemLines.contains(line) { return SettingsStyle.bad.opacity(0.35) }
        if warningLines.contains(line) { return SettingsStyle.warn.opacity(0.22) }
        return .clear
    }
}
