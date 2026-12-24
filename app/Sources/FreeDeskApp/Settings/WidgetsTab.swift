import Combine
import SwiftUI
import FreeDeskCore

struct WidgetsTab: View {
    @ObservedObject var model: SettingsModel
    /// The Mac's time and time zone: the offsets next to each city change
    /// with it (minute boundary, time zone change, wake), as in the panel.
    @ObservedObject var clock: LocalClock = SystemClock.shared
    /// The event calendars macOS reports, for the "Calendars shown" list.
    @StateObject private var calendarTitles = CalendarTitlesSource()
    private var w: Binding<WidgetSettings> { $model.draft.widgets }

    /// `dock.appWidgets` has `com.spotify.client → spotify`.
    private var spotifyAsWidget: Binding<Bool> {
        Binding(
            get: { model.draft.dock.appWidgets.contains { $0.bundleId == spotifyBundleId && $0.widget == BuiltInWidget.spotify.rawValue } },
            set: { on in
                model.draft.dock.appWidgets.removeAll { $0.bundleId == spotifyBundleId }
                if on { model.draft.dock.appWidgets.append(AppWidget(bundleId: spotifyBundleId, widget: BuiltInWidget.spotify.rawValue)) }
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TabTitle(text: "Widgets")

            DateGroupsSection(model: model)

            SectionTitle(text: "Notch")
            FieldRow(label: "Notch bar") {
                FDCheckbox(label: "Show the bar around the camera notch and its panel", isOn: $model.draft.notch.enabled)
            }
            Note(text: model.draft.notch.enabled
                 ? "The bar shows the next meeting or the dictation state; hover over it to open the pages below."
                 : "Off: FreeDesk shows nothing in the menu bar. The pages below are kept and come back when the bar is turned on. Settings stays available from the Dock's right-click menu and by opening FreeDesk again.")
            FieldRow(label: "Pages, in order", issues: model.issues(under: JSONPath("notch.pages"))) {
                WrapLayout(spacing: 4) {
                    ForEach(model.draft.notch.pages, id: \.self) { page in
                        Chip(label: page, isOn: true) { model.draft.notch.pages.removeAll { $0 == page } }
                            .help("Click to remove; right-click to move")
                            .contextMenu {
                                Button("Move earlier") { movePage(page, by: -1) }
                                Button("Move later") { movePage(page, by: 1) }
                            }
                    }
                    ForEach(NotchSettings.availablePages(model.draft.widgets).filter { !model.draft.notch.pages.contains($0) }, id: \.self) { page in
                        Chip(label: page, isOn: false) { model.draft.notch.pages.append(page) }.help("Click to add")
                    }
                }
            }
            Note(text: "A page without data (no news file, for example) is not shown.")

            SectionTitle(text: "System status")
            FieldRow(label: "CPU amber / red ≥", issues: model.issues(under: JSONPath("widgets.system.cpu"))) {
                pair(w.system.cpu, unit: "%", invalid: model.hasIssue("widgets.system.cpu"))
            }
            FieldRow(label: "Memory") {
                Text("macOS memory pressure (normal / warning / critical)").foregroundStyle(SettingsStyle.muted)
            }
            FieldRow(label: "Free storage amber / red <", issues: model.issues(under: JSONPath("widgets.system.storageFreeGB"))) {
                pair(w.system.storageFreeGB, unit: "GB", invalid: model.hasIssue("widgets.system.storageFreeGB"))
            }

            SectionTitle(text: "Clocks")
            ForEach(w.wrappedValue.clocks.indices, id: \.self) { i in
                let clock = w.clocks.element(i, fallback: CityClock(city: "", short: "", timeZone: ""))
                let base = JSONPath("widgets.clocks").appending(i)
                let issues = model.issues(under: base)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        FDTextField("City", text: clock.city, width: 160, invalid: !model.issues(base.appending("city")).isEmpty)
                        FDTextField("NY", text: clock.short, width: 56, invalid: !model.issues(base.appending("short")).isEmpty)
                        FDTextField("America/New_York", text: clock.timeZone, width: 200,
                                    invalid: !model.issues(base.appending("timeZone")).isEmpty)
                        Text(offset(clock.wrappedValue.timeZone)).foregroundStyle(SettingsStyle.muted)
                        IconButton(symbol: "minus", help: "Remove this city", destructive: true) { w.wrappedValue.clocks.remove(at: i) }
                    }
                    ForEach(issues, id: \.self) { FieldMessage(text: $0.message) }
                }
            }
            Button("Add city") { w.wrappedValue.clocks.append(CityClock(city: "", short: "", timeZone: "")) }
                .buttonStyle(FDButtonStyle())

            SectionTitle(text: "Calendar")
            FieldRow(label: "Colors file", issues: model.issues("widgets.calendar.colorsFile")) {
                HStack(spacing: 6) {
                    FDTextField("each calendar's own color", text: Binding(
                        get: { w.wrappedValue.calendar.colorsFile ?? "" },
                        set: { w.wrappedValue.calendar.colorsFile = $0.isEmpty ? nil : $0 }))
                    Button("Choose…") { if let p = SystemCatalog.chooseFile() { w.wrappedValue.calendar.colorsFile = p } }
                        .buttonStyle(FDButtonStyle())
                }
            }
            Note(text: "A JSON object that maps calendar titles to colors, for example { \"Work\": \"#4d9fff\" }. Calendars that it does not name use their own color.")

            ForEach(w.wrappedValue.calendar.calendars.indices, id: \.self) { i in
                let entry = w.calendar.calendars.element(i, fallback: CalendarOverride(title: ""))
                let base = JSONPath("widgets.calendar.calendars").appending(entry.wrappedValue.title)
                let issues = model.issues(under: base)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        FDTextField("Calendar title", text: entry.title, width: 240,
                                    invalid: !model.issues(base).isEmpty,
                                    onCommit: { w.wrappedValue.calendar.mergeDuplicateTitles() })
                        FDTextField("Short name", text: optional(entry.name), width: 110,
                                    invalid: !model.issues(base.appending("name")).isEmpty)
                        FDTextField("#4d9fff", text: optional(entry.color), width: 80,
                                    invalid: !model.issues(base.appending("color")).isEmpty)
                        IconButton(symbol: "minus", help: "Remove this calendar", destructive: true) {
                            w.wrappedValue.calendar.calendars.remove(at: i)
                        }
                    }
                    ForEach(issues, id: \.self) { FieldMessage(text: $0.message) }
                }
            }
            Button("Add calendar name or color") { w.wrappedValue.calendar.calendars.append(CalendarOverride(title: "", name: "")) }
                .buttonStyle(FDButtonStyle())
            Note(text: "A short name replaces the calendar title in the Dock tile, the legend and the meeting list; calendars with the same name share one legend entry. A color here wins over the colors file.")

            FieldRow(label: "Calendars shown") {
                CalendarVisibilityList(config: $model.draft, source: calendarTitles)
            }
            Note(text: "Every event calendar that macOS reports, except birthday calendars, which FreeDesk never shows. Turn off Show to hide a calendar: its meetings are left out of the Dock tile, the calendar panel and the notch, and never turn them amber or red. A hidden calendar stays in this list, marked hidden; turn Show on to see it again. Hiding a calendar in the panel's legend hides it only in the panel.")

            SectionTitle(text: "Screenshots")
            FieldRow(label: "Folder", issues: model.issues("widgets.screenshots.folder")) {
                HStack(spacing: 6) {
                    FDTextField("~/Pictures/Screenshots", text: w.screenshots.folder, width: 300,
                                invalid: model.hasIssue("widgets.screenshots.folder"))
                    Button("Choose…") { if let p = SystemCatalog.chooseFolder() { w.wrappedValue.screenshots.folder = p } }
                        .buttonStyle(FDButtonStyle())
                }
            }
            FieldRow(label: "Clipboard") { FDCheckbox(label: "Copy each one to the clipboard", isOn: w.screenshots.copyToClipboard) }
            FieldRow(label: "Show the last", issues: model.issues("widgets.screenshots.keep")) {
                IntField(value: w.screenshots.keep, invalid: model.hasIssue("widgets.screenshots.keep"))
                Text("screenshots").foregroundStyle(SettingsStyle.muted)
            }
            FieldRow(label: "macOS") {
                FDCheckbox(label: "Save ⇧⌘3 / ⇧⌘4 screenshots to this folder, with no floating preview",
                           isOn: w.screenshots.changeMacOSSettings)
            }
            Note(text: "FreeDesk makes the folder when it is missing, and copies each new screenshot in it to the clipboard while a workspace shows the screenshots widget. The macOS setting changes the macOS screenshot location and turns off the floating preview, so the file exists at once. FreeDesk saves your earlier macOS values first; turning this off, removing the widget from every workspace, or freedesk-off puts them back. Screenshots taken to the clipboard (⌃⇧⌘4) write no file and are not listed.")
            ScreenshotStatusRow()

            SectionTitle(text: "Quick note")
            FieldRow(label: "Quick note") { FDCheckbox(label: "Show the quick-note widget", isOn: w.quickNote.enabled) }

            SectionTitle(text: "Focus timer")
            FieldRow(label: "Focus / short / long", issues: model.issues(under: JSONPath("widgets.focus"))) {
                IntField(value: w.focus.focus, invalid: model.hasIssue("widgets.focus.focus"))
                IntField(value: w.focus.short, invalid: model.hasIssue("widgets.focus.short"))
                IntField(value: w.focus.long, invalid: model.hasIssue("widgets.focus.long"))
                Text("minutes").foregroundStyle(SettingsStyle.muted)
            }
            FieldRow(label: "Long break after every") {
                IntField(value: w.focus.longEvery, invalid: model.hasIssue("widgets.focus.longEvery"))
                Text("focus phases").foregroundStyle(SettingsStyle.muted)
            }

            SectionTitle(text: "Spotify")
            FieldRow(label: "Spotify shown as") {
                FDPicker(options: [(true, "widget"), (false, "icon")], selection: spotifyAsWidget, width: 120)
            }
            Note(text: "As a widget, the Spotify tile replaces Spotify's Dock icon: a click opens the player, a double click brings Spotify forward. FreeDesk needs the Automation permission for Spotify (Settings › Permissions).")
            FieldRow(label: "Lyrics") { FDCheckbox(label: "Lyrics on the Dock tile", isOn: w.spotify.showLyrics) }
            Note(text: "On, the Spotify tile shows the line sung now and the next line in place of the track. The player panel always shows a lyrics area under the buttons when the song has timed lyrics. Timed lyrics come from LRCLIB (lrclib.net): one request per new track, with the track name, artist, album and length, cached in ~/Library/Application Support/FreeDesk/lyrics-cache/. Lyrics are looked up only while the panel is open or this is on. The same switch is in the Spotify panel and in the tile's right-click menu.")

            SectionTitle(text: "Your own widgets")
            Note(text: "Each one reads a file that a local program writes in the FreeDesk widget format, in ~/Library/Application Support/FreeDesk/widgets/.")
            ForEach(w.wrappedValue.custom.indices, id: \.self) { i in
                CustomWidgetRow(model: model, index: i)
            }
            Button("Add widget") {
                let ids = Set(w.wrappedValue.custom.map(\.id))
                var n = w.wrappedValue.custom.count + 1
                while ids.contains("widget-\(n)") { n += 1 }
                w.wrappedValue.custom.append(CustomWidget(id: "widget-\(n)", file: "widget-\(n).widget.json"))
            }
            .buttonStyle(FDButtonStyle())

            SectionTitle(text: "Widget actions")
            Note(text: "Commands that a widget item's buttons run. A widget file can only name one of these ids; it cannot supply a command. {itemId} and {itemVersion} are replaced by the item's values; {field:<key>} by a field of the button's inline editor.")
            ForEach(Array(model.draft.actions.enumerated()), id: \.offset) { i, _ in
                ActionRow(model: model, index: i)
            }
            ForEach(model.issues("actions"), id: \.self) { FieldMessage(text: $0.message) }
            Button("Add action") {
                let ids = Set(model.draft.actions.map(\.id))
                var n = model.draft.actions.count + 1
                while ids.contains("action-\(n)") { n += 1 }
                model.draft.actions.append(ConfiguredAction(id: "action-\(n)", command: []))
            }
            .buttonStyle(FDButtonStyle())
        }
    }

    private func movePage(_ page: String, by delta: Int) {
        var pages = model.draft.notch.pages
        guard let i = pages.firstIndex(of: page) else { return }
        pages.remove(at: i)
        pages.insert(page, at: max(0, min(pages.count, i + delta)))
        model.draft.notch.pages = pages
    }

    private func pair(_ value: Binding<ThresholdPair>, unit: String, invalid: Bool) -> some View {
        HStack(spacing: 6) {
            IntField(value: value.amber, invalid: invalid)
            IntField(value: value.red, invalid: invalid)
            Text(unit).foregroundStyle(SettingsStyle.muted)
        }
    }

    private func offset(_ zone: String) -> String {
        guard let tz = TimeZone(identifier: zone) else { return "" }
        let r = clock.reading
        return CityClocks.offsetText(CityClocks.offset(tz, from: r.zone, at: r.now))
    }

    /// A text binding for an optional value: an empty field removes it.
    private func optional(_ b: Binding<String?>) -> Binding<String> {
        Binding(get: { b.wrappedValue ?? "" }, set: { b.wrappedValue = $0.isEmpty ? nil : $0 })
    }
}

