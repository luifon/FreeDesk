import AppKit
@preconcurrency import ApplicationServices
import Combine
import FreeDeskCore

/// Workspaces (plan part P5): which workspace is active, which window
/// belongs to which workspace, and the switch.
///
/// - A switch (⌘⌥1, ⌘⌥2 or the shortcut set per workspace, the workspace
///   tile, Settings) changes the Dock to the target workspace's collection,
///   records every window of the leaving workspace (display, position,
///   size, front-to-back order), minimizes the leaving workspace's windows
///   on every display, and restores the target workspace's windows to their
///   recorded frames (`SwitchPlanner`). Nothing is moved off-screen, so
///   nothing needs recovery after a crash: a minimized window stays
///   reachable from its app's Window menu.
/// - The switch is written to `windows.json` as pending before the first
///   window changes; a FreeDesk that stopped during a switch finishes it at
///   its next start.
/// - Windows are scanned every 2 seconds and on app launch, quit and
///   activation. An `AXObserver` is registered only in processes that a
///   window rule names (`WindowRuleEnforcer`). A scan keeps the records in
///   step
///   (`WindowRegistry`): a new window joins the active workspace and goes to
///   its saved-layout entry; a recreated window rejoins its workspace.
/// - Accessibility calls to other apps run on one serial queue, never on the
///   main thread.
///
/// With `FREEDESK_MOCK=1` a switch changes only the Dock; other apps'
/// windows and `windows.json` are not touched.
@MainActor
final class WorkspaceManager: WindowPreviewWorkspaceProvider {
    private let appConfig: AppConfig
    private weak var dock: DockController?
    private let mock: Bool
    private let fileURL = FreeDeskPaths.standard.windows
    private let queue = DispatchQueue(label: "dev.freedesk.workspaces")
    private let runningApps = RunningApps()

    private(set) var state = WorkspaceState()
    /// Publishes when the active workspace or a window's workspace changes.
    let changed = PassthroughSubject<Void, Never>()
    /// Posted on the main thread when the active workspace changes (for
    /// Settings, which exists before the manager).
    static let activeChanged = Notification.Name("FreeDeskActiveWorkspaceChanged")
    private var lastPostedActive: String?

    private var elements: [WindowKey: AXUIElement] = [:]
    private var lastObserved: [ObservedWindow] = []
    private var firstScanDone = false
    private var scanInFlight = false
    private var scanAgain = false
    private var scanWork: DispatchWorkItem?
    private var switching = false
    private var queuedSwitch: String?
    /// The caller of the queued switch waits for its result.
    private var queuedCompletion: ((WorkspaceSwitchResult) -> Void)?
    /// Adoption of on-screen windows of other workspaces waits until the
    /// minimize animations of the last switch have ended.
    private var adoptionBlockedUntil = Date.distantPast
    private var refusedMinimize: Set<UInt32> = []
    private var saveWork: DispatchWorkItem?
    private var timer: Timer?
    private var tokens: [NSObjectProtocol] = []
    private var subscriptions: Set<AnyCancellable> = []
    private var hotkeyProblems: [String] = []
    private var lastConfigWorkspaces: [Workspace] = []
    private var warnedNoAccessibility = false
    /// The macOS Dock's process id at the last scan. Restarting the Dock
    /// (FreeDesk does it when it hides or restores the macOS Dock, and the
    /// crash guard does it) un-minimizes every minimized window.
    private var dockPid: pid_t?
    /// Until then, on-screen windows of other workspaces are minimized
    /// again instead of joining the active workspace.
    private var reminimizeUntil = Date.distantPast
    /// The frames that the last switch restored, checked once at the next
    /// scan: an app that changes a window's frame after its restore gets it
    /// set back.
    private var verify: (targets: [WindowKey: CGRect], notBefore: Date, until: Date)?
    /// Windows whose goal is not met yet are acted on again with a growing
    /// interval (2 s … 60 s), so a slow or stuck app is not called on every
    /// scan.
    private var actionBackoff = RetryBackoff<WindowKey>()
    /// The other discovery paths for an app with missing windows run with a
    /// growing interval too.
    private var discoveryBackoff = RetryBackoff<Int32>()
    /// Apps whose accessibility answer misses on-screen windows.
    private(set) var degradedPids = Set<Int32>()
    /// Their names, for the workspace tile and panel.
    private(set) var degradedApps: [String] = []
    /// The last switch that did not start, for the panel.
    private(set) var switchError: String?
    /// `windows.json` existed at start: the first scan is a restart, not a
    /// first use.
    private var hadStateFile = false
    /// When `windows.json` was last written before this start: a start soon
    /// after (a FreeDesk restart) follows the macOS Dock restart that the
    /// stop made.
    private var stateFileWritten: Date?
    /// A start within this time of the last write is a restart: windows that
    /// the records show minimized and that are on screen were un-minimized
    /// by the Dock restart of the stop, and are minimized again.
    static let quickRestart: TimeInterval = 120
    /// When each window was minimized again lately (loop guard).
    private var loopGuard = ReminimizeLoopGuard()
    /// Window rules: minimizes ruled windows as soon as they appear.
    private let enforcer = WindowRuleEnforcer()
    private var runningAppsObservation: NSKeyValueObservation?
    /// Processes without a Dock icon that take part only because a window
    /// rule names them: only their ruled windows are recorded.
    private var ruledOnlyPids = Set<pid_t>()
    /// Windows that FreeDesk minimized lately, with the time (also ones
    /// without a record yet), for `WindowRegistry.Options.minimizedByFreeDesk`.
    private var recentMinimizes = RecentMinimizes()
    /// The windows that were minimized at the last scan, and the ones that
    /// were minimized just before the last macOS Dock restart.
    private var lastMinimizedKeys = Set<WindowKey>()
    private var restartMinimized = Set<WindowKey>()
    /// Seconds from the switch request to the end of its scan.
    private var lastScanSeconds: Double = 0

