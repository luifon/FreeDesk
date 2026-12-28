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
                Button("Add workspace") { model.addWorkspace() }.buttonStyle(FDButtonStyle())
            }
            Note(text: "Names, shortcuts and each workspace's Dock list (apps, groups, widgets, folders and links in one order) can be changed here, in config.json, or by dragging in the Dock; each change appears in the others at once. The id stays the same when the name changes: saved layouts refer to it.")
            WindowRulesSection(model: model)
        }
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
                if model.activeWorkspace == w.wrappedValue.id {
                    Text("● active").font(SettingsStyle.mono(10.5)).foregroundStyle(SettingsStyle.muted)
                        .help("The workspace that is shown now")
                } else if model.base.workspaces.contains(where: { $0.id == w.wrappedValue.id }) {
                    Button("Switch to") { model.switchTo(workspace: w.wrappedValue.id) }
                        .buttonStyle(FDButtonStyle())
                        .help("Minimize the active workspace's windows and restore this workspace's windows")
                }
                IconButton(symbol: "arrow.up", help: "Move up") { move(-1) }.disabled(index == 0)
                IconButton(symbol: "arrow.down", help: "Move down") { move(1) }
                    .disabled(index == model.draft.workspaces.count - 1)
                IconButton(symbol: "trash", help: "Remove this workspace and its saved layout", destructive: true) {
                    model.removeWorkspace(at: index)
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
            FieldRow(label: "Dock (in order)", issues: model.issues(base.appending("items"))) {
                DockItemsEditor(model: model, workspaceIndex: index)
            }
        }
    }

    private func move(_ delta: Int) {
        let target = index + delta
        guard model.draft.workspaces.indices.contains(target) else { return }
        model.draft.workspaces.swapAt(index, target)
    }

}

/// The workspace's Dock list (`items`): one row per app, instance, group,
/// widget, folder or link, in Dock order. Each row can move up and down
/// (right-click: to the start or the end) and be removed. An app can form a
/// group with another app or join a group; a group's name is a text field
/// and a click on one of its apps takes it out of the group.
struct DockItemsEditor: View {
    @ObservedObject var model: SettingsModel
    let workspaceIndex: Int