private struct CustomWidgetRow: View {
    @ObservedObject var model: SettingsModel
    let index: Int

    private var c: Binding<CustomWidget> {
        $model.draft.widgets.custom.element(index, fallback: CustomWidget(id: "", file: ""))
    }
    private var base: JSONPath { JSONPath("widgets.custom").appending(index) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                FDTextField("id", text: c.id, width: 120, invalid: !model.issues(base.appending("id")).isEmpty)
                FDTextField("file.widget.json", text: c.file, width: 190, invalid: !model.issues(base.appending("file")).isEmpty)
                ForEach(CustomWidget.Surface.allCases, id: \.self) { s in
                    Chip(label: s.rawValue, isOn: c.wrappedValue.surfaces.contains(s)) {
                        if let i = c.wrappedValue.surfaces.firstIndex(of: s) { c.wrappedValue.surfaces.remove(at: i) }
                        else { c.wrappedValue.surfaces.append(s) }
                    }
                }
                FDCheckbox(label: "hide dismissed until changed", isOn: c.dismissUntilChanged)
                IconButton(symbol: "minus", help: "Remove this widget", destructive: true) {
                    let id = c.wrappedValue.id
                    model.draft.widgets.custom.remove(at: index)
                    for w in model.draft.workspaces.indices { model.draft.workspaces[w].removeWidget(id) }
                    model.draft.dock.appWidgets.removeAll { $0.widget == id }
                }
            }
            ForEach(model.issues(under: base), id: \.self) { FieldMessage(text: $0.message) }
            TagColorsEditor(model: model, index: index)
        }
    }
}

