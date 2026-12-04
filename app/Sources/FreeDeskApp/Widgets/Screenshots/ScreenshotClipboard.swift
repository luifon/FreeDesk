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
/// The file data is read on a background queue (`load`); only the write to
/// the pasteboard runs on the main thread. FreeDesk remembers the change
/// count after its write (`ClipboardOwnership`), so it shows which
/// screenshots are still on the clipboard and never rewrites the clipboard
/// after something else was copied.
@MainActor
final class ScreenshotClipboard: NSObject, NSPasteboardItemDataProvider {
    /// One file, read and ready to write.
    struct Payload: Sendable {
        let file: ScreenshotFile
        let url: URL
        let data: Data
    }

    private let pasteboard: NSPasteboard
    private(set) var ownership = ClipboardOwnership()
    private var tiffSources: [NSPasteboardItem: URL] = [:]
    private static let readQueue = DispatchQueue(label: "dev.freedesk.screenshot-clipboard", qos: .userInitiated)

    init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

    var changeCount: Int { pasteboard.changeCount }

    /// Reads the files. Call off the main thread. Files that cannot be read
    /// (deleted in the meantime) are left out.
    nonisolated static func load(_ files: [ScreenshotFile], in folder: URL) -> [Payload] {
        files.compactMap { f in
            let url = folder.appendingPathComponent(f.name)
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
                freedeskLog("screenshots: cannot read \(f.name) for the clipboard")
                return nil
            }
            return Payload(file: f, url: url, data: data)
        }
    }

    /// Reads `files` on a background queue, then writes them on the main
    /// thread when `stillWanted` (checked at that moment) is true.
    func copyLater(_ files: [ScreenshotFile], in folder: URL, stillWanted: @escaping @MainActor () -> Bool = { true },
                   done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        Self.readQueue.async {
            let payloads = Self.load(files, in: folder)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard stillWanted() else { done(false); return }
                    done(self.write(payloads))
                }
            }
        }
    }

    /// Writes read files. Returns false when there is nothing to write or
    /// the pasteboard refused; the clipboard is then left as it was.
    @discardableResult
    func write(_ payloads: [Payload]) -> Bool {
        guard !payloads.isEmpty else { return false }
        var items: [NSPasteboardItem] = []
        var sources: [NSPasteboardItem: URL] = [:]
        for p in payloads {
            let item = NSPasteboardItem()
            let own = Self.ownType(p.url)
            if let own { item.setData(p.data, forType: own) }
            if own != .tiff {
                item.setDataProvider(self, forTypes: [.tiff])
                sources[item] = p.url
            }
            item.setString(p.url.absoluteString, forType: .fileURL)
            items.append(item)
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(items) else {
            freedeskLog("screenshots: the pasteboard refused the screenshot")
            return false
        }
        tiffSources = sources
        ownership.wrote(Set(payloads.map(\.file.identity)), changeCount: pasteboard.changeCount)
        return true
    }

    /// True while the pasteboard still holds what FreeDesk wrote for `id`.
    func holds(_ id: ScreenshotIdentity) -> Bool { ownership.holds(id, currentChangeCount: pasteboard.changeCount) }

    /// True while a late member of `group` may rewrite the clipboard.
    func mayExtend(_ group: [ScreenshotFile]) -> Bool { ownership.mayExtend(group, currentChangeCount: pasteboard.changeCount) }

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
