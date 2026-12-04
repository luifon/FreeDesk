import AppKit
import UniformTypeIdentifiers
import FreeDeskCore

/// Puts screenshots on the general pasteboard.
///
/// Each file is one pasteboard item with, in this order:
/// - the file's own image data (`public.png` for a PNG, `public.jpeg` for a
///   JPEG, `com.adobe.pdf` for a PDF), so apps that paste images (Orca,
///   Claude, chat apps, TextEdit) get the image as macOS wrote it;
/// - `public.tiff`, made only when an app asks for it (a TIFF of a large
///   screenshot is many megabytes), for apps that read only TIFF;
/// - the file URL, so Finder pastes the file itself.
///
/// FreeDesk remembers the pasteboard's change count after it wrote, so it
/// can show which screenshots are still on the clipboard.
@MainActor
final class ScreenshotClipboard: NSObject, NSPasteboardItemDataProvider {
    private let pasteboard: NSPasteboard
    /// What FreeDesk wrote last and the change count right after it.
    private(set) var written: (changeCount: Int, ids: Set<ScreenshotIdentity>)?
    private var tiffSources: [NSPasteboardItem: URL] = [:]

    init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

    /// Writes `files` (in `folder`). Returns false when no file could be
    /// read (for example deleted in the meantime); the clipboard is then
    /// left as it was.
    @discardableResult
    func copy(_ files: [ScreenshotFile], in folder: URL) -> Bool {
        var items: [NSPasteboardItem] = []
        var sources: [NSPasteboardItem: URL] = [:]
        for f in files {
            let url = folder.appendingPathComponent(f.name)
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
                freedeskLog("screenshots: cannot read \(f.name) for the clipboard")
                continue
            }
            let item = NSPasteboardItem()
            if let own = Self.ownType(url) { item.setData(data, forType: own) }
            if Self.ownType(url) != .tiff {
                item.setDataProvider(self, forTypes: [.tiff])
                sources[item] = url
            } else {
                item.setData(data, forType: .tiff)
            }
            item.setString(url.absoluteString, forType: .fileURL)
            items.append(item)
        }
        guard !items.isEmpty else { return false }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(items) else {
            freedeskLog("screenshots: the pasteboard refused the screenshot")
            return false
        }
        tiffSources = sources
        written = (pasteboard.changeCount, Set(files.map(\.identity)))
        return true
    }

    /// True while the pasteboard still holds what FreeDesk wrote for `id`.
    func holds(_ id: ScreenshotIdentity) -> Bool {
        guard let written, written.changeCount == pasteboard.changeCount else { return false }
        return written.ids.contains(id)
    }

    /// The pasteboard type of the file's own data.
    static func ownType(_ url: URL) -> NSPasteboard.PasteboardType? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .png) { return .png }
        if type.conforms(to: .tiff) { return .tiff }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return NSPasteboard.PasteboardType(type.identifier) }
        return nil
    }

    // MARK: NSPasteboardItemDataProvider

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        MainActor.assumeIsolated {
            guard type == .tiff, let url = tiffSources[item], let image = NSImage(contentsOf: url),
                  let tiff = image.tiffRepresentation else { return }
            item.setData(tiff, forType: .tiff)
        }
    }

    nonisolated func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        MainActor.assumeIsolated { tiffSources.removeAll() }
    }
}