/// The colors of a custom widget's row tags (`tagColors`): one line per
/// configured tag, and the tags of the current widget file that have no
/// color yet as chips to add.
private struct TagColorsEditor: View {
    @ObservedObject var model: SettingsModel
    let index: Int
    /// The tags of the widget file as it was when Settings showed it.
    @State private var fileTags: [String] = []

    private var c: Binding<CustomWidget> {
        $model.draft.widgets.custom.element(index, fallback: CustomWidget(id: "", file: ""))
    }
    private var base: JSONPath { JSONPath("widgets.custom").appending(index).appending("tagColors") }

    private var missing: [String] {
        let configured = Set(c.wrappedValue.tagColors.map(\.tag))
        return fileTags.filter { !configured.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !c.wrappedValue.tagColors.isEmpty || !missing.isEmpty {
                Text("Tag colors").foregroundStyle(SettingsStyle.muted).padding(.top, 2)
            }
            ForEach(c.wrappedValue.tagColors.indices, id: \.self) { i in
                let entry = c.tagColors.element(i, fallback: TagColor(tag: "", color: ""))
                HStack(spacing: 6) {
                    ColorPicker("", selection: swatch(entry.color), supportsOpacity: false)
                        .labelsHidden()
                        .frame(width: 28)
                        .help("Choose the color")
                    FDTextField("Tag", text: entry.tag, width: 150, invalid: entry.wrappedValue.tag.trimmingCharacters(in: .whitespaces).isEmpty)
                    FDTextField("#62dcff", text: entry.color, width: 80,
                                invalid: HexColor(hex: entry.wrappedValue.color) == nil || !entry.wrappedValue.color.hasPrefix("#"))
                    Text(fileTags.isEmpty || fileTags.contains(entry.wrappedValue.tag) ? "" : "not in the file now")
                        .foregroundStyle(SettingsStyle.faint)
                    IconButton(symbol: "minus", help: "Remove this tag color", destructive: true) {
                        c.wrappedValue.tagColors.remove(at: i)
                    }
                }
            }
            if !missing.isEmpty {
                HStack(spacing: 6) {
                    Text("No color yet:").foregroundStyle(SettingsStyle.faint)
                    WrapLayout(spacing: 4) {
                        ForEach(missing, id: \.self) { tag in
                            Chip(label: "+ \(tag)", isOn: false) { add(tag) }.help("Give \(tag) a color")
                        }
                    }
                }
            }
            ForEach(model.issues(under: base), id: \.self) { FieldMessage(text: $0.message) }
            if !c.wrappedValue.tagColors.isEmpty || !missing.isEmpty {
                Note(text: "A list item's tag is drawn at the start of its row in this color, and the panel's filter tags use it too. A tag without a color is gray.")
            }
        }
        .onAppear(perform: loadTags)
        .onChange(of: c.wrappedValue.file) { _ in loadTags() }
    }

