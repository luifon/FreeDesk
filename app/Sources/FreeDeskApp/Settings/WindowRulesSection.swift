import AppKit
import SwiftUI
import FreeDeskCore

/// Settings → Workspaces → Window rules (`windowRules`): add, edit and
/// remove rules. A rule names an app (a running app, an installed app or an
/// instance rule), an optional text that the window title contains, and the
/// workspace its windows belong to.
struct WindowRulesSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Window rules")
            ForEach(model.draft.windowRules.indices, id: \.self) { i in
                WindowRuleCard(model: model, index: i)
            }
            ForEach(model.issues("windowRules"), id: \.self) { FieldMessage(text: $0.message) }
            HStack(spacing: 6) {
                WindowRuleAppMenu(model: model, title: "Add rule for…") { app in model.addWindowRule(app: app) }
            }
            Note(text: "A window that matches a rule always belongs to the rule's workspace. While another workspace is active, FreeDesk minimizes it as soon as it appears and every time its app brings it back; it does not join the active workspace when it is un-minimized by hand. The title text is compared without case; leave it empty for every window of the app. For an app that runs several processes, a rule for an instance (Settings → Dock → Regular instances) names one process by its start argument.")
        }
    }
}

private struct WindowRuleCard: View {
    @ObservedObject var model: SettingsModel
    let index: Int

    private static let placeholder = WindowRule(id: "", app: .bundle(""), workspace: "")
    private var rule: Binding<WindowRule> { $model.draft.windowRules.element(index, fallback: Self.placeholder) }
    private var base: JSONPath { JSONPath("windowRules").appending(index) }

    var body: some View {
        Card {
            HStack {
                Text(SystemCatalog.entryName(rule.wrappedValue.app.value, config: model.draft))
                    .font(SettingsStyle.mono(11.5, .semibold))
                    .help(rule.wrappedValue.app.value)
                Text("id: \(rule.wrappedValue.id)").font(SettingsStyle.mono(10)).foregroundStyle(SettingsStyle.faint)
                Spacer()
                IconButton(symbol: "trash", help: "Remove this window rule", destructive: true) {
                    if model.draft.windowRules.indices.contains(index) { model.draft.windowRules.remove(at: index) }
                }
            }
            ForEach(model.issues(base.appending("id")), id: \.self) { FieldMessage(text: "id: " + $0.message) }
            FieldRow(label: "App", issues: model.issues(base.appending("app")) + model.issues(base.appending("instance"))) {
                HStack(spacing: 6) {
                    Text(rule.wrappedValue.app.value)
                        .font(SettingsStyle.mono(10.5)).foregroundStyle(SettingsStyle.muted)
                        .lineLimit(1).truncationMode(.middle)
                    WindowRuleAppMenu(model: model, title: "Change…") { rule.wrappedValue.app = $0 }
                }
            }
            FieldRow(label: "Title contains", issues: model.issues(base.appending("titleContains"))) {
                FDTextField("empty: every window of the app", text: Binding(
                    get: { rule.wrappedValue.titleContains ?? "" },
                    set: { rule.wrappedValue.titleContains = $0.isEmpty ? nil : $0 }),
                    width: 320, invalid: !model.issues(base.appending("titleContains")).isEmpty)
            }
            FieldRow(label: "Workspace", issues: model.issues(base.appending("workspace"))) {
                FDPicker(options: workspaceOptions, selection: rule.workspace, width: 200)
            }
        }
    }

    private var workspaceOptions: [(String, String)] {
        var options = model.draft.workspaces.map { ($0.id, $0.name.isEmpty ? $0.id : $0.name) }
        let current = rule.wrappedValue.workspace
        if !options.contains(where: { $0.0 == current }) { options.append((current, current.isEmpty ? "(none)" : "\(current) (no such workspace)")) }
        return options
    }
}

/// A menu of apps for a rule: running apps (also apps without a Dock icon),
/// instance rules, and "Choose an installed app…".
private struct WindowRuleAppMenu: View {
    @ObservedObject var model: SettingsModel
    let title: String
    let choose: (AppRef) -> Void

    var body: some View {
        Menu(title) {
            let instances = model.draft.dock.instances
            if !instances.isEmpty {
                Section("Instances") {
                    ForEach(instances) { i in
                        Button("\(i.label.isEmpty ? i.id : i.label) (\(SystemCatalog.appName(i.bundleId)))") { choose(.instance(i.id)) }
                    }
                }
            }
            Section("Running apps") {
                ForEach(SystemCatalog.runningAppsForRules(), id: \.bundleId) { app in
                    Button(app.name) { choose(.bundle(app.bundleId)) }
                }
            }
            Divider()
            Button("Choose an installed app…") {
                if let id = SystemCatalog.chooseApp() { choose(.bundle(id)) }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(SettingsStyle.control)
        .pointerCursor()
        .help("Choose the app whose windows the rule matches")
    }
}
