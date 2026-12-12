import AppKit
import ApplicationServices
import Combine
import FreeDeskCore

/// FreeDesk's Dock: one window per display that the configuration names,
/// with the current workspace's pinned apps, the running apps, folders,
/// links and widget slots.
///
/// It follows `config.json` (through `AppConfig`), app launches and quits,
/// display changes, and the macOS Dock's badges (polled every 2 seconds and
/// on every app activation).
@MainActor
final class DockController {
    private let appConfig: AppConfig
    private let runningApps = RunningApps()
    private let reader = MacDockReader()
    private let keeper = WindowKeeper()
    /// The panel of an open app group.
    private(set) lazy var groupPanel = DockGroupPanel(controller: self)
    /// Window previews on hover (P4).
    let previews = WindowPreviewController()
    private var docks: [UInt32: DisplayDock] = [:]
    private var subscriptions: Set<AnyCancellable> = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var badgeTimer: Timer?
    private var fullScreenTimer: Timer?
    private var fullScreenCheckRunning = false
    /// Serial queue for accessibility calls to other apps.
    private let axQueue = DispatchQueue(label: "dev.freedesk.dock.ax")
    private var refreshWork: DispatchWorkItem?

    private var processes: [RunningProcess] = []
    private var content = DockContent()
    private var badges: [String: String] = [:]
    private var macDockSnapshot: MacDockReader.Snapshot?
    private var icons: [String: NSImage] = [:]
    /// Entries started by a click that have no process yet.
    private var launching: Set<String> = []

    /// The workspace whose apps the Dock shows; set by `WorkspaceManager`
    /// (the first workspace until it starts).
    var currentWorkspaceId: String? {
        didSet {
            guard currentWorkspaceId != oldValue else { return }
            groupPanel.close()
            scheduleRefresh()
        }
    }

    /// Window membership (P5): hides apps whose windows are all in other
    /// workspaces, and gives the "Move windows to" menu items.
    private weak var workspaces: WorkspaceManager?
    private var workspaceSubscription: AnyCancellable?

    init(appConfig: AppConfig) {
        self.appConfig = appConfig
    }

    func bind(workspaces: WorkspaceManager) {
        self.workspaces = workspaces
        workspaceSubscription = workspaces.changed.sink { [weak self] in self?.scheduleRefresh() }
        scheduleRefresh()
    }

    private var config: FreeDeskConfig { appConfig.active }

    private var workspace: Workspace {
        let all = config.workspaces
        return all.first { $0.id == currentWorkspaceId } ?? all.first
            ?? Workspace(id: "default", name: "Default", shortcut: "")
    }