    private var w: Binding<Workspace> { $model.draft.workspaces.element(workspaceIndex, fallback: .placeholder) }
    private var path: JSONPath { JSONPath("workspaces").appending(workspaceIndex).appending("items") }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(w.wrappedValue.items.enumerated()), id: \.offset) { i, item in
                row(i, item)
            }
            addButtons
        }
    }

    @ViewBuilder
    private func row(_ i: Int, _ item: DockItem) -> some View {
        let issues = model.issues(under: path.appending(i))
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 6) {
                Text(kindLabel(item))
                    .font(SettingsStyle.mono(10))
                    .foregroundStyle(SettingsStyle.faint)
                    .frame(width: 58, alignment: .leading)
                content(i, item)
                Spacer(minLength: 4)
                IconButton(symbol: "arrow.up", help: "Move earlier in the Dock") { move(i, to: i - 1) }.disabled(i == 0)
                IconButton(symbol: "arrow.down", help: "Move later in the Dock") { move(i, to: i + 1) }
                    .disabled(i == w.wrappedValue.items.count - 1)
                IconButton(symbol: "minus", help: removeHelp(item), destructive: true) {
                    if case .widget(let id) = item {
                        model.draft = WidgetCatalog.settingShown(false, id: id, in: w.wrappedValue.id, config: model.draft)
                    } else if w.wrappedValue.items.indices.contains(i) {
                        w.wrappedValue.items.remove(at: i)
                    }
                }
            }
            .contextMenu {
                Button("Move to the start") { move(i, to: 0) }
                Button("Move to the end") { move(i, to: w.wrappedValue.items.count - 1) }
            }
            ForEach(issues, id: \.self) { FieldMessage(text: $0.message) }
        }
    }

    @ViewBuilder
    private func content(_ i: Int, _ item: DockItem) -> some View {
        switch item {
        case .app(let ref):
            Text(SystemCatalog.entryName(ref.value, config: model.draft))
                .font(SettingsStyle.control).foregroundStyle(SettingsStyle.ink)
                .help(ref.value)
            groupMenu(for: ref)
        case .group(let g):
            FDTextField("Group name", text: groupName(i), width: 140, invalid: !model.issues(path.appending(i).appending("name")).isEmpty)
            WrapLayout(spacing: 4) {
                ForEach(g.apps, id: \.self) { app in
                    Chip(label: SystemCatalog.entryName(app.value, config: model.draft), isOn: true) {
                        w.wrappedValue.takeOutOfGroup(app)
                    }
                    .help("\(app.value) — click to take it out of the group (it follows the group in the Dock)")
                }
            }
        case .widget(let id):
            Text(WidgetCatalog.entry(id)?.name ?? id).font(SettingsStyle.control).foregroundStyle(SettingsStyle.ink)
                .help("Widget id: \(id)")
        case .folder:
            FDTextField("~/path", text: folder(i).path)
            FDTextField("Label", text: folder(i).label, width: 110)
        case .link:
            FDTextField("https://…", text: link(i).url)
            FDTextField("Label", text: link(i).label, width: 110)
        }
    }

    /// "Group…": a new group with another app of the list, or one of the
    /// workspace's groups.
    @ViewBuilder
    private func groupMenu(for ref: AppRef) -> some View {
        let ws = w.wrappedValue
        let apps = ws.items.compactMap(\.appRef).filter { !$0.same(ref) }
        if !apps.isEmpty || !ws.groups.isEmpty {
            Menu("Group…") {
                if !apps.isEmpty {
                    Section("New group with") {
                        ForEach(apps, id: \.self) { other in
                            Button(SystemCatalog.entryName(other.value, config: model.draft)) { w.wrappedValue.group(ref, with: other) }
                        }
                    }
                }
                if !ws.groups.isEmpty {
                    Section("Add to group") {
                        ForEach(ws.groups) { g in
                            Button(g.name) { w.wrappedValue.add(ref, toGroup: g.id) }
                        }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(SettingsStyle.mono(10.5))
            .help("Put this app into a group")
        }
    }

    private var addButtons: some View {
        let ws = w.wrappedValue
        var candidates: [String] = []
        for entry in model.draft.workspaces.flatMap({ $0.allApps.map(\.value) })
            + model.draft.dock.instances.map({ Workspace.instancePrefix + $0.id })
            + SystemCatalog.runningRegularApps()
        where ws.location(of: AppRef(value: entry)) == nil && !candidates.contains(entry) {
            candidates.append(entry)
        }
        let widgets = WidgetCatalog.dockEntries(in: model.draft).filter {
            !WidgetCatalog.isShown($0.id, in: ws.id, config: model.draft)
        }
        return HStack(spacing: 6) {
            Button("Add app…") {
                if let id = SystemCatalog.chooseApp(), w.wrappedValue.location(of: .bundle(id)) == nil {
                    w.wrappedValue.items.append(.app(.bundle(id)))
                }
            }
            .buttonStyle(FDButtonStyle())
            if !candidates.isEmpty {
                Menu("Add listed app") {
                    ForEach(candidates, id: \.self) { entry in
                        Button(SystemCatalog.entryName(entry, config: model.draft)) {
                            w.wrappedValue.items.append(.app(AppRef(value: entry)))
                        }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().font(SettingsStyle.control)
                .help("Apps of other workspaces, instance rules and running apps")
            }
            if !widgets.isEmpty {
                Menu("Add widget") {
                    ForEach(widgets) { entry in
                        Button(entry.name) {
                            model.draft = WidgetCatalog.settingShown(true, id: entry.id, in: ws.id, config: model.draft)
                        }
                    }
                    Divider()
                    Button("Widget gallery (what each widget does)…") { model.tab = .gallery }
                }
                .menuStyle(.borderlessButton).fixedSize().font(SettingsStyle.control)
            }
            Button("Add folder…") {
                if let path = SystemCatalog.chooseFolder() {
                    w.wrappedValue.items.append(.folder(FolderEntry(path: path, label: URL(fileURLWithPath: path).lastPathComponent)))
                }
            }
            .buttonStyle(FDButtonStyle())
            Button("Add link") { w.wrappedValue.items.append(.link(LinkEntry(url: "https://", label: ""))) }
                .buttonStyle(FDButtonStyle())
        }
    }

    private func kindLabel(_ item: DockItem) -> String {
        switch item {
        case .app(.bundle): return "app"
        case .app(.instance): return "instance"
        case .group: return "group"
        case .widget: return "widget"
        case .folder: return "folder"
        case .link: return "link"
        }
    }

    private func removeHelp(_ item: DockItem) -> String {
        if case .group = item { return "Remove the group and its apps from this workspace's Dock" }
        return "Remove from this workspace's Dock"
    }

    private func move(_ from: Int, to: Int) {
        var items = w.wrappedValue.items
        guard items.indices.contains(from), items.indices.contains(to), from != to else { return }
        let item = items.remove(at: from)
        items.insert(item, at: to)
        w.wrappedValue.items = items
    }

    private func groupName(_ i: Int) -> Binding<String> {
        Binding(get: { w.wrappedValue.items.indices.contains(i) ? (w.wrappedValue.items[i].group?.name ?? "") : "" },
                set: { name in
                    guard w.wrappedValue.items.indices.contains(i), case .group(var g) = w.wrappedValue.items[i] else { return }
                    g.name = name
                    w.wrappedValue.items[i] = .group(g)
                })
    }

    private func folder(_ i: Int) -> Binding<FolderEntry> {
        Binding(get: {
            if w.wrappedValue.items.indices.contains(i), case .folder(let f) = w.wrappedValue.items[i] { return f }
            return FolderEntry(path: "", label: "")
        }, set: { f in
            guard w.wrappedValue.items.indices.contains(i), case .folder = w.wrappedValue.items[i] else { return }
            w.wrappedValue.items[i] = .folder(f)
        })
    }

    private func link(_ i: Int) -> Binding<LinkEntry> {
        Binding(get: {
            if w.wrappedValue.items.indices.contains(i), case .link(let l) = w.wrappedValue.items[i] { return l }
            return LinkEntry(url: "", label: "")
        }, set: { l in
            guard w.wrappedValue.items.indices.contains(i), case .link = w.wrappedValue.items[i] else { return }
            w.wrappedValue.items[i] = .link(l)
        })
    }
}
