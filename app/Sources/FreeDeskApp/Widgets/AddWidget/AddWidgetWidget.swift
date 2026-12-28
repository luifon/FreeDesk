import AppKit
import Combine
import FreeDeskCore
import SwiftUI

/// The "+ widget" tile at the right end of each Dock (`dock.addWidgetTile`)
/// and its picker panel above the Dock: every widget of `WidgetCatalog` with
/// a sample of its tile, what it does and what it needs, and Add or Remove
/// for the active workspace. It uses the same catalog and the same edits as
/// Settings › Widget gallery. The tile is outside the arranged row
/// (`DockBarView.trailing`), so it cannot be dragged or saved in a
/// workspace. The first start of a new install opens the panel once.
@MainActor
final class AddWidgetWidget: BuiltInWidgetProvider, HostAwareWidget {
    static let id = "add-widget"
    static let tileWidth: CGFloat = 52
    static let panelSize = NSSize(width: 620, height: 560)

    var id: String { Self.id }
    weak var host: WidgetHost?
    private(set) var config = FreeDeskConfig.defaults
    /// The welcome line of a new install, shown at the next opening only.
    var showsWelcome = false
    private let tileSubject = PassthroughSubject<Void, Never>()
    let changed = PassthroughSubject<Void, Never>()
    private lazy var face = AddWidgetTileFace()

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        self.config = config
        changed.send()
    }

    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    func makePanel() -> WidgetPanelSource {
        let welcome = showsWelcome
        showsWelcome = false
        return AddWidgetPanelSource(widget: self, welcome: welcome)
    }

    /// The workspace whose Dock the picker edits: the active one.
    var workspaceId: String {
        DockRuntime.shared.workspaces?.activeId ?? config.workspaces.first?.id ?? ""
    }

    var workspaceName: String {
        config.workspaces.first { $0.id == workspaceId }?.name ?? workspaceId
    }

    var entries: [WidgetCatalogEntry] { WidgetCatalog.dockEntries(in: config) }

    func isShown(_ entry: WidgetCatalogEntry) -> Bool {
        WidgetCatalog.isShown(entry.id, in: workspaceId, config: config)
    }

    /// Adds the widget to the active workspace's Dock, or removes it, through
    /// the merging save of `config.json` (Settings shows the change).
    func toggle(_ entry: WidgetCatalogEntry) {
        let ws = workspaceId
        let on = isShown(entry)
        host?.editConfig? { c in
            WidgetCatalog.settingShown(!on, id: entry.id, in: ws, config: c)
        }
    }

    func openGallery() {
        host?.closePanel()
        DockRuntime.shared.showSettings(.gallery)
    }

    func openPermissions() {
        host?.closePanel()
        DockRuntime.shared.showSettings(.permissions)
    }

    /// The permissions without a macOS prompt that are not granted:
    /// Accessibility and Screen Recording. Calendars and Spotify Automation
    /// permissions are requested at first use.
    static func missingPermissions() -> [Permission] {
        [Permission.accessibility, .screenRecording].filter { $0.check() == .denied }
    }
}

/// The tile: a dashed border, a plus and the word "widget"; amber on hover.
@MainActor
final class AddWidgetTileFace: TileFace {
    var tileWidth: CGFloat { AddWidgetWidget.tileWidth }
    var toolTip: String? { "Add a widget to this Dock" }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        shape.lineWidth = open ? 2 : 1
        shape.setLineDash([4, 3], count: 2, phase: 0)
        let color = open || hovering ? Theme.amber : Theme.muted
        color.setStroke()
        shape.stroke()
        let plus = NSAttributedString(string: "+", attributes: [.font: NSFont.systemFont(ofSize: 20, weight: .light), .foregroundColor: color])
        let ps = plus.size()
        plus.draw(at: NSPoint(x: bounds.midX - ps.width / 2, y: bounds.midY - 2))
        let label = NSAttributedString(string: "widget", attributes: [.font: Theme.mono(9), .foregroundColor: color])
        let ls = label.size()
        label.draw(at: NSPoint(x: bounds.midX - ls.width / 2, y: bounds.minY + 8))
    }
}