    func start() {
        previews.entry = { [weak self] id in self?.entry(id) }
        appConfig.$config
            .map(\.active)
            .removeDuplicates()
            .sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &subscriptions)

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceTokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            })
        }
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readBadges() }
        })
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        // A tile's width changed: lay the row out again with the same views.
        NotificationCenter.default.addObserver(forName: DockWidgetSlots.tileWidthsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        NotificationCenter.default.addObserver(forName: DockWidgetSlots.tilesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for dock in self.docks.values { dock.dropTiles() }
                self.scheduleRefresh()
            }
        }
        badgeTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readBadges() }
        }
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFullScreen() }
        })
        fullScreenTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFullScreen() }
        }
        refresh()
        readBadges()
    }

    // MARK: refresh

    private func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func refresh() {
        processes = RunMode.filterForDemo(runningApps.snapshot(), config: config)
        content = DockModel.build(workspace: workspace, settings: config.dock, processes: processes,
                                  ownPid: getpid(), disabledWidgets: config.widgets.disabledWidgets,
                                  appName: { SystemCatalog.isInstalled($0) ? SystemCatalog.appName($0) : nil })
        // Minimized windows of another workspace do not show in this
        // workspace's Dock: an app that is not pinned here and has windows
        // only in other workspaces is left out.
        if let hidden = workspaces?.hiddenDockEntries(content.rowApps), !hidden.isEmpty {
            content.removeApps(hidden)
        }
        launching = launching.filter { id in content.apps.first { $0.id == id }?.isRunning == false }
        recomputeBadges()
        layoutDisplays()
        groupPanel.contentChanged()
        updateKeeper()
        previews.dockChanged(runningPids: Set(processes.map(\.pid)))
    }

    private func layoutDisplays() {
        let screens = NSScreen.screens
        let displays: [(DockDisplay, NSScreen)] = screens.compactMap { screen in
            guard let id = Self.displayId(screen) else { return nil }
            var uuid = ""
            if let cf = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                uuid = "uuid:" + (CFUUIDCreateString(nil, cf) as String)
            }
            return (DockDisplay(id: id, uuidValue: uuid, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                isMain: CGDisplayIsMain(id) != 0), screen)
        }
        let chosen = DockDisplayChooser.choose(settings: config.dock, displays: displays.map(\.0))
        let chosenIds = Set(chosen.map(\.id))
        for (id, dock) in docks where !chosenIds.contains(id) {
            dock.close()
            docks[id] = nil
        }
        for display in chosen {
            guard let screen = displays.first(where: { $0.0.id == display.id })?.1 else { continue }
            let dock = docks[display.id] ?? DisplayDock(displayId: display.id, controller: self)
            docks[display.id] = dock
            dock.barView.trailing = config.dock.addWidgetTile
                ? dock.widgetTile(AddWidgetWidget.id, workspaceId: workspace.id) : nil
            dock.update(screen: screen, elements: elements(for: dock), autoHide: config.dock.visibility == .autoHide)
        }
    }

    private func updateKeeper() {
        let wanted = config.dock.keepWindowsOffDock && config.dock.visibility == .alwaysHiddenInFullScreen
            && !DockRuntime.shared.isMockMode
        keeper.update(enabled: wanted, docks: docks.values.map(\.frame))
    }

    // MARK: full screen

    /// Hides the Dock on each display that shows a full-screen window, and
    /// shows it again when that display leaves full screen. Checked every
    /// second and on every Space change.
    private func checkFullScreen() {
        guard !docks.isEmpty, !fullScreenCheckRunning else { return }
        let targets: [(UInt32, CGRect, CGFloat)] = docks.keys.compactMap { id in
            guard let screen = NSScreen.screens.first(where: { Self.displayId($0) == id }) else { return nil }
            return (id, ScreenCoordinates.toAX(screen.frame), screen.frame.maxY - screen.visibleFrame.maxY)
        }
        fullScreenCheckRunning = true
        // Accessibility calls to other apps can be slow; they run on a
        // background queue, one check at a time, so clicks, menus and the
        // quit handler on the main thread never wait for them.
        axQueue.async {
            let windows = Self.onScreenWindows()
            let result = targets.map { id, display, menuBar in
                (id, FullScreenDetector.isFullScreen(display: display, menuBarHeight: menuBar, windows: windows))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.fullScreenCheckRunning = false
                    for (id, full) in result { self.docks[id]?.setFullScreen(full) }
                }
            }
        }
    }

    /// Normal windows on the visible Spaces, with `AXFullScreen` read for
    /// each process that has one. Window bounds need no permission.
    nonisolated static func onScreenWindows() -> [ScreenWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let trusted = AXIsProcessTrusted()
        let own = getpid()
        var axFrames: [pid_t: [(CGRect, Bool)]] = [:]
        var unresponsive = Set<pid_t>()
        var result: [ScreenWindow] = []
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != own,
                  let b = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            var full: Bool?
            if trusted && !unresponsive.contains(pid) {
                if axFrames[pid] == nil {
                    let app = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(app, 0.3)
                    // An app that does not answer: its windows count as
                    // unknown (`nil`), not as "not full screen".
                    guard let windows: [AXUIElement] = AX.value(app, kAXWindowsAttribute) else {
                        result.append(ScreenWindow(pid: pid, layer: layer, bounds: bounds, axFullScreen: nil))
                        unresponsive.insert(pid)
                        continue
                    }
                    axFrames[pid] = windows.compactMap { w in
                        guard let f = AX.frame(w) else { return nil }
                        return (f, (AX.value(w, "AXFullScreen") as Bool?) ?? false)
                    }
                }
                full = axFrames[pid]?.contains { f, fs in fs && OverlapTracker.same(f, bounds) } ?? false
            }
            result.append(ScreenWindow(pid: pid, layer: layer, bounds: bounds, axFullScreen: full))
        }
        return result
    }

    static func displayId(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    // MARK: row elements

    private func elements(for dock: DisplayDock) -> [DockRowElement] {
        let ws = workspace
        return content.items.map { item -> DockRowElement in
            switch item {
            case .app(let app):
                let view = appView(app, in: dock, workspaceId: ws.id)
                let width = view is DockItemView ? DockMetrics.appItemWidth : view.frame.width
                let canGroup = DockConfigEdits.appRef(for: app) != nil
                return DockRowElement(id: app.id, view: view, width: width, isApp: canGroup, acceptsApps: canGroup)
            case .group(let group):
                let view = dock.itemView(id: group.id, icon: { nil }, appearance: appearance(for: group))
                view.setIcon(groupIcon(group), key: group.tileMembers.map(\.id).joined(separator: "|"))
                view.onClick = { [weak self, weak view] in
                    guard let self, let view else { return }
                    self.groupPanel.toggle(groupId: group.group.id, anchor: view)
                }
                view.onRightClick = { [weak self, weak view] event in
                    guard let view else { return }
                    self?.showGroupMenu(group.group.id, event: event, view: view)
                }
                view.onHoverChanged = nil
                return DockRowElement(id: group.id, view: view, width: DockMetrics.appItemWidth, acceptsApps: true)
            case .folder(let folder):
                let path = (folder.path as NSString).expandingTildeInPath
                let view = dock.itemView(id: folder.id, icon: { NSWorkspace.shared.icon(forFile: path) },
                                         appearance: DockItemAppearance(label: folder.label, isRunning: false, badge: nil))
                view.onClick = { NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true)) }
                view.onRightClick = { [weak self, weak view] event in
                    guard let view else { return }
                    self?.showFolderMenu(folder, event: event, view: view)
                }
                return DockRowElement(id: folder.id, view: view, width: DockMetrics.appItemWidth)
            case .link(let link):
                let view = dock.itemView(id: link.id, icon: { Self.linkIcon }, appearance:
                    DockItemAppearance(label: link.label, isRunning: false, badge: nil))
                view.onClick = { if let url = URL(string: link.url) { NSWorkspace.shared.open(url) } }
                view.onRightClick = { [weak self, weak view] event in
                    guard let view else { return }
                    self?.showLinkMenu(link, event: event, view: view)
                }
                return DockRowElement(id: link.id, view: view, width: DockMetrics.appItemWidth)
            case .widget(let widget):
                let tile = dock.widgetTile(widget, workspaceId: ws.id)
                return DockRowElement(id: item.id, view: tile, width: tile.frame.width)
            }
        }
    }

    /// The view of an app: its widget tile (`dock.appWidgets`) or its icon,
    /// with click, right-click and hover (window previews). The Dock row
    /// and a group's panel use the same views.
    func appView(_ app: DockAppEntry, in dock: DisplayDock, workspaceId: String) -> NSView {
        if let widget = app.widget, let tile = dock.appTile(for: app, widget: widget, workspaceId: workspaceId) {
            dock.watchHover(of: tile, key: app.id) { [weak self, weak tile] inside in
                guard let self, let tile else { return }
                // No preview over the tile's own open widget panel.
                if inside, (tile as? WidgetTileView)?.isOpen == true { return }
                self.previews.pointer(inside: inside, entryId: app.id, anchor: tile)
            }
            return tile
        }
        let view = dock.itemView(id: app.id, icon: { icon(for: app) }, appearance: appearance(for: app))
        view.onClick = { [weak self, weak view] in self?.click(app.id, anchor: view) }
        view.onRightClick = { [weak self, weak view] event in
            guard let view else { return }
            self?.showAppMenu(app.id, event: event, view: view)
        }
        view.onHoverChanged = { [weak self, weak view] inside in
            guard let self, let view else { return }
            self.previews.pointer(inside: inside, entryId: app.id, anchor: view)
        }
        return view
    }

    private func appearance(for group: DockGroupEntry) -> DockItemAppearance {
        DockItemAppearance(label: group.group.name, isRunning: group.isRunning,
                           badge: DockGroups.badgeTotal(group.members.map { badges[$0.id] }))
    }

    /// The group tile's icon: a rounded square with the first four app
    /// icons in a 2 × 2 grid.
    private func groupIcon(_ group: DockGroupEntry) -> NSImage {
        let side = DockMetrics.appIconSize
        let inset = DockMetrics.groupTileInset, gap = DockMetrics.groupTileGap
        let cell = (side - 2 * inset - gap) / 2
        let images = group.tileMembers.map { icon(for: $0) }
        return NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            let background = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: DockStyle.itemRadius + 2,
                                          yRadius: DockStyle.itemRadius + 2)
            DockStyle.item.mixed(with: .white, 0.06).setFill()
            background.fill()
            DockStyle.itemBorder.setStroke()
            background.lineWidth = 1
            background.stroke()
            for (n, image) in images.enumerated() {
                let x = inset + CGFloat(n % 2) * (cell + gap), y = inset + CGFloat(n / 2) * (cell + gap)
                image?.draw(in: NSRect(x: x, y: y, width: cell, height: cell), from: .zero, operation: .sourceOver,
                            fraction: 1, respectFlipped: true, hints: nil)
            }
            return true
        }
    }

    func appearance(for app: DockAppEntry) -> DockItemAppearance {
        var name = app.shortLabel
        if case .instance(let rule) = app.kind { name = "\(rule.label) (\(SystemCatalog.appName(rule.bundleId)) instance)" }
        if launching.contains(app.id) { name += " — starting" }
        return DockItemAppearance(label: name, isRunning: app.isRunning, badge: badges[app.id])
    }

    private func icon(for app: DockAppEntry) -> NSImage? {
        let key = app.iconPath ?? app.bundlePath ?? app.bundleId ?? app.id
        if let cached = icons[key] { return cached }
        var image: NSImage?
        if let path = app.iconPath {
            image = NSImage(contentsOfFile: (path as NSString).expandingTildeInPath)
        }
        if image == nil, let path = app.bundlePath ?? app.bundleId.flatMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }) {
            image = NSWorkspace.shared.icon(forFile: path)
        }
        if let image { icons[key] = image }
        return image
    }

    /// A link symbol in the middle of an icon-sized image, so it is drawn
    /// at about half the icon size, as a folder or app icon's content.
    private static let linkIcon: NSImage? = {
        let config = NSImage.SymbolConfiguration(pointSize: 26, weight: .regular)
            .applying(.init(paletteColors: [DockStyle.ink]))
        guard let symbol = NSImage(systemSymbolName: "link", accessibilityDescription: "Link")?
            .withSymbolConfiguration(config) else { return nil }
        let side = DockMetrics.appIconSize
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let s = symbol.size
            symbol.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
            return true
        }
    }()

    // MARK: badges

    private func readBadges() {
        reader.read { [weak self] snapshot in
            guard let self else { return }
            self.macDockSnapshot = snapshot
            let old = self.badges
            self.recomputeBadges()
            if old != self.badges { self.updateAppearances() }
        }
    }

    private func recomputeBadges() {
        if RunMode.isDemo {
            badges = DemoMode.badges(for: content.apps)
            return
        }
        guard let snapshot = macDockSnapshot else { badges = [:]; return }
        badges = MacDockItemMatcher.badges(items: snapshot.items, processes: processes, content: content)
    }

    private func updateAppearances() {
        for app in content.apps {
            for dock in docks.values { dock.updateItem(app.id, appearance(for: app)) }
        }
        for group in content.groups {
            for dock in docks.values { dock.updateItem(group.id, appearance(for: group)) }
        }
    }

    // MARK: clicks

    private func entry(_ id: String) -> DockAppEntry? { content.apps.first { $0.id == id } }

    /// A click on an app item. With an anchor (the item's view), a running
    /// app with several windows shows its window picker (P4 previews)
    /// instead of bringing every window forward.
    func click(_ id: String, anchor: NSView? = nil) {
        guard let app = entry(id) else { return }
        if app.isRunning, let counts = workspaces?.windowCounts(pids: app.pids), counts.active == 0, counts.other > 0 {
            // Every window of the app is in another workspace. Activating
            // it would make macOS restore one of them here; a new window
            // opens in this workspace instead, as for an app without
            // windows.
            freedeskLog("dock: \(app.label) has windows only in other workspaces; opening a new window here")
            newWindow(app)
            return
        }
        guard app.isRunning else { start(app); return }
        if let anchor {
            previews.click(entryId: id, anchor: anchor) { [weak self] in
                guard let self, let current = self.entry(id), current.isRunning else { return }
                self.activate(current)
            }
        } else {
            activate(app)
        }
    }

    /// Brings the app forward. An app with one process gets the macOS Dock's
    /// behavior (LaunchServices sends it a reopen event, so an app without
    /// windows opens one). With several processes of one app, the entry's own
    /// process is activated directly. Processes without a Dock icon count
    /// too: the reopen event goes to the bundle, not to a process, and an
    /// app's helper process (for example one that shows a window only now
    /// and then) can get it and un-minimize a window that it hid.
    func activate(_ app: DockAppEntry) {
        guard let pid = app.pids.first, let running = NSRunningApplication(processIdentifier: pid) else { return }
        let bundlePath = running.bundleURL?.standardizedFileURL.path
        let sameBundle = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == bundlePath
        }
        if sameBundle.count == 1, let url = running.bundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
                if let error { freedeskLog("dock: activate \(app.label): \(error.localizedDescription)") }
            }
        } else {
            Self.bringForward(pid)
        }
    }

    /// Activates one process. macOS 14 and later may refuse activation from
    /// an app that is not active; setting the process's `AXFrontmost` through
    /// Accessibility works in that case. The accessibility calls run on a
    /// background queue with a 0.3-second timeout per element, so an app
    /// that does not answer never holds the Dock.
    static func bringForward(_ pid: pid_t) {
        guard let running = NSRunningApplication(processIdentifier: pid) else { return }
        running.activate(options: [.activateAllWindows])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier != pid, AXIsProcessTrusted() else { return }
            activationQueue.async {
                let element = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(element, 0.3)
                AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                if let windows: [AXUIElement] = AX.value(element, kAXWindowsAttribute), let first = windows.first {
                    AXUIElementSetMessagingTimeout(first, 0.3)
                    AXUIElementPerformAction(first, kAXRaiseAction as CFString)
                }
            }
        }
    }

    private static let activationQueue = DispatchQueue(label: "dev.freedesk.dock.activation")

    private func start(_ app: DockAppEntry) {
        if case .instance(let rule) = app.kind {
            startInstance(app, rule: rule)
            return
        }
        launching.insert(app.id)
        updateAppearances()
        guard let bundleId = app.bundleId,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            launching.remove(app.id)
            updateAppearances()
            report("\(app.label) is not installed", detail: "No app with the bundle id \(app.bundleId ?? "-") is installed.")
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.launching.remove(app.id)
                    self?.updateAppearances()
                    self?.report("\(app.label) did not start", detail: error.localizedDescription)
                }
            }
        }
    }

    /// An instance starts only through its own start command: opening the
    /// app normally would start the plain app, not the instance. Without a
    /// command, a failing command, or no matching process within 20
    /// seconds, FreeDesk says so.
    private func startInstance(_ app: DockAppEntry, rule: InstanceRule) {
        guard !rule.startCommand.isEmpty else {
            report("\(rule.label) has no start command",
                   detail: "Set its start command in Settings → Dock → Regular instances. Opening \(SystemCatalog.appName(rule.bundleId)) normally would start the plain app, not this instance.")
            return
        }
        launching.insert(app.id)
        updateAppearances()
        freedeskLog("dock: starting \(rule.label) with its start command")
        let started = DetachedProcess.spawn(rule.startCommand) { [weak self] status in
            MainActor.assumeIsolated {
                guard status != 0, let self else { return }
                self.launching.remove(app.id)
                self.updateAppearances()
                self.report("The start command of \(rule.label) failed",
                            detail: "\(rule.startCommand.joined(separator: " ")) exited with status \(status >> 8).")
            }
        }
        guard started != nil else {
            launching.remove(app.id)
            updateAppearances()
            report("The start command of \(rule.label) could not run", detail: rule.startCommand.joined(separator: " "))
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.launching.contains(app.id) else { return }
            self.launching.remove(app.id)
            self.updateAppearances()
            self.report("\(rule.label) did not appear",
                        detail: "The start command ran, but within 20 seconds no \(SystemCatalog.appName(rule.bundleId)) process had a start argument containing \"\(rule.argumentContains)\".")
        }
    }

    /// Logs a problem and shows it in an alert (the user clicked something
    /// and expects a result).
    private func report(_ title: String, detail: String) {
        freedeskLog("dock: \(title): \(detail)")
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: menus

    /// The app's right-click menu. `widgetItems` (a widget tile's own
    /// items) come first, then a separator and the app's items.
    fileprivate func showAppMenu(_ id: String, event: NSEvent, view: NSView, widgetItems: [NSMenuItem] = []) {
        guard let app = entry(id) else { return }
        let option = NSEvent.modifierFlags.contains(.option)
        let hasWindowsHere = (workspaces?.windowCounts(pids: app.pids).active ?? 0) > 0
        let items = DockMenuModel.items(for: app, workspaceName: workspace.name, option: option,
                                        moveTargets: hasWindowsHere ? (workspaces?.moveTargets() ?? []) : [],
                                        groupName: content.group(containing: id)?.group.name)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if !widgetItems.isEmpty {
            for item in widgetItems { menu.addItem(item) }
            menu.addItem(.separator())
        }
        for item in items {
            switch item {
            case .separator:
                menu.addItem(.separator())
            default:
                menu.addItem(menuItem(item, app: app))
                // Option held while the menu is open turns Quit into Force Quit.
                if item == .quit {
                    let alternate = menuItem(.forceQuit, app: app)
                    alternate.isAlternate = true
                    alternate.keyEquivalentModifierMask = .option
                    menu.addItem(alternate)
                }
            }
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func menuItem(_ item: DockMenuItem, app: DockAppEntry) -> NSMenuItem {
        let menuItem = ClosureMenuItem(title: item.title) { [weak self] in self?.perform(item, app: app) }
        if case .keepInDock(_, let pinned) = item { menuItem.state = pinned ? .on : .off }
        return menuItem
    }

    private func perform(_ item: DockMenuItem, app: DockAppEntry) {
        switch item {
        case .newWindow: newWindow(app)
        case .open: start(app)
        case .showInFinder:
            let path = app.bundlePath ?? app.bundleId.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }
            if let path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        case .keepInDock(_, let pinned):
            let wsId = workspace.id
            edit { DockConfigEdits.setPinned(!pinned, entry: app, workspaceId: wsId, in: $0) }
        case .alwaysHide:
            if let bundleId = app.bundleId { edit { DockConfigEdits.alwaysHide(bundleId: bundleId, in: $0) } }
        case .quit:
            for pid in app.pids { NSRunningApplication(processIdentifier: pid)?.terminate() }
        case .forceQuit:
            for pid in app.pids { NSRunningApplication(processIdentifier: pid)?.forceTerminate() }
        case .relaunch:
            relaunch(app)
        case .moveWindows(let workspaceId, _):
            workspaces?.moveWindows(pids: app.pids, to: workspaceId)
        case .removeFromGroup:
            let wsId = workspace.id
            if let ref = DockConfigEdits.appRef(for: app) {
                edit { DockConfigEdits.removeFromGroup(ref, workspaceId: wsId, in: $0) ?? $0 }
            }
        case .separator:
            break
        }
    }

    /// Writes a change to config.json. `change` gets the configuration in
    /// use; AppConfig merges with or refuses a newer file on disk and logs
    /// the result.
    private func edit(_ change: (FreeDeskConfig) -> FreeDeskConfig) {
        let base = config
        appConfig.save(change(base), base: base)
    }

    private func relaunch(_ app: DockAppEntry) {
        guard let pid = app.pids.first, let running = NSRunningApplication(processIdentifier: pid),
              let url = running.bundleURL else { return }
        running.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if !running.isTerminated { running.forceTerminate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    /// New Window: opens the app's own Dock menu on its macOS Dock item
    /// (`AXShowMenu`) and presses its "New Window" item. When the app has no
    /// such item, FreeDesk brings the app forward and sends ⌘N.
    private func newWindow(_ app: DockAppEntry) {
        guard let pid = app.pids.first else { start(app); return }
        let processes = self.processes
        axQueue.async {
            if Self.pressNewWindowInDockMenu(pid: pid, processes: processes) { return }
            DispatchQueue.main.async {
                Self.bringForward(pid)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { Self.sendCommandN(to: pid) }
            }
        }
    }

    /// Runs on `axQueue`. Returns false when the item cannot be paired with
    /// the process (ambiguous pairing included) or has no New Window entry.
    nonisolated private static func pressNewWindowInDockMenu(pid: pid_t, processes: [RunningProcess]) -> Bool {
        guard AXIsProcessTrusted(), let snapshot = MacDockReader.readNow(),
              let index = MacDockItemMatcher.itemIndex(for: pid, items: snapshot.items, processes: processes) else { return false }
        let item = snapshot.elements[index]
        guard AXUIElementPerformAction(item, kAXShowMenuAction as CFString) == .success else { return false }
        if let menu = waitForMenu(of: item),
           let entries: [AXUIElement] = AX.value(menu, kAXChildrenAttribute),
           let newWindow = entries.first(where: { (AX.string($0, kAXTitleAttribute) ?? "").hasPrefix("New Window") }) {
            AXUIElementPerformAction(newWindow, kAXPressAction as CFString)
            return true
        }
        // No New Window item: close the menu; the caller uses ⌘N.
        if let menu = waitForMenu(of: item, timeout: 0) {
            AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        }
        return false
    }

    nonisolated private static func waitForMenu(of item: AXUIElement, timeout: TimeInterval = 0.6) -> AXUIElement? {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let children: [AXUIElement] = AX.value(item, kAXChildrenAttribute),
               let menu = children.first(where: { AX.string($0, kAXRoleAttribute) == kAXMenuRole }) {
                return menu
            }
            usleep(30_000)
        } while Date() < end
        return nil
    }

    private static func sendCommandN(to pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        let n: CGKeyCode = 45
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: n, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: n, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
    }

    private func showFolderMenu(_ folder: DockFolderEntry, event: NSEvent, view: NSView) {
        let path = (folder.path as NSString).expandingTildeInPath
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true)) })
        menu.addItem(ClosureMenuItem(title: "Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        })
        menu.addItem(.separator())
        let wsId = workspace.id
        menu.addItem(ClosureMenuItem(title: "Remove from Dock (\(workspace.name))") { [weak self] in
            self?.edit { DockConfigEdits.removeFolder(at: folder.index, path: folder.path, workspaceId: wsId, in: $0) }
        })
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func showLinkMenu(_ link: DockLinkEntry, event: NSEvent, view: NSView) {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Open") { if let url = URL(string: link.url) { NSWorkspace.shared.open(url) } })
        menu.addItem(ClosureMenuItem(title: "Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link.url, forType: .string)
        })
        menu.addItem(.separator())
        let wsId = workspace.id
        menu.addItem(ClosureMenuItem(title: "Remove from Dock (\(workspace.name))") { [weak self] in
            self?.edit { DockConfigEdits.removeLink(at: link.index, url: link.url, workspaceId: wsId, in: $0) }
        })
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    func showBackgroundMenu(event: NSEvent, view: NSView) {
        let menu = NSMenu()
        for item in DockRuntime.shared.menuItems() { menu.addItem(item) }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    // MARK: drag to arrange and groups

    /// Saves a drop in the Dock or in a group's panel (`DockArrange.dropping`)
    /// for the current workspace. `id` is the dragged element of a `row`
    /// source; the row must still have it at that index. The change goes
    /// through the merging save of `config.json`, so Settings shows it.
    /// Returns true when it was written.
    func drop(id: String, source: DockArrange.Source, destination: DockArrange.Destination) -> Bool {
        let base = config
        let wsId = workspace.id
        if case .row(let i) = source {
            guard content.items.indices.contains(i), content.items[i].id == id else { return false }
        }
        guard let changed = DockArrange.dropping(source, at: destination, row: content.items, workspaceId: wsId, in: base) else {
            freedeskLog("dock: \(id) cannot be dropped at \(destination) (not an app that can be kept, or no change)")
            return false
        }
        switch appConfig.save(changed, base: base) {
        case .saved, .merged:
            freedeskLog("dock: dropped \(id) at \(destination) in workspace \(wsId)")
            // Show the new row at once, so the bar does not show the old
            // order between the drop and the file watcher's reload.
            scheduleRefresh()
            return true
        default:
            freedeskLog("dock: the drop of \(id) was not written to config.json")
            return false
        }
    }

    /// Renames a group of the current workspace; an empty name is ignored.
    func renameGroup(_ groupId: String, to name: String) {
        let wsId = workspace.id
        guard let changed = DockGroups.renaming(groupId: groupId, to: name, workspaceId: wsId, in: config) else { return }
        let base = config
        appConfig.save(changed, base: base)
    }

    private func showGroupMenu(_ groupId: String, event: NSEvent, view: NSView) {
        guard let group = content.groups.first(where: { $0.group.id == groupId }) else { return }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Open \(group.group.name)") { [weak self, weak view] in
            guard let self, let view else { return }
            self.groupPanel.show(groupId: groupId, anchor: view)
        })
        menu.addItem(ClosureMenuItem(title: "Rename…") { [weak self, weak view] in
            guard let self, let view else { return }
            self.groupPanel.show(groupId: groupId, anchor: view, editName: true)
        })
        menu.addItem(.separator())
        let wsId = workspace.id
        menu.addItem(ClosureMenuItem(title: "Ungroup (the apps stay in the Dock)") { [weak self] in
            self?.groupPanel.close()
            self?.edit { DockGroups.ungrouping(groupId: groupId, workspaceId: wsId, in: $0) ?? $0 }
        })
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    var currentItems: [DockRowItem] { content.items }
    var activeWorkspaceId: String { workspace.id }

    /// The group of the current Dock content, if it is still shown.
    func groupEntry(_ groupId: String) -> DockGroupEntry? {
        content.groups.first { $0.group.id == groupId }
    }

    /// The Dock that shows a view (a group tile).
    func dock(containing view: NSView) -> DisplayDock? {
        docks.values.first { $0.contains(view) }
    }

    /// The Dock bars, for a drag from a group's panel.
    var bars: [DockBarView] { docks.values.map(\.barView) }

    func showMenu(forApp id: String, event: NSEvent, view: NSView) { showAppMenu(id, event: event, view: view) }

    // MARK: app tiles

    fileprivate func appTileState(_ app: DockAppEntry) -> DockAppTileState {
        let id = app.id
        return DockAppTileState(bundleId: app.bundleId ?? "", isRunning: app.isRunning,
                                activate: { [weak self] in self?.click(id) },
                                showMenu: { [weak self] event, view, widgetItems in
                                    self?.showAppMenu(id, event: event, view: view, widgetItems: widgetItems)
                                })
    }

    var dockFrames: [CGRect] { docks.values.map(\.frame) }
}

/// The Dock window, its bar and the views of one display.
@MainActor
final class DisplayDock {
    let displayId: UInt32
    private weak var controller: DockController?
    private let window = DockWindow()
    private let bar = DockBarView()
    private var edge: DockEdgeTrigger?
    private var items: [String: DockItemView] = [:]
    private var tiles: [String: NSView] = [:]
    /// Hover watchers on app widget tiles, by entry id.
    private var hoverRelays: [String: (view: NSView, relay: HoverRelay)] = [:]
    private var autoHide = false
    private var hideWork: DispatchWorkItem?
    private var pointerTimer: Timer?
    private var screenFrame: CGRect = .zero
    /// The display shows a full-screen window: the Dock is out of the way.
    private var fullScreen = false

    init(displayId: UInt32, controller: DockController) {
        self.displayId = displayId
        self.controller = controller
        window.contentView = bar
        bar.onBackgroundRightClick = { [weak self] event in
            guard let self else { return }
            self.controller?.showBackgroundMenu(event: event, view: self.bar)
        }
        bar.onPointerExit = { [weak self] in self?.pointerLeft() }
        bar.onDragBegan = { [weak self] in
            guard let self else { return }
            self.controller?.previews.dismiss(anchoredIn: self.window)
        }
        bar.onDrop = { [weak self] id, source, destination in
            self?.controller?.drop(id: id, source: source, destination: destination) ?? false
        }
        bar.onPointerEnter = { [weak self] in self?.hideWork?.cancel() }
    }

    var frame: CGRect { window.frame }
    var barView: DockBarView { bar }

    func contains(_ view: NSView) -> Bool { view.window === window }

    func update(screen: NSScreen, elements: [DockRowElement], autoHide: Bool) {
        bar.setElements(elements)
        let frame = DockLayout.windowFrame(contentWidth: bar.contentWidth, screen: screen.frame)
        screenFrame = screen.frame
        if window.frame != frame { window.setFrame(frame, display: true) }
        bar.needsLayout = true
        setAutoHide(autoHide)
        if !fullScreen && (!autoHide || window.alphaValue > 0) { window.orderFrontRegardless() }
    }

    func setFullScreen(_ on: Bool) {
        guard on != fullScreen else { return }
        fullScreen = on
        if on {
            controller?.previews.dismiss(anchoredIn: window)
            window.orderOut(nil)
            edge?.orderOut(nil)
        } else {
            edge?.orderFrontRegardless()
            if !autoHide || window.alphaValue > 0 { window.orderFrontRegardless() }
        }
    }

    func close() {
        controller?.previews.dismiss(anchoredIn: window)
        window.orderOut(nil)
        edge?.orderOut(nil)
    }

    func itemView(id: String, icon: () -> NSImage?, appearance: DockItemAppearance) -> DockItemView {
        if let view = items[id] {
            if view.itemAppearance != appearance { view.apply(appearance) }
            return view
        }
        let view = DockItemView(id: id, icon: icon(), appearance: appearance)
        items[id] = view
        return view
    }

    func updateItem(_ id: String, _ appearance: DockItemAppearance) {
        guard let view = items[id], view.itemAppearance != appearance else { return }
        view.apply(appearance)
    }

    func widgetTile(_ widget: String, workspaceId: String) -> NSView {
        let key = "widget:" + widget
        if let tile = tiles[key] { return tile }
        let context = DockTileContext(widgetId: widget, workspaceId: workspaceId, displayId: displayId)
        let tile = DockWidgetSlots.provider?.dockTile(for: widget, context: context)
            ?? DockPlaceholderTile(widgetId: widget, width: DockWidgetSlots.placeholderWidth(widget))
        tiles[key] = tile
        return tile
    }

    func appTile(for app: DockAppEntry, widget: String, workspaceId: String) -> NSView? {
        let key = "app:" + app.id + ":" + widget
        if let tile = tiles[key] { return tile }
        guard let provider = DockWidgetSlots.provider, let controller else { return nil }
        let context = DockTileContext(widgetId: widget, workspaceId: workspaceId, displayId: displayId)
        guard let tile = provider.dockAppTile(for: widget, app: controller.appTileState(app), context: context) else { return nil }
        tiles[key] = tile
        return tile
    }

    /// Forget the provider's tiles so they are asked for again.
    func dropTiles() {
        tiles = [:]
        hoverRelays = [:]
    }

    /// Reports pointer entry and exit over an app widget tile (a view of the
    /// widget host) for window previews. One watcher per tile view.
    func watchHover(of tile: NSView, key: String, onChange: @escaping (Bool) -> Void) {
        if let existing = hoverRelays[key], existing.view === tile { return }
        hoverRelays[key] = (tile, HoverRelay(view: tile, onChange: onChange))
    }

    // MARK: auto-hide

    private func setAutoHide(_ on: Bool) {
        guard on != autoHide || (on && edge == nil) else {
            if on { positionEdge() }
            return
        }
        autoHide = on
        if on {
            let trigger = edge ?? DockEdgeTrigger()
            trigger.onEnter = { [weak self] in self?.showForPointer() }
            edge = trigger
            positionEdge()
            trigger.orderFrontRegardless()
            hide()
        } else {
            edge?.orderOut(nil)
            edge = nil
            window.alphaValue = 1
            window.ignoresMouseEvents = false
            window.orderFrontRegardless()
        }
    }

    private func positionEdge() {
        edge?.setFrame(CGRect(x: screenFrame.minX, y: screenFrame.minY, width: screenFrame.width, height: 2), display: false)
    }

    private func showForPointer() {
        hideWork?.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.autoHide, !self.fullScreen else { return }
            let p = NSEvent.mouseLocation
            guard p.y <= self.screenFrame.minY + DockMetrics.height + DockMetrics.bottomMargin,
                  p.x >= self.screenFrame.minX, p.x <= self.screenFrame.maxX else { return }
            self.window.ignoresMouseEvents = false
            self.window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                self.window.animator().alphaValue = 1
            }
            self.watchPointer()
        }
    }

    /// While the Dock is shown in auto-hide mode, checks the pointer 4 times
    /// a second and hides the Dock when the pointer has been away from the
    /// Dock for 0.6 seconds. Leaving the bar is not the only way out: the
    /// edge trigger spans the whole display, so the pointer can reveal the
    /// Dock far from the bar and move away without ever entering it.
    /// (The timer does not fire while a Dock menu is open.)
    private func watchPointer() {
        pointerTimer?.invalidate()
        var awaySince: Date?
        pointerTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.autoHide, self.window.alphaValue > 0 else { timer.invalidate(); return }
                let near = self.window.frame.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
                    || self.controller?.previews.isPointerInPanel == true
                    || self.controller?.groupPanel.isOpen == true
                if near { awaySince = nil; return }
                if awaySince == nil { awaySince = Date() }
                if let since = awaySince, Date().timeIntervalSince(since) >= 0.6 {
                    timer.invalidate()
                    self.hide()
                }
            }
        }
    }

    private func pointerLeft() {
        guard autoHide else { return }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func hide() {
        guard autoHide else { return }
        if window.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) { return }
        if controller?.previews.isPointerInPanel == true { return }
        if controller?.groupPanel.isOpen == true { return }
        controller?.previews.dismiss(anchoredIn: window)
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            window.animator().alphaValue = 0
        }
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func run() { handler() }
}