    init(appConfig: AppConfig, mock: Bool) {
        self.appConfig = appConfig
        self.mock = mock
        changed.sink { [weak self] in
            guard let self else { return }
            self.updateRuleTargets()
            guard self.activeId != self.lastPostedActive else { return }
            self.lastPostedActive = self.activeId
            NotificationCenter.default.post(name: Self.activeChanged, object: nil)
        }.store(in: &subscriptions)
    }

    private var config: FreeDeskConfig { appConfig.active }
    var workspaces: [Workspace] { config.workspaces }
    /// The target of a running switch: the Dock and the tile show it at
    /// once, while the windows follow.
    private var switchTarget: String?
    var activeId: String { switchTarget ?? state.active }
    var activeName: String { name(activeId) }
    func name(_ id: String) -> String { workspaces.first { $0.id == id }?.name ?? id }

    // MARK: start

    func start(dock: DockController) {
        self.dock = dock
        if !mock {
            switch WorkspaceStateStore.load(fileURL) {
            case .loaded(let s):
                state = s
                hadStateFile = true
                stateFileWritten = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
                let alive = s.records.filter(\.isAlive).count
                freedeskLog("workspaces: windows.json read: active \(s.active), \(alive) window records")
            case .missing:
                freedeskLog("workspaces: no windows.json yet; every open window joins the active workspace")
            case .damaged(let reason, let movedTo):
                freedeskLog("workspaces: windows.json could not be read (\(reason)); moved to \(movedTo ?? "nowhere"); starting with no records")
            }
        }
        applyConfig(force: true)
        // `$config` publishes before the new value is stored (willSet):
        // `applyConfig` runs after it, so it reads the new workspaces (and a
        // removed workspace's windows are reassigned and restored).
        appConfig.$config.map(\.active.workspaces).removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyConfig(force: false) } }
            }
            .store(in: &subscriptions)
        WindowPreviewSources.workspaces = self

        guard !mock else {
            freedeskLog("workspaces: mock mode; a switch changes only the Dock")
            return
        }
        let nc = NSWorkspace.shared.notificationCenter
        tokens.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            _ = pid
            MainActor.assumeIsolated { self?.requestScan(after: 0.5) }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            _ = pid
            MainActor.assumeIsolated { self?.requestScan(after: 0.3) }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.requestScan(after: 0.2) }
        })
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // macOS moves windows of a removed display during the next
            // second; the scans after that see where they ended.
            MainActor.assumeIsolated {
                self?.requestScan(after: 1.5)
                self?.requestScan(after: 4)
            }
        })
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.saveNow() }
        })
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.requestScan(after: 0) }
        }
        // Window rules: a ruled process is observed from the moment macOS
        // lists it, before it has finished starting.
        enforcer.onMinimized = { [weak self] events in self?.ruleMinimized(events) }
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateRuleTargets() } }
        }
        appConfig.$config.map { ($0.active.windowRules, $0.active.dock.instances) }
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .dropFirst()
            .sink { [weak self] _ in
                // After the new value is stored.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        freedeskLog("workspaces: window rules: \(self.config.windowRules.count) rules")
                        self.updateRuleTargets()
                        self.requestScan(after: 0)
                    }
                }
            }
            .store(in: &subscriptions)
        updateRuleTargets()
        requestScan(after: 0)
    }

    // MARK: window rules

    /// The processes that a window rule names, whatever their activation
    /// policy, for the enforcer.
    private func ruleTargets() -> [pid_t: WindowRuleEnforcer.Target] {
        let rules = config.windowRules
        guard !rules.isEmpty, !mock else { return [:] }
        let own = getpid()
        var out: [pid_t: WindowRuleEnforcer.Target] = [:]
        for p in RunMode.filterForDemo(runningApps.snapshotAll(), config: config) where p.pid != own {
            guard let key = WorkspaceAppKey.key(for: p, settings: config.dock),
                  WindowRuleMatcher.names(appKey: key, rules: rules) else { continue }
            out[p.pid] = .init(appKey: key, launched: p.launchTime.map { Date(timeIntervalSinceReferenceDate: $0) }
                                   ?? WindowRuleEnforcer.processStart(p.pid))
        }
        return out
    }

    private func updateRuleTargets() {
        guard !mock, AXIsProcessTrusted() else { return }
        // The committed active workspace; during a switch also its target,
        // whose windows the switch is about to show. A switch that does not
        // start leaves only the old workspace.
        var shown: Set<String> = [state.active]
        if let target = switchTarget { shown.insert(target) }
        if switching, let pending = state.pendingSwitch { shown.formUnion([pending.from, pending.to]) }
        enforcer.update(rules: config.windowRules, shownWorkspaces: shown, targets: ruleTargets())
    }

    /// The enforcer minimized ruled windows: their records (or the next
    /// scan's new records) take the minimize as FreeDesk's.
    private func ruleMinimized(_ events: [WindowRuleEnforcer.Event]) {
        let now = Date()
        for e in events {
            recentMinimizes.minimized([e.key], now: now)
            let launch = e.sinceLaunch.map { String(format: ", %.0f ms after the process started", $0 * 1000) } ?? ""
            freedeskLog("workspaces: window rule \(e.ruleId): window \(e.key.windowId) of \(e.appKey) minimized "
                        + String(format: "%.0f ms after %@", e.seconds * 1000, e.cause) + launch
                        + " (it belongs to \(name(e.workspace)))")
        }
        WindowRegistry.markMinimizedByFreeDesk(&state, events.map(\.key))
        requestScan(after: 0.3)
    }

    /// Follows the configuration: an active workspace that was removed is
    /// replaced by the first one, windows of removed workspaces join the
    /// active one (and are restored), and the hotkeys are registered again.
    private func applyConfig(force: Bool) {
        let list = config.workspaces
        guard force || list != lastConfigWorkspaces else { return }
        lastConfigWorkspaces = list
        guard let first = list.first else { return }
        let ids = list.map(\.id)
        if state.active.isEmpty { state.active = first.id }
        let restore = WindowRegistry.reassignRemoved(&state, valid: ids, fallback: ids.contains(state.active) ? state.active : first.id)
        if !restore.isEmpty {
            freedeskLog("workspaces: \(restore.count) windows of removed workspaces joined \(state.active); restoring them")
            let steps = restore.map { SwitchPlan.Restore(window: WindowKey(pid: $0.pid, windowId: $0.windowId),
                                                          unminimize: true, frame: nil, source: .noTarget) }
            run(minimize: [], restore: steps, front: nil) { _ in }
        }
        dock?.currentWorkspaceId = state.active
        registerHotkeys()
        scheduleSave()
        changed.send()
    }

    private func registerHotkeys() {
        var registrations: [HotkeyCenter.Registration] = []
        var problems: [String] = []
        for w in config.workspaces where !w.shortcut.isEmpty {
            do {
                let key = try Hotkey.parse(w.shortcut)
                let id = w.id
                registrations.append(.init(hotkey: key) { [weak self] in self?.switchTo(id, source: "shortcut \(key.symbols)") })
            } catch {
                problems.append("\(w.name): shortcut \"\(w.shortcut)\" \(error)")
            }
        }
        problems += HotkeyCenter.shared.set(group: "workspaces", hotkeys: registrations)
        hotkeyProblems = problems
        for p in problems { freedeskLog("workspaces: hotkey: \(p)") }
        freedeskLog("workspaces: hotkeys \(registrations.map(\.hotkey.symbols).joined(separator: ", "))")
    }

    // MARK: scanning

    /// The processes whose windows take part, with their app keys.
    private func processes() -> [Int32: String] {
        let own = getpid()
        var out: [Int32: String] = [:]
        for p in RunMode.filterForDemo(runningApps.snapshot(), config: config) where p.pid != own {
            if let key = WorkspaceAppKey.key(for: p, settings: config.dock) { out[p.pid] = key }
        }
        // A process without a Dock icon takes part when a window rule names
        // it (only its ruled windows are recorded).
        var ruledOnly = Set<pid_t>()
        for (pid, target) in ruleTargets() where out[pid] == nil {
            out[pid] = target.appKey
            ruledOnly.insert(pid)
        }
        ruledOnlyPids = ruledOnly
        return out
    }

    func requestScan(after delay: TimeInterval) {
        guard !mock else { return }
        if delay <= 0 {
            scanWork?.cancel()
            scanWork = nil
            runScan()
            return
        }
        if scanWork != nil { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.scanWork = nil
                self?.runScan()
            }
        }
        scanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func runScan() {
        guard !switching else { return }
        guard AXIsProcessTrusted() else {
            if !warnedNoAccessibility {
                warnedNoAccessibility = true
                freedeskLog("workspaces: needs Accessibility; a switch changes only the Dock until it is granted")
            }
            return
        }
        warnedNoAccessibility = false
        guard !scanInFlight else { scanAgain = true; return }
        scanInFlight = true
        scan { [weak self] out in
            guard let self else { return }
            self.scanInFlight = false
            self.reconcile(out, allowAdoption: true)
            if self.firstScanDone, let pending = self.state.pendingSwitch, !self.switching {
                self.resume(pending)
            }
            if self.scanAgain {
                self.scanAgain = false
                self.runScan()
            }
        }
    }

    /// Scans on the workspace queue; `then` runs on the main thread.
    private func scan(then: @escaping (WindowScanOutput) -> Void) {
        let processes = processes()
        let displays = WorkspaceDisplay.current()
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let now = Date()
        let discover = Set(processes.keys.filter { discoveryBackoff.due($0, now: now) })
        queue.async {
            let out = WindowScanner.scan(processes: processes, displays: displays, frontmost: frontmost, discover: discover)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { then(out) }
            }
        }
    }

    private func reconcile(_ out: WindowScanOutput, allowAdoption: Bool, switchingTo: String? = nil) {
        var out = out
        // A process without a Dock icon that a rule names: only its ruled
        // windows take part.
        let rules = config.windowRules
        out.scan.observed.removeAll { w in
            ruledOnlyPids.contains(w.pid) && WindowRuleMatcher.rule(appKey: w.app, title: w.title, rules: rules) == nil
        }
        let minimizedNow = Set(out.scan.observed.filter(\.isMinimized).map { WindowKey(pid: $0.pid, windowId: $0.windowId) })
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        if !firstScanDone || dock != dockPid {
            // FreeDesk's start restarts the Dock a moment later; a restart
            // un-minimizes windows during the next seconds. The windows that
            // were minimized before it are minimized again, in every
            // workspace.
            reminimizeUntil = Date().addingTimeInterval(firstScanDone ? 10 : 15)
            restartMinimized = firstScanDone ? lastMinimizedKeys : minimizedNow
            if !firstScanDone, let written = stateFileWritten, Date().timeIntervalSince(written) < Self.quickRestart {
                // FreeDesk's stop restored the macOS Dock (a restart) a moment
                // ago: windows minimized at the last scan before the stop.
                let before = WindowRegistry.minimizedAtLastScan(state)
                restartMinimized.formUnion(before)
                let back = before.filter { k in out.scan.observed.contains { $0.windowId == k.windowId && $0.pid == k.pid && !$0.isMinimized } }
                if !back.isEmpty {
                    freedeskLog("workspaces: \(back.count) windows that were minimized before FreeDesk restarted are on screen (the macOS Dock restart un-minimized them); minimized again")
                }
            }
            if firstScanDone { freedeskLog("workspaces: the macOS Dock restarted; windows that it un-minimizes are minimized again (\(restartMinimized.count) were minimized)") }
        }
        dockPid = dock
        lastMinimizedKeys = minimizedNow
        var corrections: [SwitchPlan.Restore] = []
        if let v = verify, Date() >= v.notBefore {
            verify = nil
            if Date() < v.until {
                // A window on no display was moved there by its app after the
                // restore (to hide it): not moved back.
                for w in out.scan.observed where !w.isMinimized && !w.isFullScreen && w.display != nil {
                    let key = WindowKey(pid: w.pid, windowId: w.windowId)
                    if let target = v.targets[key], !WindowRegistry.sameFrame(target, w.frame) {
                        corrections.append(SwitchPlan.Restore(window: key, unminimize: false, frame: target, source: .record))
                    }
                }
            }
        }
        elements = out.elements
        lastObserved = out.scan.observed
        updateCoverage(out)
        let firstScan = !firstScanDone
        let options = WindowRegistry.Options(
            startup: firstScan ? (hadStateFile ? .restart : .firstUse) : .running,
            allowAdoption: allowAdoption && state.pendingSwitch == nil && Date() >= adoptionBlockedUntil,
            refusedMinimize: refusedMinimize,
            layouts: appConfig.layouts.active,
            dockRestarted: Date() < reminimizeUntil,
            minimizedBeforeDockRestart: restartMinimized,
            rules: rules,
            minimizedByFreeDesk: recentMinimizes.current(now: Date()),
            switchingTo: switchingTo)
        let hiddenBefore = hiddenSignature()
        var result = WindowRegistry.reconcile(&state, scan: out.scan, options: options)
        firstScanDone = true
        // Goals that are not met: acted on again, each window with a growing
        // interval. Keys that are no longer needed are forgotten.
        let now = Date()
        actionBackoff.retain(Set(result.retryRestore + result.reminimize))
        let retryKeys = result.retryRestore.filter { actionBackoff.due($0, now: now) }
        result.reminimize = result.reminimize.filter { actionBackoff.due($0, now: now) }
        for key in retryKeys + result.reminimize { actionBackoff.failed(key, now: now) }
        let retrySteps = retryKeys.map { SwitchPlan.Restore(window: $0, unminimize: true, frame: nil, source: .record) }
        if !retrySteps.isEmpty { freedeskLog("workspaces: \(retrySteps.count) windows of the active workspace are still minimized after the switch; restoring them again") }
        for c in corrections {
            // The record keeps the target, not the frame the app moved to.
            if let i = state.records.firstIndex(where: { $0.isAlive && $0.windowId == c.window.windowId && $0.pid == c.window.pid }),
               let f = c.frame { state.records[i].frame = f }
        }
        if !corrections.isEmpty {
            freedeskLog("workspaces: \(corrections.count) restored windows changed their frame after the restore; set back")
        }
        refusedMinimize = refusedMinimize.filter { id in out.scan.observed.contains { $0.windowId == id && !$0.isMinimized } }

        if firstScan {
            let alive = state.records.filter(\.isAlive)
            let counts = Dictionary(grouping: alive, by: \.workspace).map { "\($0.key) \($0.value.count)" }.sorted()
            freedeskLog("workspaces: first scan in \(String(format: "%.2f", out.duration)) s: \(out.scan.observed.count) windows; records: \(counts.joined(separator: ", "))")
        }
        for p in result.placements where p.arrival != .found {
            let what: String
            switch p.arrival {
            case .new: what = "new window"
            case .rejoined(let reason): what = "recreated window (matched by \(reason.rawValue))"
            case .found: what = "window"
            }
            let app = state.record(windowId: p.windowId, pid: p.pid)?.app ?? "?"
            freedeskLog("workspaces: \(what) \(p.windowId) of \(app) → \(p.workspace)"
                        + (p.frame != nil ? ", moved to its saved frame" : "") + (p.minimize ? ", minimized" : ""))
        }
        for a in result.adopted {
            freedeskLog("workspaces: window \(a.windowId) of \(a.from) was un-minimized by hand; it joins \(state.active)")
        }

        // An app that restores the same window again and again is left
        // alone after 3 times in a minute (no loop), except a window that a
        // window rule keeps out of the active workspace.
        let looping = loopGuard.record(result.reminimize, ruled: result.ruled, now: now)
        if !looping.isEmpty {
            result.reminimize.removeAll { looping.contains($0) }
            refusedMinimize.formUnion(looping.map(\.windowId))
            freedeskLog("workspaces: windows \(looping.map(\.windowId).sorted()) keep coming back on screen; left alone")
        }
        let ruledAgain = result.reminimize.filter { result.ruled.contains($0) }
        if ruledAgain.count < result.reminimize.count {
            freedeskLog("workspaces: \(result.reminimize.count - ruledAgain.count) windows came back on screen without being focused (Dock restart or the app); minimized again")
        }
        if !ruledAgain.isEmpty {
            freedeskLog("workspaces: \(ruledAgain.count) windows that a window rule keeps in another workspace are on screen; minimized again")
        }
        // Windows that a scan placed or that belong to another workspace.
        let minimize = result.placements.filter(\.minimize).map { WindowKey(pid: $0.pid, windowId: $0.windowId) } + result.reminimize
        var restore = retrySteps + corrections + result.placements.compactMap { p -> SwitchPlan.Restore? in
            guard let f = p.frame else { return nil }
            return SwitchPlan.Restore(window: WindowKey(pid: p.pid, windowId: p.windowId), unminimize: false, frame: f, source: .savedLayout)
        }
        let back = DisplayReturn.plan(state: state, observed: out.scan.observed, displays: out.scan.displayFrames)
        if !back.isEmpty {
            freedeskLog("workspaces: a display returned; \(back.count) windows go back to it")
            restore += back
        }
        if !minimize.isEmpty || !restore.isEmpty {
            run(minimize: minimize, restore: restore, front: nil) { [weak self] report in
                self?.refusedMinimize.formUnion(report.refusedMinimize.map(\.windowId))
            }
        }
        if result.changed { scheduleSave() }
        if !result.adopted.isEmpty || !result.placements.isEmpty || hiddenSignature() != hiddenBefore {
            changed.send()
        }
    }

    /// Which apps have windows in which workspaces (the Dock's hidden
    /// entries depend on it).
    private func hiddenSignature() -> [String] {
        state.records.filter(\.isAlive).map { "\($0.pid):\($0.workspace)" }.sorted() + degradedPids.map { "degraded:\($0)" }.sorted()
    }

    /// Apps whose accessibility answer misses on-screen windows: logged when
    /// the set changes, named in the workspace tile and panel; the other
    /// discovery paths run again with a growing interval.
    private func updateCoverage(_ out: WindowScanOutput) {
        let now = Date()
        for pid in out.discoveryTried {
            if out.scan.degradedPids.contains(pid) { discoveryBackoff.failed(pid, now: now) } else { discoveryBackoff.succeeded(pid) }
        }
        discoveryBackoff.retain(Set(out.scan.runningApps.keys))
        // A degraded app that was not tried in this scan stays degraded.
        var degraded = out.scan.degradedPids
        for pid in degradedPids where !out.discoveryTried.contains(pid) && out.scan.runningApps[pid] != nil
            && !out.scan.observed.contains(where: { $0.pid == pid }) {
            degraded.insert(pid)
        }
        guard degraded != degradedPids else { return }
        degradedPids = degraded
        degradedApps = degraded.compactMap { NSRunningApplication(processIdentifier: $0)?.localizedName }.sorted()
        if degraded.isEmpty {
            freedeskLog("workspaces: every app lists its windows again")
        } else {
            freedeskLog("workspaces: Accessibility does not list all on-screen windows of \(degradedApps.joined(separator: ", ")); their windows keep their workspace, a switch cannot move them, FreeDesk tries again")
        }
        changed.send()
    }

    // MARK: switching

    /// Switches to `id`. A switch while another one runs is done after it;
    /// a later request replaces a queued one. `completion` gets the result
    /// when the switch has ended (the windows were moved, or why not).
    func switchTo(_ id: String, source: String, completion: ((WorkspaceSwitchResult) -> Void)? = nil) {
        guard workspaces.contains(where: { $0.id == id }) else {
            freedeskLog("workspaces: no workspace \"\(id)\"")
            completion?(.notStarted("no workspace \"\(id)\""))
            return
        }
        if switching {
            queuedCompletion?(.replaced(by: name(id)))
            queuedSwitch = id
            queuedCompletion = completion
            return
        }
        guard id != state.active || state.pendingSwitch != nil else {
            completion?(.alreadyActive)
            return
        }
        let from = state.active
        let started = Date()
        if mock || !AXIsProcessTrusted() {
            state.active = id
            dock?.currentWorkspaceId = id
            scheduleSave()
            changed.send()
            freedeskLog("workspaces: \(name(from)) → \(name(id)) (\(source)); Dock only" + (mock ? " (mock mode)" : " (no Accessibility)"))
            completion?(mock ? .switched(minimized: 0, restored: 0, unreachable: 0) : .dockOnly)
            return
        }
        switching = true
        // The Dock and the tile change at once; the windows follow.
        switchTarget = id
        dock?.currentWorkspaceId = id
        changed.send()
        scanWork?.cancel()
        scanWork = nil
        scan { [weak self] out in
            guard let self else { return }
            self.lastScanSeconds = Date().timeIntervalSince(started)
            // The leaving workspace's records get its last frames and order.
            // The target's windows are not minimized by this scan: the plan
            // below works from the same scan.
            self.reconcile(out, allowAdoption: true, switchingTo: id)
            let before = self.state
            _ = SwitchPlanner.begin(&self.state, to: id, now: started)
            self.switchTarget = nil
            // No window changes before the switch and its goals are on disk:
            // after a crash, the next start must know what was intended.
            guard self.saveNow() else {
                self.state = before
                self.switching = false
                self.dock?.currentWorkspaceId = before.active
                self.switchError = "The switch to \(self.name(id)) did not start: windows.json could not be written."
                freedeskLog("workspaces: \(self.switchError!) No window was changed.")
                NSSound.beep()
                self.changed.send()
                completion?(.notStarted(self.switchError!))
                self.runQueuedSwitch()
                return
            }
            self.switchError = nil
            self.execute(from: from, to: id, observed: out.scan.observed, displays: out.scan.displayFrames,
                         started: started, source: source, completion: completion)
        }
    }

    /// Finishes a switch that was pending when FreeDesk stopped.
    private func resume(_ pending: PendingSwitch) {
        guard workspaces.contains(where: { $0.id == pending.to }) else {
            SwitchPlanner.finish(&state)
            scheduleSave()
            return
        }
        freedeskLog("workspaces: finishing the switch \(pending.from) → \(pending.to) that was pending at start")
        switching = true
        dock?.currentWorkspaceId = pending.to
        // The goals written before the interruption stay in the records;
        // windows that this run cannot reach are handled by later scans.
        execute(from: pending.from, to: pending.to, observed: lastObserved,
                displays: WorkspaceDisplay.usableFrames(WorkspaceDisplay.current()), started: Date(),
                source: "pending switch")
    }

    private func execute(from: String, to: String, observed: [ObservedWindow], displays: [String: CGRect],
                         started: Date, source: String, completion: ((WorkspaceSwitchResult) -> Void)? = nil) {
        let plan = SwitchPlanner.plan(state: state, from: from, to: to, observed: observed,
                                      displays: displays, layouts: appConfig.layouts.active)
        let names = Dictionary(workspaces.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        // Targets for the check after the switch: every restored window
        // whose record has a connected display.
        var targets: [WindowKey: CGRect] = [:]
        for step in plan.restore {
            if let f = step.frame { targets[step.window] = f; continue }
            if let r = state.record(windowId: step.window.windowId, pid: step.window.pid),
               let d = r.display, let current = displays[d] {
                targets[step.window] = ScreenPlacement.place(r.frame, recordedDisplay: r.displayFrame, current: current)
            }
        }
        run(minimize: plan.minimize, restore: plan.restore, front: plan.front) { [weak self] report in
            guard let self else { return }
            // After the restore animations (about half a second).
            self.verify = (targets, Date().addingTimeInterval(0.8), Date().addingTimeInterval(5))
            SwitchPlanner.finish(&self.state)
            self.saveNow()
            self.switching = false
            self.refusedMinimize = Set(report.refusedMinimize.map(\.windowId))
            self.adoptionBlockedUntil = Date().addingTimeInterval(2)
            let seconds = Date().timeIntervalSince(started)
            let sources = Dictionary(grouping: plan.restore, by: \.source).map { "\($0.key.rawValue) \($0.value.count)" }.sorted()
            var line = "workspaces: \(names[from] ?? from) → \(names[to] ?? to) (\(source)) in \(String(format: "%.2f", seconds)) s: "
                + "\(report.minimized) minimized, \(report.restored) restored, \(report.framesSet) frames set (\(sources.joined(separator: ", ")))"
            if plan.unreachable > 0 {
                line += ", \(plan.unreachable) not reachable (another Space, an app that did not answer or does not list them; their goals stay until a scan reaches them)"
            }
            if !report.refusedMinimize.isEmpty { line += ", \(report.refusedMinimize.count) refused to minimize" }
            if !report.refusedSize.isEmpty {
                line += ", size refused by \(report.refusedSize.count) (position set, size left)"
            }
            if !report.hung.isEmpty { line += ", no answer from pids \(report.hung.sorted())" }
            if report.skippedAfterDeadline > 0 { line += ", \(report.skippedAfterDeadline) skipped after the time limit" }
            line += "; scan \(String(format: "%.2f", self.lastScanSeconds)) s, phases " + report.phases.map { String(format: "%.2f", $0) }.joined(separator: "/") + " s"
            freedeskLog(line)
            self.changed.send()
            completion?(.switched(minimized: report.minimized, restored: report.restored, unreachable: plan.unreachable))
            if !self.runQueuedSwitch() { self.requestScan(after: 1) }
        }
    }

    /// Starts the queued switch, if any. True when one was queued.
    @discardableResult
    private func runQueuedSwitch() -> Bool {
        guard let next = queuedSwitch else { return false }
        let completion = queuedCompletion
        queuedSwitch = nil
        queuedCompletion = nil
        switchTo(next, source: "queued", completion: completion)
        return true
    }

    /// Runs window actions on the workspace queue: minimize, then
    /// un-minimize, then (after the restore animation started) frames, then
    /// the front window. A switch stops calling apps after 8 seconds.
    private func run(minimize: [WindowKey], restore: [SwitchPlan.Restore], front: WindowKey?,
                     done: @escaping (WindowActuator.Report) -> Void) {
        let elements = self.elements
        // The records say "minimized by FreeDesk" before the calls, so a scan
        // between a call and its report does not take it for the app's.
        let now = Date()
        recentMinimizes.minimized(minimize, now: now)
        WindowRegistry.markMinimizedByFreeDesk(&state, minimize)
        // A window that FreeDesk un-minimizes on purpose is not one that a
        // Dock restart un-minimized.
        restartMinimized.subtract(restore.filter(\.unminimize).map(\.window))
        let done: (WindowActuator.Report) -> Void = { [weak self] report in
            // A restored window that its app minimizes again before a scan
            // saw it on screen stays minimized (`WindowRegistry`).
            if let self, !report.restoredWindows.isEmpty {
                WindowRegistry.markRestored(&self.state, report.restoredWindows)
                self.recentMinimizes.restored(report.restoredWindows)
            }
            done(report)
        }
        queue.async {
            // One health state for all phases: an app that stopped answering
            // in one phase is not called in the next ones.
            let health = ActionHealth(deadline: Date().addingTimeInterval(8))
            var report = WindowActuator.Report()
            let t1 = WindowActuator.perProcess(minimize, pid: \.pid, health: health, into: &report) { a, ref in
                a.minimize(ref, elements[ref])
            }
            let unminimize = restore.filter(\.unminimize)
            let t2 = WindowActuator.perProcess(unminimize, pid: \.window.pid, health: health, into: &report) { a, step in
                a.unminimize(step.window, elements[step.window])
            }
            // A window that is still coming back from the Dock can ignore a
            // new frame.
            let framed = restore.filter { $0.frame != nil && elements[$0.window] != nil }
            if !unminimize.isEmpty && !framed.isEmpty { usleep(350_000) }
            let t3 = WindowActuator.perProcess(framed, pid: \.window.pid, health: health, into: &report) { a, step in
                a.setFrame(step.frame!, elements[step.window]!, step.window, display: step.display)
            }
            report.phases = [t1, t2, t3]
            DispatchQueue.main.async {
                MainActor.assumeIsolated { done(report) }
            }
            // Front-to-back order: the apps restored their windows at the
            // same time, so the order is set after the restore animations
            // (about 0.4 s): every restored window is raised from back to
            // front, then the front window's app is activated.
            guard !restore.isEmpty || front != nil else { return }
            if !unminimize.isEmpty { usleep(450_000) }
            let start = Date()
            let actuator = WindowActuator(health: ActionHealth(deadline: Date().addingTimeInterval(4)))
            for step in restore where step.window != front { actuator.raise(step.window, elements[step.window], activate: false) }
            if let front { actuator.raise(front, elements[front], activate: true) }
            let seconds = Date().timeIntervalSince(start)
            if restore.count > 1 || front != nil {
                freedeskLog("workspaces: window order set in \(String(format: "%.2f", seconds)) s (\(restore.count) windows" + (front != nil ? ", front window raised)" : ")"))
            }
        }
    }

    // MARK: membership

    /// Moves one window to another workspace; it is minimized when that
    /// workspace is not active.
    func move(window: WindowKey, to workspace: String) {
        guard workspaces.contains(where: { $0.id == workspace }) else { return }
        let minimize = WindowRegistry.move(&state, windowId: window.windowId, pid: window.pid, to: workspace)
        freedeskLog("workspaces: window \(window.windowId) moved to \(workspace) by hand")
        if minimize && !mock { run(minimize: [window], restore: [], front: nil) { _ in } }
        scheduleSave()
        changed.send()
    }

    /// Moves every window of the active workspace that belongs to `pids`.
    func moveWindows(pids: [pid_t], to workspace: String) {
        let set = Set(pids)
        let refs = state.alive(in: state.active).filter { set.contains($0.pid) }
            .map { WindowKey(pid: $0.pid, windowId: $0.windowId) }
        for ref in refs { move(window: ref, to: workspace) }
    }

    /// The other workspaces, for "Move to" menus.
    func moveTargets() -> [(id: String, name: String)] {
        workspaces.filter { $0.id != state.active }.map { ($0.id, $0.name) }
    }

    // MARK: saved layout

    /// "Save layout": the workspace's windows with their recorded display
    /// and frame, written to `layouts.json`. Returns a message for Settings.
    func saveLayout(workspace: String, completion: @escaping (String) -> Void) {
        let write: () -> Void = { [weak self] in
            guard let self else { return }
            let layout = SavedLayoutMatcher.build(workspace: workspace, state: self.state, savedAt: Date())
            let current = self.appConfig.layouts.active
            var updated = current
            updated.set(layout)
            switch self.appConfig.saveLayouts(updated, base: current) {
            case .saved, .merged:
                let displays = Set(layout.windows.map(\.display)).count
                freedeskLog("workspaces: layout of \(workspace) saved: \(layout.windows.count) windows on \(displays) displays")
                completion("Saved: \(layout.windows.count) windows on \(displays) display\(displays == 1 ? "" : "s").")
            case .invalid(let issues):
                completion("Not saved: " + issues.map(\.description).joined(separator: "; "))
            case .conflict:
                completion("Not saved: layouts.json changed on disk at the same place.")
            case .fileHasProblems:
                completion("Not saved: layouts.json has problems. Fix the file first.")
            }
        }
        // The active workspace's records follow its windows; a fresh scan
        // first takes the last moves into account.
        if workspace == state.active && !mock && AXIsProcessTrusted() && !switching {
            scan { [weak self] out in
                self?.reconcile(out, allowAdoption: true)
                write()
            }
        } else {
            write()
        }
    }

    // MARK: Dock and previews

    /// Running apps that are not pinned here and have windows only in other
    /// workspaces.
    func hiddenDockEntries(_ apps: [DockAppEntry]) -> Set<String> {
        WorkspaceVisibility.hiddenDockEntries(apps: apps, state: state, degraded: degradedPids)
    }

    func windowCounts(pids: [pid_t]) -> (active: Int, other: Int) {
        WorkspaceVisibility.windowsInActive(pids: pids, state: state)
    }

    func previewSplit(app: DockAppEntry, windows: [PreviewWindow]) -> (shown: [PreviewWindow], other: OtherWorkspaceWindows?) {
        let names = Dictionary(workspaces.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return WorkspaceVisibility.previewSplit(windows: windows, state: state, names: names)
    }

    // MARK: windows.json

    private func scheduleSave() {
        guard !mock else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { _ = self?.saveNow() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Writes `windows.json` now. Returns false when the write failed.
    @discardableResult
    func saveNow() -> Bool {
        guard !mock else { return true }
        saveWork?.cancel()
        saveWork = nil
        do {
            try WorkspaceStateStore.save(state, to: fileURL)
            return true
        } catch {
            freedeskLog("workspaces: cannot write windows.json: \(error)")
            return false
        }
    }
}
