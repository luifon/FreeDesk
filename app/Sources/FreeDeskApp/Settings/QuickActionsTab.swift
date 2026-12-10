import SwiftUI
import FreeDeskCore

struct QuickActionsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TabTitle(text: "Quick actions")
            Note(text: "Buttons in the quick-actions widget, in this order. Each runs a built-in action, a program with arguments, a shell command line (run with /bin/sh -c), or a shortcut from the Shortcuts app. Programs, command lines and shortcuts stop at their time limit; their output goes to FreeDesk's log and the first line shows in the panel.")
            Note(text: "A built-in action shows what it does below its picker. In config.json it is written with its id, for example \"builtIn\": \"dock-settings\".")
            ForEach(model.draft.quickActions.indices, id: \.self) { i in
                QuickActionRow(model: model, index: i)
            }
            Button("Add button") {
                model.draft.quickActions.append(QuickAction(label: "New button", icon: "bolt", action: .builtIn(BuiltInQuickAction.micMute.rawValue)))
            }
            .buttonStyle(FDButtonStyle())
        }
    }
}

private struct QuickActionRow: View {
    @ObservedObject var model: SettingsModel
    let index: Int

    private var q: Binding<QuickAction> {
        $model.draft.quickActions.element(index, fallback: QuickAction(label: "", icon: "", action: .builtIn("")))
    }
    private var base: JSONPath { JSONPath("quickActions").appending(index) }

    private static let kindNames: [(QuickAction.Action.Kind, String)] = [
        (.builtIn, "built-in"), (.command, "program"), (.shell, "shell command"), (.shortcut, "Shortcuts shortcut"),
    ]

    var body: some View {
        Card {
            HStack(spacing: 6) {
                Image(systemName: NSImage(systemSymbolName: q.wrappedValue.icon, accessibilityDescription: nil) != nil
                      ? q.wrappedValue.icon : "questionmark.square.dashed")
                    .frame(width: 18)
                    .foregroundStyle(SettingsStyle.amber)
                    .help("SF Symbols name: \(q.wrappedValue.icon)")
                FDTextField("mic", text: q.icon, width: 110, invalid: !model.issues(base.appending("icon")).isEmpty)
                FDTextField("Label", text: q.label, width: 170, invalid: !model.issues(base.appending("label")).isEmpty)
                FDPicker(options: Self.kindNames, selection: kind, width: 160)
                Spacer()
                IconButton(symbol: "arrow.up", help: "Move up") { model.draft.quickActions.swapAt(index, index - 1) }
                    .disabled(index == 0)
                IconButton(symbol: "arrow.down", help: "Move down") { model.draft.quickActions.swapAt(index, index + 1) }
                    .disabled(index == model.draft.quickActions.count - 1)
                IconButton(symbol: "trash", help: "Remove this button", destructive: true) {
                    model.draft.quickActions.remove(at: index)
                }
            }
            valueEditor
            ForEach(model.issues(under: base), id: \.self) { FieldMessage(text: $0.message) }
        }
    }

    @ViewBuilder private var valueEditor: some View {
        switch q.wrappedValue.action {
        case .builtIn:
            FieldRow(label: "Action") {
                FDPicker(options: BuiltInQuickAction.allCases.map { ($0.rawValue, $0.name) },
                         selection: Binding(get: { if case .builtIn(let id) = q.wrappedValue.action { id } else { "" } },
                                            set: { new in
                                                q.wrappedValue.action = .builtIn(new)
                                                if new != BuiltInQuickAction.switchWorkspace.rawValue { q.wrappedValue.workspace = nil }
                                            }), width: 240)
            }
            if case .builtIn(let id) = q.wrappedValue.action, let b = BuiltInQuickAction(rawValue: id) {
                FieldRow(label: "") {
                    Text(b.summary).font(SettingsStyle.control).foregroundStyle(SettingsStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if q.wrappedValue.action == .builtIn(BuiltInQuickAction.switchWorkspace.rawValue) {
                FieldRow(label: "Workspace") {
                    FDPicker(options: [("", "next workspace")] + model.draft.workspaces.map { ($0.id, $0.name) },
                             selection: Binding(get: { q.wrappedValue.workspace ?? "" },
                                                set: { q.wrappedValue.workspace = $0.isEmpty ? nil : $0 }), width: 200)
                }
            }
        case .command:
            FieldRow(label: "Program and arguments") {
                CommandField(command: Binding(get: { if case .command(let c) = q.wrappedValue.action { c } else { [] } },
                                              set: { q.wrappedValue.action = .command($0) }))
            }
            timeoutRow
        case .shell:
            FieldRow(label: "Shell command line") {
                FDTextField("echo done", text: Binding(get: { if case .shell(let s) = q.wrappedValue.action { s } else { "" } },
                                                       set: { q.wrappedValue.action = .shell($0) }))
            }
            timeoutRow
        case .shortcut:
            FieldRow(label: "Shortcut name") {
                FDTextField("Name in the Shortcuts app", text: Binding(
                    get: { if case .shortcut(let s) = q.wrappedValue.action { s } else { "" } },
                    set: { q.wrappedValue.action = .shortcut($0) }))
            }
            timeoutRow
        }
    }

    private var timeoutRow: some View {
        FieldRow(label: "Time limit (s)") {
            OptionalIntField(value: q.timeout, placeholder: String(QuickActionTiming.defaultTimeout),
                             invalid: !model.issues(base.appending("timeout")).isEmpty)
        }
    }

    private var kind: Binding<QuickAction.Action.Kind> {
        Binding(get: { q.wrappedValue.action.kind }, set: { newKind in
            guard newKind != q.wrappedValue.action.kind else { return }
            q.wrappedValue.workspace = nil
            q.wrappedValue.timeout = nil
            switch newKind {
            case .builtIn: q.wrappedValue.action = .builtIn(BuiltInQuickAction.micMute.rawValue)
            case .command: q.wrappedValue.action = .command([])
            case .shell: q.wrappedValue.action = .shell("")
            case .shortcut: q.wrappedValue.action = .shortcut("")
            }
        })
    }
}

/// A whole number that may be absent: an empty field is `nil` (the
/// default, shown as the placeholder).
private struct OptionalIntField: View {
    @Binding var value: Int?
    var placeholder: String
    var width: CGFloat = 56
    var invalid = false
    @State private var text = ""

    private var parsed: Int?? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return .some(nil) }
        return Int(t).map { .some($0) }
    }

    var body: some View {
        FDTextField(placeholder, text: $text, width: width, invalid: invalid || parsed == nil)
            .onAppear { text = value.map(String.init) ?? "" }
            .onChange(of: text) { _, _ in
                if let p = parsed, p != value { value = p }
            }
            .onChange(of: value) { _, new in
                if parsed != .some(new) { text = new.map(String.init) ?? "" }
            }
    }
}

struct DictationTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TabTitle(text: "Dictation")
            FieldRow(label: "Portuguese", issues: model.issues("dictation.pt")) {
                HotkeyField(text: $model.draft.dictation.pt, invalid: model.hasIssue("dictation.pt"))
            }
            FieldRow(label: "English", issues: model.issues("dictation.en")) {
                HotkeyField(text: $model.draft.dictation.en, invalid: model.hasIssue("dictation.en"))
            }
            FieldRow(label: "Command", issues: model.issues(under: JSONPath("dictation.command"))) {
                CommandField(command: $model.draft.dictation.command, placeholder: "empty: dictation is off")
            }
            Note(text: "FreeDesk runs \"<command> start\", then \"<command> stop <lang>\" and pastes its output into the focused field. The key that started the recording sets the language; either key stops it. The notch bar shows the recording state.")
            Note(text: "FreeDesk registers each key as a macOS hotkey. When macOS refuses one, FreeDesk reads it with an event tap (needs Accessibility); the controls panel shows which. While another app holds macOS Secure Input (a password field, some terminals), the keys start no recording and nothing is pasted; the pt and en buttons in the controls widget still start one. Record does not see a hotkey that FreeDesk or another program already uses; type the hotkey instead.")
        }
    }
}

