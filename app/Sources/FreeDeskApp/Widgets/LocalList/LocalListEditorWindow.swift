import AppKit
import FreeDeskCore
import SwiftUI

/// The window that adds or edits one item of a local list: title,
/// description, tag, "Do on", deadline, and whether the item is open,
/// waiting or deferred (until a day). Edit also has Delete, which asks
/// again before it removes the item from the file. The window stays open
/// with the message when Save or Delete fails.
@MainActor
final class LocalListEditorWindow: NSObject, NSWindowDelegate {
    enum Result {
        case add(LocalList.Draft)
        case update(id: String, version: String, LocalList.Draft)
        case delete(id: String, version: String)
    }

    private var window: NSWindow?

    /// Shows the window for `item` (nil: a new item). `commit` applies the
    /// result and returns a failure message, or nil when it was saved.
    func show(listTitle: String, item: LocalList.Item?, knownTags: [String], commit: @escaping (Result) -> String?) {
        let model = LocalListEditorModel(item: item, knownTags: knownTags)
        let view = LocalListEditorView(model: model, listTitle: listTitle,
                                       commit: { [weak self] result in
                                           let failure = commit(result)
                                           if failure == nil { self?.window?.close() }
                                           return failure
                                       },
                                       cancel: { [weak self] in self?.window?.close() })
        let w = window ?? {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(srgbRed: 0x0a / 255, green: 0x0a / 255, blue: 0x0a / 255, alpha: 1)
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            return w
        }()
        w.title = item == nil ? "Add to \(listTitle)" : "Edit item"
        w.contentView = NSHostingView(rootView: view)
        w.setContentSize(w.contentView?.fittingSize ?? NSSize(width: 560, height: 520))
        if window == nil { w.center() }
        window = w
        // The same activation as Settings: the panel that asked is in a
        // non-activating window, so another app is active.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
        }
    }
}

@MainActor
final class LocalListEditorModel: ObservableObject {
    let item: LocalList.Item?
    let knownTags: [String]
    @Published var draft: LocalList.Draft
    @Published var hasPlanned: Bool
    @Published var hasDue: Bool
    @Published var planned: Date
    @Published var due: Date
    @Published var deferredUntil: Date
    @Published var failure: String?
    @Published var confirmingDelete = false

    init(item: LocalList.Item?, knownTags: [String]) {
        self.item = item
        self.knownTags = knownTags
        let d = item.map(LocalList.Draft.init) ?? LocalList.Draft()
        draft = d
        let cal = Calendar.current
        let today = Date()
        hasPlanned = d.plannedOn != nil
        hasDue = d.due != nil
        planned = d.plannedOn.flatMap { ItemEditDay.date($0, calendar: cal) } ?? today
        due = d.due.flatMap { ItemEditDay.date($0, calendar: cal) } ?? today
        deferredUntil = d.deferredUntil.flatMap { ItemEditDay.date($0, calendar: cal) }
            ?? cal.date(byAdding: .day, value: 7, to: today) ?? today
    }

    /// The draft with the dates of the date pickers.
    var finalDraft: LocalList.Draft {
        let cal = Calendar.current
        var d = draft
        d.plannedOn = hasPlanned ? ItemEditDay.string(from: planned, calendar: cal) : nil
        d.due = hasDue ? ItemEditDay.string(from: due, calendar: cal) : nil
        d.deferredUntil = d.status == .deferred ? ItemEditDay.string(from: deferredUntil, calendar: cal) : nil
        return d
    }
}

private struct LocalListEditorView: View {
    @ObservedObject var model: LocalListEditorModel
    let listTitle: String
    let commit: (LocalListEditorWindow.Result) -> String?
    let cancel: () -> Void

    private let labelWidth: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.item == nil ? "New item" : "Edit item")
                .font(SettingsStyle.mono(14)).foregroundStyle(SettingsStyle.amber)
            row("Title") { FDTextField("What needs to be done", text: $model.draft.title) }
            row("Description") {
                TextEditor(text: $model.draft.body)
                    .font(SettingsStyle.control)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: 110)
                    .background(RoundedRectangle(cornerRadius: 5).fill(SettingsStyle.field))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(SettingsStyle.line2, lineWidth: 1))
            }
            row("Tag") {
                VStack(alignment: .leading, spacing: 4) {
                    FDTextField("for example Home", text: $model.draft.tag, width: 200)
                    if !model.knownTags.isEmpty {
                        WrapLayout(spacing: 4) {
                            ForEach(model.knownTags, id: \.self) { t in
                                Chip(label: t, isOn: model.draft.tag == t) { model.draft.tag = model.draft.tag == t ? "" : t }
                            }
                        }
                    }
                }
            }
            row("Do on") { dateRow(isOn: $model.hasPlanned, date: $model.planned) }
            row("Deadline") { dateRow(isOn: $model.hasDue, date: $model.due) }
            row("State") {
                HStack(spacing: 8) {
                    FDPicker(options: [(LocalList.Status.open, "open"), (.waiting, "waiting"), (.deferred, "deferred until")],
                             selection: $model.draft.status, width: 150)
                    if model.draft.status == .deferred {
                        DatePicker("", selection: $model.deferredUntil, displayedComponents: .date)
                            .labelsHidden().datePickerStyle(.field).fixedSize()
                    }
                }
            }
            if let failure = model.failure {
                Text(failure).font(SettingsStyle.control).foregroundStyle(SettingsStyle.bad)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if let item = model.item {
                    if model.confirmingDelete {
                        Text("Delete this item from the list file?").font(SettingsStyle.control).foregroundStyle(SettingsStyle.ink)
                        Button("Delete") { run(.delete(id: item.id, version: item.version)) }
                            .buttonStyle(FDButtonStyle(destructive: true))
                        Button("Keep") { model.confirmingDelete = false }.buttonStyle(FDButtonStyle())
                    } else {
                        Button("Delete…") { model.confirmingDelete = true }.buttonStyle(FDButtonStyle(destructive: true))
                    }
                }
                Spacer()
                Button("Cancel") { cancel() }.buttonStyle(FDButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save") { save() }.buttonStyle(FDButtonStyle(selected: true)).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(width: 560)
        .background(SettingsStyle.bg)
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(SettingsStyle.control).foregroundStyle(SettingsStyle.muted).frame(width: labelWidth, alignment: .leading)
            content()
        }
    }

    private func dateRow(isOn: Binding<Bool>, date: Binding<Date>) -> some View {
        HStack(spacing: 8) {
            FDCheckbox(label: isOn.wrappedValue ? "" : "none", isOn: isOn)
            if isOn.wrappedValue {
                DatePicker("", selection: date, displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.field).fixedSize()
            }
        }
    }

    private func save() {
        if let item = model.item {
            run(.update(id: item.id, version: item.version, model.finalDraft))
        } else {
            run(.add(model.finalDraft))
        }
    }

    private func run(_ r: LocalListEditorWindow.Result) {
        model.failure = commit(r)
    }
}
