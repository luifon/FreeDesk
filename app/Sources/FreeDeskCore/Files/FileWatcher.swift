import Foundation

/// Calls `onChange` when the file at `url` is written, replaced, created or
/// deleted.
///
/// Two kqueue sources (`DispatchSource.makeFileSystemObjectSource`) do this:
///
/// - one on the file itself, for writes in place (`.write`, `.extend`,
///   `.attrib`) and for its removal (`.delete`, `.rename`);
/// - one on the folder, for entries that are added, removed or renamed.
///   Editors and FreeDesk itself save with "write a temporary file, then
///   rename it over the old one", which replaces the file (a new inode); the
///   file source then still watches the old, removed inode.
///
/// After every event the watcher checks the file's inode and, when it changed,
/// opens the new file and watches it again. Events within `debounce` seconds
/// are delivered as one call. The folder must exist when `start()` runs.
///
/// All work runs on `queue`; `onChange` is called there.
public final class FileWatcher: @unchecked Sendable {
    public let url: URL
    private let queue: DispatchQueue
    private let debounce: TimeInterval
    private let onChange: @Sendable () -> Void

    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var watchedInode: UInt64?
    private var pending: DispatchWorkItem?
    private var running = false
    private let queueKey = DispatchSpecificKey<UUID>()
    private let queueToken = UUID()

    public init(url: URL, queue: DispatchQueue = .main, debounce: TimeInterval = 0.05,
                onChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.queue = queue
        self.debounce = debounce
        self.onChange = onChange
        queue.setSpecific(key: queueKey, value: queueToken)
    }

    deinit {
        directorySource?.cancel()
        fileSource?.cancel()
    }

    /// Starts watching. Called on `queue`, the watch is armed before
    /// `start()` returns; called from another thread, it is armed soon after.
    public func start() {
        if DispatchQueue.getSpecific(key: queueKey) == queueToken { arm() }
        else { queue.async { [self] in arm() } }
    }

    private func arm() {
        guard !running else { return }
        running = true
        watchDirectory()
        rearmFileSource()
    }

    /// Stops watching; no `onChange` call happens after the stop has run on
    /// `queue`.
    public func stop() {
        queue.async { [self] in
            running = false
            pending?.cancel()
            pending = nil
            directorySource?.cancel()
            directorySource = nil
            fileSource?.cancel()
            fileSource = nil
            watchedInode = nil
        }
    }

    private func watchDirectory() {
        let dir = url.deletingLastPathComponent()
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .link], queue: queue)
        // Other files in the folder change too; only a change of this file's
        // identity (created, replaced, removed) counts.
        source.setEventHandler { [weak self] in
            guard let self, self.running else { return }
            if self.rearmFileSource() { self.schedule() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        directorySource = source
    }

    /// Watches the current file at `url` when its inode differs from the one
    /// being watched (or nothing is watched). Returns true when the file
    /// changed identity (created, replaced or removed).
    @discardableResult
    private func rearmFileSource() -> Bool {
        let inode = Self.inode(of: url)
        guard inode != watchedInode || (inode != nil && fileSource == nil) else { return false }
        fileSource?.cancel()
        fileSource = nil
        watchedInode = inode
        guard inode != nil else { return true }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { watchedInode = nil; return true }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: queue)
        source.setEventHandler { [weak self] in self?.handleEvent() }
        source.setCancelHandler { close(fd) }
        source.resume()
        fileSource = source
        return true
    }

    private func handleEvent() {
        guard running else { return }
        rearmFileSource()
        schedule()
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.pending = nil
            // A replace can land between the event and this call; check again.
            self.rearmFileSource()
            self.onChange()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    static func inode(of url: URL) -> UInt64? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return UInt64(st.st_ino)
    }
}