@MainActor
final class AddWidgetPanelSource: WidgetPanelSource {
    let widgetId = AddWidgetWidget.id
    let view: NSView & WidgetPanelContent
    private unowned let widget: AddWidgetWidget
    var title: String { "Add a widget to \(widget.workspaceName)" }
    var headerRight: String? {
        let shown = widget.entries.filter { widget.isShown($0) }.count
        return "\(widget.entries.count) widgets · \(shown) in this Dock"
    }
    var fixedSize: NSSize? { AddWidgetWidget.panelSize }
    var drawsOwnHeader: Bool { false }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: AddWidgetWidget, welcome: Bool) {
        self.widget = widget
        view = AddWidgetPanelView(widget: widget, welcome: welcome)
    }

    func refresh() {}
    func endReasonMode() {}
}

final class AddWidgetPanelView: NSHostingView<AddWidgetList>, WidgetPanelContent {
    @MainActor init(widget: AddWidgetWidget, welcome: Bool) {
        super.init(rootView: AddWidgetList(model: AddWidgetListModel(widget: widget), welcome: welcome))
    }

    @MainActor required init(rootView: AddWidgetList) { super.init(rootView: rootView) }
    required init?(coder: NSCoder) { fatalError("not used") }

    func preferredHeight(width: CGFloat) -> CGFloat { AddWidgetWidget.panelSize.height }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class AddWidgetListModel: ObservableObject {
    let widget: AddWidgetWidget
    private var subscription: AnyCancellable?

    init(widget: AddWidgetWidget) {
        self.widget = widget
        subscription = widget.changed.sink { [weak self] in self?.objectWillChange.send() }
    }
}

struct AddWidgetList: View {
    @ObservedObject var model: AddWidgetListModel
    let welcome: Bool
    /// Read when the panel opens (`FREEDESK_TEST_MISSING_PERMISSIONS=1`
    /// shows the line as if both were missing, for screenshots).
    let missing: [Permission] = ProcessInfo.processInfo.environment["FREEDESK_TEST_MISSING_PERMISSIONS"] == "1"
        ? [.accessibility, .screenRecording] : AddWidgetWidget.missingPermissions()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if welcome {
                Text("Welcome to FreeDesk. These are the widgets for your Dock. Add or remove them here; this list opens again from the + widget tile at the end of the Dock.")
                    .font(SettingsStyle.control).foregroundStyle(SettingsStyle.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !missing.isEmpty {
                HStack(alignment: .center, spacing: 10) {
                    Text("\(missing.map(\.rawValue).joined(separator: " and ")) \(missing.count == 1 ? "is" : "are") not granted. "
                         + "macOS does not ask for \(missing.count == 1 ? "it" : "them"); until \(missing.count == 1 ? "it is" : "they are") "
                         + "granted in System Settings, these do not work: \(missing.map(\.usedBy).joined(separator: "; ")).")
                        .font(SettingsStyle.control).foregroundStyle(SettingsStyle.warn)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Settings › Permissions…") { model.widget.openPermissions() }.buttonStyle(FDButtonStyle())
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.widget.entries) { entry in
                        AddWidgetRow(entry: entry, shown: model.widget.isShown(entry)) { model.widget.toggle(entry) }
                    }
                }
            }
            HStack {
                Text("Drag a tile in the Dock to change the order.").font(SettingsStyle.mono(10)).foregroundStyle(SettingsStyle.faint)
                Spacer()
                Button("Widget gallery in Settings…") { model.widget.openGallery() }.buttonStyle(FDButtonStyle())
            }
        }
        .font(SettingsStyle.control)
        .foregroundStyle(SettingsStyle.ink)
        .environment(\.colorScheme, .dark)
    }
}

private struct AddWidgetRow: View {
    let entry: WidgetCatalogEntry
    let shown: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            WidgetTilePreview(sample: entry.sample)
                .frame(width: 240, height: 74)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).font(SettingsStyle.mono(12, .semibold))
                Text(entry.summary).foregroundStyle(SettingsStyle.muted).fixedSize(horizontal: false, vertical: true)
                Text(entry.needs.map { "Needs \($0)" } ?? "Needs nothing")
                    .foregroundStyle(entry.needsSetup ? SettingsStyle.warn : Color(hex: 0x73e9ac))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(shown ? "Remove" : "Add", action: toggle)
                .buttonStyle(FDButtonStyle(selected: !shown, destructive: shown))
                .help(shown ? "Remove \(entry.name) from this Dock" : "Add \(entry.name) to the end of this Dock")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0x1b1b1e)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(shown ? SettingsStyle.ok : SettingsStyle.line2, lineWidth: 1))
    }
}
