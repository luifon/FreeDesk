import AppKit
import ImageIO
import FreeDeskCore

/// Small images of the listed screenshots, made on a background queue with
/// ImageIO (`CGImageSourceCreateThumbnailAtIndex`), so a 4K screenshot is
/// not decoded at full size. One image per file identity and modification
/// time; images of files no longer listed are dropped.
@MainActor
final class ScreenshotThumbnails {
    static let maxPixels = 360

    private struct Key: Hashable { var id: ScreenshotIdentity; var modified: Date }
    private var images: [Key: NSImage] = [:]
    private var loading: Set<Key> = []
    private let queue = DispatchQueue(label: "dev.freedesk.screenshot-thumbnails", qos: .utility)
    var onLoad: (() -> Void)?

    func image(for f: ScreenshotFile) -> NSImage? { images[Key(id: f.identity, modified: f.modified)] }

    /// Starts loading the images of `files` that are missing and drops the
    /// others.
    func load(_ files: [ScreenshotFile], in folder: URL) {
        let keys = Set(files.map { Key(id: $0.identity, modified: $0.modified) })
        images = images.filter { keys.contains($0.key) }
        for f in files {
            let key = Key(id: f.identity, modified: f.modified)
            guard images[key] == nil, !loading.contains(key) else { continue }
            loading.insert(key)
            let url = folder.appendingPathComponent(f.name)
            queue.async {
                let cg = Self.makeThumbnail(url)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self else { return }
                        self.loading.remove(key)
                        guard let cg else { return }
                        self.images[key] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                        self.onLoad?()
                    }
                }
            }
        }
    }

    /// Sets an image directly (synthetic screenshots of `FREEDESK_MOCK=1`).
    func set(_ image: NSImage, for f: ScreenshotFile) { images[Key(id: f.identity, modified: f.modified)] = image }

    nonisolated static func makeThumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return image }
        // PDF and other formats ImageIO does not thumbnail: draw with AppKit.
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, CGFloat(maxPixels) / max(image.size.width, image.size.height))
        let size = NSSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        var rect = NSRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}
