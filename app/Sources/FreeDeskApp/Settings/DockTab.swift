import SwiftUI
import FreeDeskCore

struct DockTab: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var macDockStatus = MacDockStatus.shared
    private var dock: Binding<DockSettings> { $model.draft.dock }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TabTitle(text: "Dock")
            FieldRow(label: "Show the Dock on") {
                FDPicker(options: [(DockSettings.Displays.one, "one display"), (.every, "every display")],
                         selection: dock.displays, width: 220)
            }
            FieldRow(label: "Display", issues: model.issues("dock.display")) {
                FDPicker(options: displayOptions, selection: dock.display, width: 320)
                    .disabled(dock.wrappedValue.displays == .every)
            }
            FieldRow(label: "Visibility") {
                FDPicker(options: [(DockSettings.Visibility.alwaysHiddenInFullScreen, "Always, hidden in full screen"),
                                   (.autoHide, "Hidden until the pointer reaches the edge")],
                         selection: dock.visibility, width: 320)
            }
            FieldRow(label: "Windows") {
                FDCheckbox(label: "Keep other windows above the Dock (needs Accessibility)", isOn: dock.keepWindowsOffDock)
            }
            FieldRow(label: "Add widgets") {
                FDCheckbox(label: "Show the + widget tile at the end of the Dock", isOn: dock.addWidgetTile)
            }

            SectionTitle(text: "Never show these apps")
            ForEach(dock.wrappedValue.hideApps.indices, id: \.self) { i in
                let rule = dock.hideApps.element(i, fallback: HideRule(kind: .bundleId, value: ""))
                let issues = model.issues(under: JSONPath("dock.hideApps").appending(i))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        FDPicker(options: [(HideRule.Kind.bundleId, "bundle id is"), (.namePattern, "name contains")],
                                 selection: rule.kind, width: 140)
                        FDTextField(rule.wrappedValue.kind == .bundleId ? "com.example.app" : "Name", text: rule.value,
                                    width: 300, invalid: !issues.isEmpty)
                        IconButton(symbol: "minus", help: "Remove this rule", destructive: true) {
                            dock.wrappedValue.hideApps.remove(at: i)
                        }
                    }
                    ForEach(issues, id: \.self) { FieldMessage(text: $0.message) }
                }
            }
            HStack {
                Button("Add rule") { dock.wrappedValue.hideApps.append(HideRule(kind: .namePattern, value: "")) }
                Button("Add app…") {
                    if let id = SystemCatalog.chooseApp() { dock.wrappedValue.hideApps.append(HideRule(kind: .bundleId, value: id)) }
                }
            }
            .buttonStyle(FDButtonStyle())

            SectionTitle(text: "Regular instances")
            Note(text: "A process of an app whose start arguments contain the given text gets its own Dock entry, for example a browser started with its own profile folder.")
            ForEach(dock.wrappedValue.instances.indices, id: \.self) { i in
                InstanceCard(model: model, index: i)
            }
            Button("Add instance") {
                let ids = Set(dock.wrappedValue.instances.map(\.id))
                var n = dock.wrappedValue.instances.count + 1
                while ids.contains("instance-\(n)") { n += 1 }
                dock.wrappedValue.instances.append(InstanceRule(id: "instance-\(n)", label: "Instance \(n)",
                                                                bundleId: "", argumentContains: ""))
            }
            .buttonStyle(FDButtonStyle())

            SectionTitle(text: "Apps shown as a widget")
            Note(text: "The app's Dock icon is replaced by the widget tile. A click opens the widget; a double click brings the app forward.")
            ForEach(dock.wrappedValue.appWidgets.indices, id: \.self) { i in
                let entry = dock.appWidgets.element(i, fallback: AppWidget(bundleId: "", widget: ""))
                let path = JSONPath([.key("dock"), .key("appWidgets"), .key(entry.wrappedValue.bundleId)])
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        FDTextField("com.example.app", text: entry.bundleId, width: 220)
                        Text(SystemCatalog.appName(entry.wrappedValue.bundleId)).foregroundStyle(SettingsStyle.muted)
                            .frame(width: 100, alignment: .leading).lineLimit(1)
                        Text("shown as").foregroundStyle(SettingsStyle.muted)
                        FDPicker(options: ConfigValidator.knownWidgetIds(model.draft).map { ($0, $0) }, selection: entry.widget, width: 140)
                        IconButton(symbol: "minus", help: "Show the app's icon again", destructive: true) {
                            dock.wrappedValue.appWidgets.remove(at: i)
                        }
                    }
                    ForEach(model.issues(path), id: \.self) { FieldMessage(text: $0.message) }
                }
            }
            Button("Add app…") {
                if let id = SystemCatalog.chooseApp() { dock.wrappedValue.appWidgets.append(AppWidget(bundleId: id, widget: "spotify")) }
            }
            .buttonStyle(FDButtonStyle())

            SectionTitle(text: "App labels")
            Note(text: "The name that shows above an app's icon while the pointer is on it. Without an entry it is the app's name.")
            ForEach(dock.wrappedValue.appLabels.indices, id: \.self) { i in
                let entry = dock.appLabels.element(i, fallback: AppLabel(bundleId: "", label: ""))
                let path = JSONPath([.key("dock"), .key("appLabels"), .key(entry.wrappedValue.bundleId)])
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        FDTextField("com.example.app", text: entry.bundleId, width: 220)
                        Text(SystemCatalog.appName(entry.wrappedValue.bundleId)).foregroundStyle(SettingsStyle.muted)
                            .frame(width: 100, alignment: .leading).lineLimit(1)
                        Text("label").foregroundStyle(SettingsStyle.muted)
                        FDTextField("Label", text: entry.label, width: 120)
                        IconButton(symbol: "minus", help: "Use the default label", destructive: true) {
                            dock.wrappedValue.appLabels.remove(at: i)
                        }
                    }
                    ForEach(model.issues(path), id: \.self) { FieldMessage(text: $0.message) }
                }
            }
            Button("Add app…") {
                if let id = SystemCatalog.chooseApp() {
                    let name = SystemCatalog.appName(id)
                    dock.wrappedValue.appLabels.append(AppLabel(bundleId: id, label: DockLabels.defaultLabel(for: name)))
                }
            }
            .buttonStyle(FDButtonStyle())

            Note(text: "Apps that quit leave the Dock unless they are pinned in the workspace. Downloads and Trash are not shown.")

            SectionTitle(text: "macOS Dock")
            Note(text: "While FreeDesk runs, the macOS Dock is hidden (autohide with a 1000-second delay). FreeDesk restores your earlier macOS Dock settings when it quits; after a crash, FreeDeskDockGuard restores them.")
            if let problem = macDockStatus.problem { FieldMessage(text: problem) }
            HStack {
                Button("Turn off FreeDesk…") { TurnOff.confirmAndRun() }
                    .buttonStyle(FDButtonStyle())
                Text("Same as the freedesk-off command; freedesk-on turns it on again.").foregroundStyle(SettingsStyle.muted)
            }
        }
    }

    private var displayOptions: [(String, String)] {
        var options: [(String, String)] = [("built-in", "Built-in display"), ("main", "Main display (menu bar)")]
        let displays = SystemCatalog.displays()
        let labels = DisplayLabels.labels(displays)
        for d in displays { options.append((d.value, labels[d.value] ?? d.name)) }
        let current = dock.wrappedValue.display
        if !options.contains(where: { $0.0 == current }) {
            options.append((current, current.hasPrefix("uuid:") ? "Not connected (\(current.dropFirst(5).prefix(8))…)" : current))
        }
        return options
    }
}