struct LayoutTab: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TabTitle(text: "Window layout")
            Note(text: "On every switch, windows go back to where they were when you left the workspace. The saved layout is used after a restart, a display change, or for a new window.")
            ForEach(model.draft.workspaces.indices, id: \.self) { i in
                let w = model.draft.workspaces[i]
                Card {
                    HStack {
                        Text(w.name).font(SettingsStyle.mono(11.5, .semibold))
                        Text("id: \(w.id)").font(SettingsStyle.mono(10)).foregroundStyle(SettingsStyle.faint)
                        Spacer()
                    }
                    if let layout = app.layouts.active.layout(for: w.id) {
                        let displays = Set(layout.windows.map(\.display)).count
                        Text("Saved \(Self.date(layout.savedAt)): \(layout.windows.count) windows on \(displays) display\(displays == 1 ? "" : "s")")
                            .foregroundStyle(SettingsStyle.muted)
                        HStack {
                            Button("Save layout for \(w.name)") { model.saveLayout(workspace: w.id) }
                                .buttonStyle(FDButtonStyle())
                                .disabled(!model.layoutsWritable)
                                .help("Replace the saved layout with where \(w.name)'s windows are now")
                            Button("Delete saved layout") { model.deleteLayout(workspace: w.id) }
                                .buttonStyle(FDButtonStyle(destructive: true))
                                .disabled(!model.layoutsWritable)
                                .help(model.layoutsWritable ? "Delete this workspace's saved layout"
                                      : "layouts.json has problems; fix the file first")
                        }
                    } else {
                        Text("No saved layout").foregroundStyle(SettingsStyle.muted)
                        Button("Save layout for \(w.name)") { model.saveLayout(workspace: w.id) }
                            .buttonStyle(FDButtonStyle())
                            .disabled(!model.layoutsWritable)
                            .help("Store where \(w.name)'s windows are now: display, position and size")
                    }
                }
            }
            let orphans = app.layouts.active.workspaces.filter { l in !model.draft.workspaces.contains { $0.id == l.workspace } }
            if !orphans.isEmpty {
                SectionTitle(text: "Layouts of removed workspaces")
                ForEach(orphans, id: \.workspace) { l in
                    HStack {
                        Text("id: \(l.workspace) · \(l.windows.count) windows · saved \(Self.date(l.savedAt))")
                            .foregroundStyle(SettingsStyle.muted)
                        Button("Delete") { model.deleteLayout(workspace: l.workspace) }
                            .buttonStyle(FDButtonStyle(destructive: true))
                            .disabled(!model.layoutsWritable)
                    }
                }
            }
            if !model.layoutsWritable {
                FieldMessage(text: "layouts.json has problems; saved layouts cannot be changed until the file is fixed.")
            }
            if let message = model.layoutMessage { FieldMessage(text: message) }
            Note(text: "Save layout stores each window of the workspace with its display, position and size. For the active workspace that is where the windows are now; for another workspace, where they were when it was left. Saved layouts are kept in layouts.json (right pane).")
            ForEach(app.layouts.fileIssues, id: \.self) { FieldMessage(text: "layouts.json: \($0)") }
        }
    }

    static func date(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return iso }
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy HH:mm"
        return f.string(from: d)
    }
}
