import Combine
import FreeDeskCore
import SwiftUI

/// Settings › Widgets › Date groups: for each task list, which date groups
/// its panel shows, where each range ends and which groups start folded. The
/// dates beside each group are computed as the panel computes them
/// (`DateGroupPlan`), so they show the effect of a change at once.
struct DateGroupsSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        ForEach(model.draft.widgets.custom.indices, id: \.self) { i in
            DateGroupsEditor(model: model, index: i)
        }
    }
}

private struct DateGroupsEditor: View {
    @ObservedObject var model: SettingsModel
    let index: Int
    /// What the widget file says; `nil` without a readable list.
    private struct ListFile { var title: String; var grouped: Bool; var cards: Bool }
    @State private var file: ListFile?
    /// The day for which the dates are shown.
    @State private var now = Date()

    private var widget: CustomWidget {
        model.draft.widgets.custom.indices.contains(index) ? model.draft.widgets.custom[index] : CustomWidget(id: "", file: "")
    }
    private var groups: Binding<DateGroupSettings> {
        $model.draft.widgets.custom.element(index, fallback: CustomWidget(id: "", file: "")).dateGroups
    }
    private var base: JSONPath { JSONPath("widgets.custom").appending(index).appending("dateGroups") }

    /// The list FreeDesk keeps itself, a file that asks for date groups, and
    /// Needs me also before its file exists.
    private var applies: Bool { file?.grouped == true || widget.source == .localList || widget.id == "needs-me" }
    /// Only cards can be folded.
    private var canFold: Bool { file?.cards != false }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if applies { content }
        }
        .onAppear { now = Date(); loadFile() }
        .onChange(of: widget.file) { _, _ in loadFile() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in now = Date() }
    }

    @ViewBuilder private var content: some View {
        let plan = DateGroupPlan(groups.wrappedValue, now: now)
        SectionTitle(text: "Date groups · \(file?.title ?? "Needs me")")
        if file?.grouped == false, widget.source == .file {
            Text("These settings have no effect yet: the program that writes \(widget.file) does not give the dates of the tasks (groupBy and schedule in docs/widgets.md). The panel shows the groups of the file.")
                .font(SettingsStyle.mono(10.5))
                .foregroundStyle(SettingsStyle.warn)
                .fixedSize(horizontal: false, vertical: true)
        }
        Note(text: "The groups of the panel, in order. Each range starts on the day after the group above it, so every day is in one group. A group that is off gives its tasks to another group; no task is hidden. An urgent or overdue task that waits or is deferred stays in its date group.")
        VStack(alignment: .leading, spacing: 5) {
            ForEach(DateGroupSettings.Group.allCases, id: \.self) { g in row(g, plan) }
        }
        .padding(.top, 6)
        ForEach(model.issues(base.appending("ranges")) + model.issues(under: base.appending("hidden")), id: \.self) {
            FieldMessage(text: $0.message)
        }
        Button("Reset to the default groups") { groups.wrappedValue = DateGroupSettings() }
            .buttonStyle(FDButtonStyle())
            .disabled(groups.wrappedValue == DateGroupSettings())
            .padding(.top, 4)
        if canFold { Note(text: "\"Start folded\" shows only the heading and the count until you click the heading. FreeDesk remembers the groups you fold or open in the panel. While a group is folded, the panel says how many tasks are folded and has a Show all button.") }
    }

    private func row(_ g: DateGroupSettings.Group, _ plan: DateGroupPlan) -> some View {
        let s = groups.wrappedValue
        let section = plan.sections.first { $0.group == g }
        let problems = g.rangeIndex.map { model.issues(under: base.appending("ranges").appending($0)) } ?? []
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                FDCheckbox(label: g.rangeIndex == nil ? Self.name(g) : "Next", isOn: Binding(
                    get: { !s.hidden.contains(g) },
                    set: { groups.wrappedValue.setHidden(g, !$0) }))
                    .disabled(!s.canHide(g))
                    .help(s.canHide(g) ? "Show this group" : "One group with dates must stay on")
                    .frame(width: g.rangeIndex == nil ? 208 : 58, alignment: .leading)
                if let i = g.rangeIndex {
                    HStack(spacing: 6) {
                        IntField(value: span(i).count, width: 50, invalid: !problems.isEmpty)
                        FDPicker(options: [(.days, "days"), (.months, "months")], selection: span(i).unit, width: 84)
                    }
                    .frame(width: 142, alignment: .leading)
                }
                Text(holds(g, section, plan))
                    .font(SettingsStyle.control)
                    .foregroundStyle(section == nil ? SettingsStyle.faint : SettingsStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if section != nil, canFold {
                    FDCheckbox(label: "Start folded", isOn: Binding(
                        get: { s.collapsed.contains(g) },
                        set: { if $0 { groups.wrappedValue.collapsed.insert(g) } else { groups.wrappedValue.collapsed.remove(g) } }))
                }
            }
            ForEach(problems, id: \.self) { FieldMessage(text: $0.message) }
        }
    }

    private func span(_ i: Int) -> Binding<DateGroupSettings.Span> {
        groups.ranges.element(i, fallback: DateGroupSettings.defaultRanges[i])
    }

    private static func name(_ g: DateGroupSettings.Group) -> String {
        switch g {
        case .overdue: return "Overdue"
        case .today: return "Today"
        case .tomorrow: return "Tomorrow"
        case .beyond: return "Beyond the last range"
        case .noDate: return "No date"
        case .waiting: return "Waiting"
        case .deferred: return "Deferred"
        case .range1, .range2, .range3, .range4: return "Next"
        }
    }

    /// What the group holds now, or where its tasks go.
    private func holds(_ g: DateGroupSettings.Group, _ section: DateGroupPlan.Section?, _ plan: DateGroupPlan) -> String {
        guard let section else { return "off: tasks go to \(plan.destination(of: g) ?? "another group")" }
        if let detail = section.detail { return detail }
        switch g {
        case .overdue: return "the deadline has passed"
        case .today: return section.last == 0 ? "and a do-on day that has passed" : "every date"
        case .noDate: return "neither a do-on day nor a deadline"
        case .waiting: return "waiting or blocked"
        case .deferred: return "until the deferral ends"
        case .tomorrow: return ""
        default: return section.title == "All dates" ? "every date" : "no days: the group above ends later"
        }
    }

    private func loadFile() {
        let w = widget
        guard !w.file.isEmpty else { file = nil; return }
        let url = model.app.paths.widgetFile(w.file)
        DispatchQueue.global(qos: .userInitiated).async {
            var found: ListFile?
            if let d = WidgetDecoder.load(contentsOf: url, expectedId: w.id).document, case .list(let p)? = d.panel {
                found = ListFile(title: d.title, grouped: p.groupsBySchedule, cards: p.style == .cards)
            }
            DispatchQueue.main.async { file = found }
        }
    }
}