private struct InstanceCard: View {
    @ObservedObject var model: SettingsModel
    let index: Int

    private var rule: Binding<InstanceRule> {
        $model.draft.dock.instances.element(index, fallback: InstanceRule(id: "", label: "", bundleId: "", argumentContains: ""))
    }
    private var base: JSONPath { JSONPath("dock.instances").appending(index) }

    var body: some View {
        Card {
            HStack {
                Text(rule.wrappedValue.label.isEmpty ? "Instance" : rule.wrappedValue.label).font(SettingsStyle.mono(11.5, .semibold))
                Spacer()
                IconButton(symbol: "trash", help: "Remove this instance rule", destructive: true) {
                    let id = rule.wrappedValue.id
                    model.draft.dock.instances.remove(at: index)
                    // Workspaces that listed the instance would no longer be valid.
                    for w in model.draft.workspaces.indices {
                        model.draft.workspaces[w].removeApp(.instance(id))
                    }
                    model.draft.windowRules.removeAll { $0.app == .instance(id) }
                }
            }
            field("Id", "id") { FDTextField("job-search", text: rule.id, width: 200, invalid: bad("id")) }
            field("Label", "label") { FDTextField("Label", text: rule.label, width: 260, invalid: bad("label")) }
            field("App (bundle id)", "bundleId") {
                HStack(spacing: 6) {
                    FDTextField("com.google.Chrome", text: rule.bundleId, width: 220, invalid: bad("bundleId"))
                    Button("Choose…") { if let id = SystemCatalog.chooseApp() { rule.wrappedValue.bundleId = id } }
                        .buttonStyle(FDButtonStyle())
                }
            }
            field("Argument contains", "argumentContains") {
                FDTextField("--user-data-dir=…", text: rule.argumentContains, invalid: bad("argumentContains"))
            }
            field("Icon file", "icon") {
                HStack(spacing: 6) {
                    FDTextField("the app's icon", text: Binding(
                        get: { rule.wrappedValue.icon ?? "" },
                        set: { rule.wrappedValue.icon = $0.isEmpty ? nil : $0 }), invalid: bad("icon"))
                    Button("Choose…") { if let p = SystemCatalog.chooseFile() { rule.wrappedValue.icon = p } }
                        .buttonStyle(FDButtonStyle())
                }
            }
            field("Start command", "start") {
                CommandField(command: rule.startCommand, placeholder: "empty: start the app normally")
            }
        }
    }

    private func bad(_ key: String) -> Bool { !model.issues(under: base.appending(key)).isEmpty }

    private func field<C: View>(_ label: String, _ key: String, @ViewBuilder _ content: @escaping () -> C) -> some View {
        FieldRow(label: label, issues: model.issues(under: base.appending(key)), content: content)
    }
}
