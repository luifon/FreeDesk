import AppKit
import SwiftUI
import FreeDeskCore

/// Settings → Workspaces → Window rules (`windowRules`): add, edit and
/// remove rules. A rule names an app (a running app, an installed app or an
/// instance rule), an optional text that the window title contains, and the
/// workspace its windows belong to.
///
/// A rule takes effect when it is saved, and FreeDesk moves windows as soon
/// as it does, so a new rule and changes to a rule are kept in the card until
/// "Add rule" or "Save" is pressed: a pause while the title is typed does not
/// move every window of the app.
struct WindowRulesSection: View {
    @ObservedObject var model: SettingsModel
    /// A new rule that is not added yet.
    @State private var pending: WindowRule?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Window rules")
            ForEach(model.draft.windowRules, id: \.id) { rule in
                WindowRuleCard(model: model, ruleId: rule.id)
            }
            if let rule = pending {
                WindowRuleEditor(model: model, title: "New rule", rule: rule, index: model.draft.windowRules.count,
                                 confirmLabel: "Add rule", changed: true, isNew: true,
                                 onChange: { pending = $0 },
                                 confirm: { model.draft.windowRules.append($0); pending = nil },
                                 cancel: { pending = nil })
            }
            ForEach(model.issues("windowRules"), id: \.self) { FieldMessage(text: $0.message) }
            if pending == nil {
                WindowRuleAppMenu(model: model, title: "Add rule for…") { pending = model.newWindowRule(app: $0) }
            }
            Note(text: "A window that matches a rule always belongs to the rule's workspace. While another workspace is active, FreeDesk minimizes it as soon as it appears and every time its app brings it back; it does not join the active workspace when it is un-minimized by hand. When a rule is removed or no longer matches a window, the window goes back to the workspace it had before. The title text is compared without case; leave it empty for every window of the app. For an app that runs several processes, a rule for an instance (Settings → Dock → Regular instances) names one process by its start argument. A rule takes effect when you press Add rule or Save.")
        }
    }
}

/// A saved rule: shown as it is; edits stay in the card until Save.
private struct WindowRuleCard: View {
    @ObservedObject var model: SettingsModel
    let ruleId: String
    @State private var edit: WindowRule?

    private var index: Int? { model.draft.windowRules.firstIndex { $0.id == ruleId } }

    var body: some View {
        if let index {
            let saved = model.draft.windowRules[index]
            WindowRuleEditor(model: model, title: SystemCatalog.entryName(saved.app.value, config: model.draft),
                             rule: edit ?? saved, index: index, confirmLabel: "Save",
                             changed: edit != nil && edit != saved, isNew: false,
                             onChange: { edit = $0 == saved ? nil : $0 },
                             confirm: { rule in
                                 if let i = model.draft.windowRules.firstIndex(where: { $0.id == ruleId }) {
                                     model.draft.windowRules[i] = rule
                                 }
                                 edit = nil
                             },
                             cancel: { edit = nil },
                             remove: {
                                 model.draft.windowRules.removeAll { $0.id == ruleId }
                             })
        }
    }
}

/// The fields of one rule. The caller keeps the unsaved copy: changes go to
/// `onChange`, and nothing is written to the configuration before `confirm`.
private struct WindowRuleEditor: View {
    @ObservedObject var model: SettingsModel
    let title: String
    let rule: WindowRule
    /// The rule's place in `windowRules` once saved, for its problems.
    let index: Int
    let confirmLabel: String
    /// A saved rule with unsaved changes, or a new rule.
    let changed: Bool
    /// A new rule (Cancel) or a saved one (Revert).
    let isNew: Bool
    let onChange: (WindowRule) -> Void
    let confirm: (WindowRule) -> Void
    let cancel: () -> Void
    var remove: (() -> Void)?

    /// The problems the configuration would have with this rule in place.
    private var issues: [ConfigIssue] {
        var config = model.draft
        if config.windowRules.indices.contains(index) { config.windowRules[index] = rule } else { config.windowRules.append(rule) }
        let base = JSONPath("windowRules").appending(index)
        return ConfigValidator.validate(config).filter { $0.path.hasPrefix(base) }
    }

    private func issues(_ key: String) -> [ConfigIssue] {
        let p = JSONPath("windowRules").appending(index).appending(key)
        return issues.filter { $0.path == p }
    }

    private func set(_ change: (inout WindowRule) -> Void) {
        var r = rule
        change(&r)
        onChange(r)
    }

    var body: some View {
        Card(highlighted: changed) {
            HStack {
                Text(title).font(SettingsStyle.mono(11.5, .semibold)).help(rule.app.value)
                Text("id: \(rule.id)").font(SettingsStyle.mono(10)).foregroundStyle(SettingsStyle.faint)
                Spacer()
                if let remove {
                    IconButton(symbol: "trash", help: "Remove this window rule; its windows go back to the workspace they had", destructive: true, action: remove)
                }
            }
            ForEach(issues("id"), id: \.self) { FieldMessage(text: "id: " + $0.message) }
            FieldRow(label: "App", issues: issues("app") + issues("instance")) {
                HStack(spacing: 6) {
                    Text(rule.app.value)
                        .font(SettingsStyle.mono(10.5)).foregroundStyle(SettingsStyle.muted)
                        .lineLimit(1).truncationMode(.middle)
                    WindowRuleAppMenu(model: model, title: "Change…") { app in set { $0.app = app } }
                }
            }
            FieldRow(label: "Title contains", issues: issues("titleContains")) {
                FDTextField("empty: every window of the app", text: Binding(
                    get: { rule.titleContains ?? "" },
                    set: { text in set { $0.titleContains = text.isEmpty ? nil : text } }),
                    width: 320, invalid: !issues("titleContains").isEmpty)
            }
            FieldRow(label: "Workspace", issues: issues("workspace")) {
                FDPicker(options: workspaceOptions, selection: Binding(
                    get: { rule.workspace }, set: { w in set { $0.workspace = w } }), width: 200)
            }
            if changed {
                HStack(spacing: 6) {
                    Button(confirmLabel) { confirm(rule) }
                        .buttonStyle(FDButtonStyle())
                        .disabled(!issues.isEmpty)
                        .help(issues.isEmpty ? "Apply the rule: FreeDesk moves the matching windows now" : "Fix the problems above first")
                    Button(isNew ? "Cancel" : "Revert", action: cancel)
                    .buttonStyle(FDButtonStyle())
                }
            }
        }
    }

    private var workspaceOptions: [(String, String)] {
        var options = model.draft.workspaces.map { ($0.id, $0.name.isEmpty ? $0.id : $0.name) }
        let current = rule.workspace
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
