import SwiftUI
import FreeDeskCore

extension Workspace {
    static let placeholder = Workspace(id: "", name: "", shortcut: "")
}

struct WorkspacesTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TabTitle(text: "Workspaces")
            ForEach(model.draft.workspaces.indices, id: \.self) { i in
                WorkspaceCard(model: model, index: i)
            }
            ForEach(model.issues("workspaces"), id: \.self) { FieldMessage(text: $0.message) }
            HStack {
                Button("Add workspace") { addWorkspace() }.buttonStyle(FDButtonStyle())
            }
            Note(text: "Names, shortcuts, apps and widgets can be changed here or in config.json; each change appears in the other at once. The id stays the same when the name changes: saved layouts refer to it.")
        }
    }

    private func addWorkspace() {
        let ids = Set(model.draft.workspaces.map(\.id))
        var n = model.draft.workspaces.count + 1
        while ids.contains("workspace-\(n)") { n += 1 }
        let used = Set(model.draft.workspaces.compactMap { try? Hotkey.parse($0.shortcut) })
        let shortcut = (1...9).map { "cmd+opt+\($0)" }.first { (try? Hotkey.parse($0)).map { !used.contains($0) } ?? false } ?? ""
        model.draft.workspaces.append(Workspace(id: "workspace-\(n)", name: "Workspace \(n)", shortcut: shortcut,
                                                apps: ["com.apple.finder"], widgets: ["workspace"]))
    }
}

private struct WorkspaceCard: View {
    @ObservedObject var model: SettingsModel
    let index: Int

    private var w: Binding<Workspace> { $model.draft.workspaces.element(index, fallback: .placeholder) }
    private var base: JSONPath { JSONPath("workspaces").appending(index) }

