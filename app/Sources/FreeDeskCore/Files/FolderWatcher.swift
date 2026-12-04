import Foundation

/// Calls `onEvent` when an entry of the folder at `url` is added, removed
/// or renamed, and when the folder itself is deleted or renamed.
///
/// A kqueue source (`DispatchSource.makeFileSystemObjectSource`) on the
/// folder reports `.write` for any change of its entry list. Changes to the
/// content of a file in the folder are not reported; a caller that waits for
/// a file to be completely written lists the folder again after a delay
/// (`ScreenshotTracker`).
///
/// After the folder is deleted or renamed, the watcher reports
/// `.folderGone` once and stops; the caller starts a new watcher when the
/// folder exists again. All work runs on `queue`; `onEvent` is called there.
public final class FolderWatcher: @unchecked Sendable {
    public enum Event: Sendable { case changed, folderGone }

    public let url: URL
    private let queue: DispatchQueue
    private let onEvent: @Sendable (Event) -> Void
    private var source: DispatchSourceFileSystemObject?

    public init(url: URL, queue: DispatchQueue, onEvent: @escaping @Sendable (Event) -> Void) {
        self.url = url
        self.queue = queue
        self.onEvent = onEvent
    }

    deinit { source?.cancel() }

    /// Starts watching. Returns false when the folder cannot be opened.
    @discardableResult
    public func start() -> Bool {
        guard source == nil else { return true }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return false }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        s.setEventHandler { [weak self, weak s] in
            guard let self, let s, !s.isCancelled else { return }
            if !s.data.intersection([.delete, .rename]).isEmpty {
                s.cancel()
                self.onEvent(.folderGone)
            } else {
                self.onEvent(.changed)
            }
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
        return true
    }

    /// Stops watching; no event is delivered after the stop has run on
    /// `queue`.
    public func stop() {
        let s = source
        source = nil
        queue.async { s?.cancel() }
    }
}
