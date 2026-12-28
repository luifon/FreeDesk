import FreeDeskCore
import SwiftUI
import Combine

/// Settings › Widget gallery: one card per widget (`WidgetCatalog`) with a
/// sample of its tile, what it does, what it needs, and one button per
/// workspace that adds the widget to that workspace's Dock or removes it.
/// A new install opens Settings here once, with the welcome note.
struct GalleryTab: View {
    @ObservedObject var model: SettingsModel

    private let columns = [GridItem(.adaptive(minimum: 250), spacing: 12, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TabTitle(text: "Widget gallery")
            if notchFirst { notchSection }
            if model.showWelcome {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Welcome to FreeDesk.")
                        .font(SettingsStyle.mono(12, .semibold)).foregroundStyle(SettingsStyle.amber)
                    Text("These are the widgets you can put in your Dock. A card with a blue border is in at least one workspace. "
                         + "Click a workspace name on a card to add the widget to that workspace's Dock, or to remove it. "
                         + "This page opens again from the Dock's right-click menu (Add widgets…) and from Settings.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Close this note") { model.showWelcome = false }.buttonStyle(FDButtonStyle())
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).fill(SettingsStyle.amber.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(SettingsStyle.amber.opacity(0.7), lineWidth: 1))
            } else {
                Note(text: "Click a workspace name on a card to add the widget to that workspace's Dock, or to remove it. "
                     + "The order in the Dock is changed by dragging there or in Settings › Workspaces.")
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(WidgetCatalog.dockEntries(in: model.draft)) { entry in
                    GalleryCard(model: model, entry: entry)
                }
            }
            .padding(.top, 6)
            if !notchFirst { notchSection }
        }
    }

    /// `FREEDESK_GALLERY_FIRST=notch` shows the notch pages above the
    /// widgets, for screenshots.
    private var notchFirst: Bool { ProcessInfo.processInfo.environment["FREEDESK_GALLERY_FIRST"] == "notch" }

    @ViewBuilder private var notchSection: some View {
        SectionTitle(text: "Notch pages")
        Note(text: "Pages of the panel that opens below the notch bar. The meetings page is built in; the pages here need a program that writes their data. A page shows once its data file exists. The order is set in Settings › Widgets › Notch.")
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(WidgetCatalog.notchPages) { entry in
                NotchPageCard(model: model, entry: entry)
            }
        }
    }
}

private struct NotchPageCard: View {
    @ObservedObject var model: SettingsModel
    let entry: WidgetCatalogEntry

    private var on: Bool { WidgetCatalog.isNotchPage(entry.id, config: model.draft) }

    /// The producer has written the page's file.
    private var hasData: Bool {
        let file = model.draft.widgets.custom.first { $0.id == entry.id }?.file ?? entry.customWidget?.file ?? ""
        return !file.isEmpty && FileManager.default.fileExists(atPath: FreeDeskPaths.standard.widgetFile(file).path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetTilePreview(sample: entry.sample)
                .frame(maxWidth: .infinity, minHeight: 86)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black))
            Text(entry.name).font(SettingsStyle.mono(13, .semibold))
            Text(entry.summary).foregroundStyle(SettingsStyle.muted).fixedSize(horizontal: false, vertical: true)
            if hasData {
                Text("Its data file exists: the page shows when it is in the notch.")
                    .font(SettingsStyle.control).foregroundStyle(Color(hex: 0x73e9ac))
                    .fixedSize(horizontal: false, vertical: true)
            } else if let setup = entry.whenMissing {
                Text("To set it up: \(setup.detail)")
                    .font(SettingsStyle.control).foregroundStyle(SettingsStyle.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if model.draft.notch.enabled {
                Button(on ? "✓ In the notch" : "+ Show in the notch") {
                    model.draft = on ? WidgetCatalog.removingNotchPage(entry.id, in: model.draft)
                        : WidgetCatalog.addingNotchPage(entry.id, in: model.draft)
                }
                .buttonStyle(FDButtonStyle(selected: on))
                .help(on ? "Remove the \(entry.name) page from the notch panel" : "Add the \(entry.name) page to the notch panel")
            } else {
                // The notch is off: no page shows, so the card does not
                // report the page as shown and offers to turn the notch on.
                Text(WidgetCatalog.notchPageState(entry.id, config: model.draft) == .listedNotchOff
                     ? "The notch bar is off, so this page does not show (it is in the notch's pages)."
                     : "The notch bar is off (Settings › Widgets › Notch), so no notch page shows.")
                    .font(SettingsStyle.control).foregroundStyle(SettingsStyle.warn)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Turn the notch on and show \(entry.name)") {
                    model.draft = WidgetCatalog.addingNotchPage(entry.id, in: model.draft, turningNotchOn: true)
                }
                .buttonStyle(FDButtonStyle())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x141416)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? SettingsStyle.ok : SettingsStyle.line2, lineWidth: 1))
    }
}