    var body: some View {
        Card {
            HStack {
                Text("Workspace \(index + 1)").font(SettingsStyle.mono(11.5, .semibold))
                Text("id: \(w.wrappedValue.id)").font(SettingsStyle.mono(10)).foregroundStyle(SettingsStyle.faint)
                    .help("The id stays the same when the name changes; saved layouts and window records use it.")
                Spacer()
                IconButton(symbol: "arrow.up", help: "Move up") { move(-1) }.disabled(index == 0)
                IconButton(symbol: "arrow.down", help: "Move down") { move(1) }
                    .disabled(index == model.draft.workspaces.count - 1)
                IconButton(symbol: "trash", help: "Remove this workspace", destructive: true) {
                    model.draft.workspaces.remove(at: index)
                }
                .disabled(model.draft.workspaces.count <= 1)
            }
            ForEach(model.issues(base.appending("id")), id: \.self) { FieldMessage(text: "id: " + $0.message) }
            FieldRow(label: "Name", issues: model.issues(base.appending("name"))) {
                FDTextField("Name", text: w.name, width: 260, invalid: !model.issues(base.appending("name")).isEmpty)
            }
            FieldRow(label: "Shortcut", issues: model.issues(base.appending("shortcut"))) {
                HotkeyField(text: w.shortcut, invalid: !model.issues(base.appending("shortcut")).isEmpty)
            }
            FieldRow(label: "Apps (Dock order)", issues: model.issues(under: base.appending("apps"))) {
                appChips
            }
            FieldRow(label: "Widgets (Dock order)", issues: model.issues(under: base.appending("widgets"))) {
                widgetChips
            }
            FieldRow(label: "Folders", issues: model.issues(under: base.appending("folders"))) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(w.wrappedValue.folders.indices, id: \.self) { f in
                        HStack(spacing: 6) {
                            FDTextField("~/path", text: w.folders.element(f, fallback: FolderEntry(path: "", label: "")).path)
                            FDTextField("Label", text: w.folders.element(f, fallback: FolderEntry(path: "", label: "")).label, width: 120)
                            IconButton(symbol: "minus", help: "Remove this folder", destructive: true) {
                                w.wrappedValue.folders.remove(at: f)
                            }
                        }
                    }
                    Button("Add folder…") {
                        if let path = SystemCatalog.chooseFolder() {
                            w.wrappedValue.folders.append(FolderEntry(path: path, label: URL(fileURLWithPath: path).lastPathComponent))
                        }
                    }
                    .buttonStyle(FDButtonStyle())
                }
            }
            FieldRow(label: "Links", issues: model.issues(under: base.appending("links"))) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(w.wrappedValue.links.indices, id: \.self) { l in
                        HStack(spacing: 6) {
                            FDTextField("https://…", text: w.links.element(l, fallback: LinkEntry(url: "", label: "")).url)
                            FDTextField("Label", text: w.links.element(l, fallback: LinkEntry(url: "", label: "")).label, width: 120)
                            IconButton(symbol: "minus", help: "Remove this link", destructive: true) {
                                w.wrappedValue.links.remove(at: l)
                            }
                        }
                    }
                    Button("Add link") { w.wrappedValue.links.append(LinkEntry(url: "https://", label: "")) }
                        .buttonStyle(FDButtonStyle())
                }
            }
        }
    }

    private func move(_ delta: Int) {
        let target = index + delta
        guard model.draft.workspaces.indices.contains(target) else { return }
        model.draft.workspaces.swapAt(index, target)
    }

    /// The workspace's apps in Dock order (on), then other apps it could add
    /// (off): apps of other workspaces, instance rules, and running apps.
    private var appChips: some View {
        let current = w.wrappedValue.apps
        var others: [String] = []
        for entry in model.draft.workspaces.flatMap(\.apps)
            + model.draft.dock.instances.map({ Workspace.instancePrefix + $0.id })
            + SystemCatalog.runningRegularApps()
        where !current.contains(entry) && !others.contains(entry) {
            others.append(entry)
        }
        return VStack(alignment: .leading, spacing: 4) {
            WrapLayout(spacing: 4) {
                ForEach(current, id: \.self) { entry in
                    Chip(label: SystemCatalog.entryName(entry, config: model.draft), isOn: true) { toggleApp(entry) }
                        .help("\(entry) — click to remove; right-click to move")
                        .contextMenu { moveMenu(entry, in: \.apps) }
                }
                ForEach(others, id: \.self) { entry in
                    Chip(label: SystemCatalog.entryName(entry, config: model.draft), isOn: false) { toggleApp(entry) }
                        .help("\(entry) — click to add")
                }
            }
            Button("Add app…") {
                if let id = SystemCatalog.chooseApp(), !w.wrappedValue.apps.contains(id) { w.wrappedValue.apps.append(id) }
            }
            .buttonStyle(FDButtonStyle())
        }
    }

    private var widgetChips: some View {
        let current = w.wrappedValue.widgets
        let all = ConfigValidator.knownWidgetIds(model.draft)
        let others = all.filter { !current.contains($0) }
        return WrapLayout(spacing: 4) {
            ForEach(current, id: \.self) { id in
                Chip(label: id, isOn: true) { w.wrappedValue.widgets.removeAll { $0 == id } }
                    .help("Click to remove; right-click to move")
                    .contextMenu { moveMenu(id, in: \.widgets) }
            }
            ForEach(others, id: \.self) { id in
                Chip(label: id, isOn: false) { w.wrappedValue.widgets.append(id) }
                    .help("Click to add")
            }
        }
    }

    private func toggleApp(_ entry: String) {
        if let i = w.wrappedValue.apps.firstIndex(of: entry) { w.wrappedValue.apps.remove(at: i) }
        else { w.wrappedValue.apps.append(entry) }
    }

    @ViewBuilder
    private func moveMenu(_ entry: String, in list: WritableKeyPath<Workspace, [String]>) -> some View {
        Button("Move earlier") { shift(entry, in: list, by: -1) }
        Button("Move later") { shift(entry, in: list, by: 1) }
        Button("Move to the start") { shift(entry, in: list, by: -1000) }
        Button("Move to the end") { shift(entry, in: list, by: 1000) }
    }

    private func shift(_ entry: String, in list: WritableKeyPath<Workspace, [String]>, by delta: Int) {
        var items = w.wrappedValue[keyPath: list]
        guard let i = items.firstIndex(of: entry) else { return }
        items.remove(at: i)
        items.insert(entry, at: max(0, min(items.count, i + delta)))
        w.wrappedValue[keyPath: list] = items
    }
}