    private func add(_ tag: String) {
        c.wrappedValue.tagColors.append(TagColor(tag: tag, color: TagColor.nextColor(used: c.wrappedValue.tagColors)))
    }

    /// A color picker binding for a `#rrggbb` text.
    private func swatch(_ text: Binding<String>) -> Binding<Color> {
        Binding(
            get: {
                let h = HexColor(hex: text.wrappedValue) ?? HexColor(red: 0x70, green: 0x70, blue: 0x70)
                return Color(.sRGB, red: Double(h.red) / 255, green: Double(h.green) / 255, blue: Double(h.blue) / 255)
            },
            set: { color in
                guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                text.wrappedValue = HexColor(unitRed: Double(c.redComponent), green: Double(c.greenComponent),
                                             blue: Double(c.blueComponent)).hex
            })
    }

    private func loadTags() {
        let w = c.wrappedValue
        guard !w.file.isEmpty else { fileTags = []; return }
        let url = model.app.paths.widgetFile(w.file)
        let id = w.id
        DispatchQueue.global(qos: .userInitiated).async {
            var tags: [String] = []
            if case .list(let p)? = WidgetDecoder.load(contentsOf: url, expectedId: id).document?.panel { tags = p.tags }
            DispatchQueue.main.async { fileTags = tags }
        }
    }
}