private struct GalleryCard: View {
    @ObservedObject var model: SettingsModel
    let entry: WidgetCatalogEntry

    private var shownAnywhere: Bool {
        model.draft.workspaces.contains { WidgetCatalog.isShown(entry.id, in: $0.id, config: model.draft) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetTilePreview(sample: entry.sample)
                .frame(maxWidth: .infinity, minHeight: 86)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black))
            Text(entry.name).font(SettingsStyle.mono(13, .semibold))
            Text(entry.summary).foregroundStyle(SettingsStyle.muted).fixedSize(horizontal: false, vertical: true)
            Text("Needs: \(entry.needs ?? "nothing")")
                .font(SettingsStyle.control)
                .foregroundStyle(entry.needsSetup ? SettingsStyle.warn : Color(hex: 0x73e9ac))
                .fixedSize(horizontal: false, vertical: true)
            WrapLayout(spacing: 6) {
                ForEach(model.draft.workspaces) { ws in
                    let on = WidgetCatalog.isShown(entry.id, in: ws.id, config: model.draft)
                    Button(on ? "✓ \(ws.name)" : "+ \(ws.name)") {
                        model.draft = WidgetCatalog.settingShown(!on, id: entry.id, in: ws.id, config: model.draft)
                    }
                    .buttonStyle(FDButtonStyle(selected: on))
                    .help(on ? "Remove \(entry.name) from the \(ws.name) Dock" : "Add \(entry.name) to the end of the \(ws.name) Dock")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x141416)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(shownAnywhere ? SettingsStyle.ok : SettingsStyle.line2, lineWidth: 1))
    }
}

/// Shared Dock picker and gallery preview. AI usage draws the actual tile.
struct WidgetTilePreview: View {
    let sample: WidgetCatalogEntry.Sample

    var body: some View {
        Group {
            switch sample {
            case .aiUsage:
                ScrollView(.horizontal) {
                    UsageTilePreview()
                        .fixedSize()
                        .frame(minWidth: 204)
                        .accessibilityLabel("Provider quotas from Orca")
                }
                .frame(maxWidth: 204, minHeight: 62, maxHeight: 62)
            case .text(let label, let value):
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(SettingsStyle.mono(9.5)).tracking(0.8).foregroundStyle(SettingsStyle.muted)
                    Text(value).font(SettingsStyle.mono(12.5)).foregroundStyle(SettingsStyle.ink)
                }
                .padding(.horizontal, 10)
                .frame(height: 62)
                .fixedSize()
            case .icon(let symbol, let label):
                VStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(SettingsStyle.ink)
                    Text(label).font(SettingsStyle.mono(9.5)).foregroundStyle(SettingsStyle.muted)
                }
                .frame(width: 70, height: 62)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0x151517)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: 0x333333), lineWidth: 1))
        .help(sample == .aiUsage ? "Provider quotas remaining" : "A sample of the tile, with invented values")
    }
}

private struct UsageTilePreview: NSViewRepresentable {
    final class Face: NSView {
        let widget = AIUsageWidget()
        var updates: AnyCancellable?
        override var intrinsicContentSize: NSSize {
            NSSize(width: widget.tileFace.tileWidth, height: 62)
        }

        override func draw(_ dirtyRect: NSRect) {
            widget.tileFace.drawTile(in: bounds, hovering: false, open: false)
        }
    }

    func makeNSView(context: Context) -> Face {
        let face = Face()
        face.widget.configure(.defaults, mock: RunMode.usesSyntheticData)
        face.updates = face.widget.tileChanged.sink { [weak face] in
            face?.invalidateIntrinsicContentSize()
            face?.needsDisplay = true
        }
        face.widget.setInUse(true)
        return face
    }
    static func dismantleNSView(_ face: Face, coordinator: ()) {
        face.updates = nil
        face.widget.setInUse(false)
    }

    func updateNSView(_ nsView: Face, context: Context) {}
}