private struct ActionRow: View {
    @ObservedObject var model: SettingsModel
    let index: Int

    private var a: Binding<ConfiguredAction> {
        $model.draft.actions.element(index, fallback: ConfiguredAction(id: "", command: []))
    }
    private var base: JSONPath { JSONPath([.key("actions"), .key(a.wrappedValue.id)]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                FDTextField("tasks.done", text: a.id, width: 150)
                CommandField(command: a.command, placeholder: "program {itemId}", invalid: !model.issues(under: base).isEmpty)
                IconButton(symbol: "minus", help: "Remove this action", destructive: true) { model.draft.actions.remove(at: index) }
            }
            ForEach(model.issues(under: base), id: \.self) { FieldMessage(text: $0.message) }
        }
    }
}

// MARK: - Calendars shown

/// The event calendars macOS reports (the mock calendars with synthetic
/// data), and their names and colors, following `CalendarService.changes`.
@MainActor
final class CalendarTitlesSource: ObservableObject {
    @Published private(set) var titles: Set<String> = []
    @Published private(set) var appearance = CalendarAppearance()
    private var subscription: AnyCancellable?

    init() {
        refresh()
        subscription = CalendarService.shared.changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
    }

    private func refresh() {
        let service = CalendarService.shared
        let t = service.allCalendarTitles()
        if t != titles { titles = t }
        let a = service.appearance()
        if a != appearance { appearance = a }
    }
}

/// One row per calendar: a swatch of its color, its title, its short name,
/// and a "Show" switch. Turning Show off writes `hidden: true` for the title;
/// turning it on removes `hidden` (and the entry when nothing else is left
/// in it, `CalendarSettings.setHidden`). Hidden rows stay, marked hidden.
private struct CalendarVisibilityList: View {
    @Binding var config: FreeDeskConfig
    private var calendar: CalendarSettings { config.widgets.calendar }
    @ObservedObject var source: CalendarTitlesSource

    var body: some View {
        let rows = calendar.visibilityRows(reported: source.titles)
        VStack(alignment: .leading, spacing: 5) {
            if rows.isEmpty {
                Text("No calendars read yet. FreeDesk reads them when it has Calendars access and shows a calendar tile or the notch meetings page.")
                    .font(SettingsStyle.control).foregroundStyle(SettingsStyle.muted)
            }
            ForEach(rows, id: \.title) { row in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(nsColor: CalendarStyle.color(source.appearance.color(row.title))))
                        .frame(width: 10, height: 10)
                        .opacity(row.hidden ? 0.45 : 1)
                    Text(row.title).font(SettingsStyle.control)
                        .foregroundStyle(row.hidden ? SettingsStyle.faint : SettingsStyle.ink)
                    if let n = shownName(row) {
                        Text("shown as \(n)").font(SettingsStyle.control).foregroundStyle(SettingsStyle.muted)
                    }
                    if row.hidden {
                        Text(row.reported ? "hidden" : "hidden · not reported by macOS now")
                            .font(SettingsStyle.control).foregroundStyle(SettingsStyle.faint)
                    }
                    Spacer(minLength: 12)
                    FDCheckbox(label: "Show", isOn: Binding(
                        get: { !calendar.isHidden(row.title) },
                        set: { config.setCalendarHidden(row.title, !$0) }))
                }
            }
        }
    }

    /// The configured short name; with synthetic data, the mock's name.
    private func shownName(_ row: CalendarSettings.VisibilityRow) -> String? {
        if let n = row.name { return n }
        let n = source.appearance.name(row.title)
        return n == row.title ? nil : n
    }
}
