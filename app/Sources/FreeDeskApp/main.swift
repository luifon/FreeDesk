import AppKit
import Combine
import FreeDeskCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: NotchPanel!
    private var space: CGSSpace!
    private var container: NotchContainerView!
    private var bandView: CollapsedBandView!
    private var carousel: CarouselPanelView!
    private let meetings = MeetingSource()

    private var geo: NotchGeometry!
    private var isExpanded = false

    private var lastCards: [NotchMeetingCard] = []
    /// Shown in the bar instead of a meeting ("No calendar access").
    private var barMessage: String?
    /// The dictation state (W8), shown in the bar while it is not idle.
    private var dictation: DictationPhase = .idle
    private var dictationSubscription: AnyCancellable?
    /// Updates the elapsed time in the bar once a second while recording.
    private var recordingTimer: Timer?
    /// Red meetings whose flash was stopped by a click on any surface (the
    /// app's one state, `MeetingAcknowledgementCenter`).
    private var acknowledged: MeetingAcknowledgements {
        MainActor.assumeIsolated { MeetingAcknowledgementCenter.shared.state }
    }
    private var acknowledgementSubscription: AnyCancellable?
    private var flashTimer: Timer?
    private var flashBright = false

    /// File-fed widgets (news, weather, finance and every `widgets.custom`
    /// entry) and the Dock tiles and panels that show them.
    private var widgetLibrary: WidgetLibrary!
    private var widgetHost: WidgetHost!
    private var widgetStrip: WidgetStripWindow?
    private var widgetSubscription: AnyCancellable?
    /// One binder per notch page that shows a widget, by widget id.
    private var notchBinders: [String: WidgetPanelBinder] = [:]
    /// True while the free-text reason editor is up. The panel must not collapse
    /// out from under a reader who is typing into it.
    private var feedbackEditorOpen = false
    private var mockMode = false

    /// The meetings page uses the approved mock's width; the other pages
    /// keep the width they had before P6, so their layout does not change.
    /// The width of the open notch panel, the same for every page (the
    /// approved mock's 566 points), so the panel and the bar do not change
    /// width when the page changes.
    private let pageWidth: CGFloat = 566
    private let barExtra: CGFloat = 2            // bottom edge hangs below the notch
    private var bandHeight: CGFloat { geo.topInset + barExtra }

    /// Owner of config.json and layouts.json; the Settings window edits it.
    private var appConfig: AppConfig!
    private var settings: SettingsWindowController!
    private var configSubscription: AnyCancellable?
    private var notchEnabledSubscription: AnyCancellable?
    /// `notch.enabled`: false shows no notch bar and no notch panel.
    private var notchEnabled = true
    /// Notch pages from the configuration, in order.
    private var notchPages: [String] = NotchSettings().pages
    /// A feature that reads the calendar is turned on (`usesCalendar`): the
    /// notch's meetings page or a calendar widget in a Dock.
    private var calendarInUse = false
    /// The notch's updates from the calendar service (events, access, the
    /// minute tick).
    private var calendarSubscription: AnyCancellable?
    /// The notch shows meetings only when its pages include "meetings"; a
    /// calendar used only in the Dock leaves the band empty.
    private var notchShowsMeetings: Bool { notchPages.contains("meetings") }

    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var scrollActive = false        // a list gesture is running
    private var collapsePending = false     // the pointer left mid-gesture

    func applicationDidFinishLaunching(_ notification: Notification) {
        BackgroundCursor.enable()
        migrateSupportFolder()
        startConfiguration()
        guard let g = NotchGeometry.current() else {
            log("no notched display found"); NSApp.terminate(nil); return
        }
        geo = g

        container = NotchContainerView(frame: .zero)
        container.autoresizesSubviews = true
        bandView = CollapsedBandView(frame: .zero)
        bandView.gapWidth = geo.gapWidth
        bandView.autoresizingMask = [.width, .minYMargin]     // pinned to the top, fixed height
        carousel = CarouselPanelView(frame: .zero)
        carousel.wantsLayer = true
        carousel.autoresizingMask = [.width, .height]         // fills the space below the band
        carousel.isHidden = true
        carousel.pages = defaultPages()
        container.addSubview(bandView)
        container.addSubview(carousel)
        container.onHoverChange = { [weak self] hovering in self?.hoverChanged(hovering) }
        container.onRightClick = { [weak self] event in self?.showNotchMenu(event) }
        carousel.onCardClick = { [weak self] id in self?.acknowledge(id) }
        carousel.onPageChange = { [weak self] in
            guard let self else { return }
            self.endReasonMode()
            self.resizeToCurrentPage()
            self.updateFlash()
        }

        panel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: bandHeight))
        panel.contentView = container
        panel.acceptsMouseMovedEvents = true
        panel.orderFrontRegardless()

        space = CGSSpace(level: 2_147_483_647)
        space.windows = [panel]

        applyCollapsedFrame()
        applyNotchEnabled()
        openSettingsFromEnvironment()
        openGalleryOnNewInstall()

        startDictationState()
        followAcknowledgements()

        if RunMode.usesSyntheticData {
            mockMode = true
            // Synthetic meetings (`CalendarMockData`, the same data as the
            // calendar widget; `FREEDESK_MOCK_CALENDAR` sets the time of the
            // next meeting) and synthetic widget files. SYNTHETIC ONLY: this
            // repo is public.
            CalendarService.shared.useMockFromEnvironment()
            MainActor.assumeIsolated {
                widgetLibrary.inject(MockWidgets.documents(), widgets: MockWidgets.widgets)
                widgetLibrary.applyDateGroups(of: appConfig.active.widgets.custom)
                NotificationCenter.default.post(name: DockWidgetSlots.tilesChanged, object: nil)
                showWidgetStripFromEnvironment()
            }
            updateCalendarUse()
            openWidgetFromEnvironment()
            if ProcessInfo.processInfo.environment["FREEDESK_MOCK_EXPAND"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    if let p = ProcessInfo.processInfo.environment["FREEDESK_MOCK_PAGE"] {
                        if let i = Int(p) {
                            self.carousel.index = i
                        } else if let i = self.carousel.pages.firstIndex(where: { $0.name == p.lowercased() }) {
                            self.carousel.index = i
                        }
                    }
                    self.setExpanded(true)
                }
            }
            return
        }

        updateCalendarUse()

        MainActor.assumeIsolated {
            showWidgetStripFromEnvironment()
        }
        openWidgetFromEnvironment()
        rebuildPages()

        log("FreeDesk up")
    }

    /// Copies FreeDesk's own files from the folder of the earlier app name.
    /// A failure is logged and the app still starts.
    private func migrateSupportFolder() {
        do {
            let outcome = try SupportFolderMigration.run(paths: .standard)
            if !outcome.copied.isEmpty {
                log("copied from the legacy support folder: \(outcome.copied.joined(separator: ", "))")
            }
        } catch {
            log("support folder migration failed: \(error)")
        }
    }

    // MARK: configuration and Settings

    /// Reads config.json (created with defaults when missing) and watches it.
    /// Settings and the notch follow every valid change.
    private func startConfiguration() {
        // AppKit calls the delegate on the main thread; the configuration
        // types are main-actor isolated.
        MainActor.assumeIsolated { startConfigurationOnMain() }
    }

    @MainActor private func startConfigurationOnMain() {
        appConfig = AppConfig()
        appConfig.start()
        // Before any widget reads the configuration.
        if appConfig.isNewInstall, !DemoMode.isOn { adaptNewInstall() }
        settings = SettingsWindowController(app: appConfig)
        // The Dock (P3): its windows, the macOS Dock hiding and restore.
        DockRuntime.shared.start(appConfig: appConfig) { [weak self] tab in self?.settings.show(tab: tab) }
        notchPages = appConfig.active.notch.pages
        notchEnabled = appConfig.active.notch.enabled
        calendarInUse = appConfig.active.usesCalendar
        startWidgets()
        notchEnabledSubscription = appConfig.$config
            .map { $0.active.notch.enabled }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.notchEnabled = enabled
                self.applyNotchEnabled()
            }
        configSubscription = appConfig.$config
            .map { ($0.active.notch.pages, $0.active.usesCalendar) }
            .removeDuplicates { $0 == $1 }
            .dropFirst()
            .sink { [weak self] pages, usesCalendar in
                guard let self else { return }
                self.notchPages = pages
                self.calendarInUse = usesCalendar
                guard self.carousel != nil, !self.mockMode else { return }
                self.updateCalendarUse()
                self.rebuildPages()
            }
    }

    /// Creates the widget library and host. The library follows
    /// `widgets.custom` and `actions` in the configuration; the notch pages
    /// follow every widget change.
    @MainActor private func startWidgets() {
        widgetLibrary = WidgetLibrary()
        widgetHost = WidgetHost(library: widgetLibrary)
        widgetHost.editConfig = { [weak self] change in
            MainActor.assumeIsolated {
                guard let self else { return }
                let base = self.appConfig.active
                self.appConfig.save(change(base), base: base)
            }
        }
        widgetLibrary.localListHandler = { [weak self] action, item, id, fields in
            self?.localLists.handle(action, item: item, widget: id, fields: fields) ?? "the list is not available"
        }
        if !RunMode.usesSyntheticData {
            // The local lists write their widget files before the library
            // reads them.
            localLists.configure(widgets: appConfig.active.widgets.custom)
            widgetLibrary.configure(widgets: appConfig.active.widgets.custom, actions: appConfig.active.actions)
        }
        let mock = RunMode.usesSyntheticData
        let calendarMock = mock && RunMode.usesSyntheticData(widget: BuiltInWidget.calendar.rawValue)
        CalendarService.shared.configure(appConfig.active.widgets.calendar, mock: calendarMock)
        widgetHost.configureBuiltIns(appConfig.active, mock: mock)
        widgetHost.attachToDock()
        appConfig.$config
            .map(\.active)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] config in
                MainActor.assumeIsolated {
                    CalendarService.shared.configure(config.widgets.calendar, mock: calendarMock)
                    self?.widgetHost.configureBuiltIns(config, mock: mock)
                }
            }
            .store(in: &widgetConfigSubscriptions)
        widgetSubscription = widgetLibrary.changes
            .sink { [weak self] id in
                MainActor.assumeIsolated { self?.widgetChanged(id) }
            }
        appConfig.$config
            .map { ($0.active.widgets.custom, $0.active.actions) }
            .removeDuplicates { $0 == $1 }
            .dropFirst()
            .sink { [weak self] custom, actions in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard !self.mockMode, self.carousel != nil else {
                        self.widgetLibrary.applyDateGroups(of: custom)
                        return
                    }
                    self.localLists.configure(widgets: custom)
                    self.widgetLibrary.configure(widgets: custom, actions: actions)
                    self.rebuildPages()
                    NotificationCenter.default.post(name: DockWidgetSlots.tilesChanged, object: nil)
                }
            }
            .store(in: &widgetConfigSubscriptions)
    }

    private var widgetConfigSubscriptions = Set<AnyCancellable>()
    /// The lists FreeDesk keeps itself (`source: "local-list"`).
    @MainActor private lazy var localLists = LocalListCenter()

    /// A widget's file, records or item status changed: update its notch page.
    @MainActor private func widgetChanged(_ id: String) {
        guard carousel != nil, notchPages.contains(id) else { return }
        let hadPage = carousel.pages.contains { $0.name == id }
        let hasData = widgetLibrary.states[id].map { $0 != .missing } ?? false
        if hadPage != hasData {
            rebuildPages()
            return
        }
        notchBinders[id]?.refresh()
        carousel.needsDisplay = true
        resizeToCurrentPage()
    }

    /// `FREEDESK_WIDGET_STRIP=1` shows the Dock widget tiles in a row at the
    /// bottom of the main display (`WidgetStripWindow`).
    @MainActor private func showWidgetStripFromEnvironment() {
        let env = ProcessInfo.processInfo.environment
        guard env["FREEDESK_WIDGET_STRIP"] == "1" else { return }
        var entries: [(widgetId: String, appBundleId: String?)] = widgetLibrary.widgets
            .filter { $0.surfaces.contains(.dock) }.map { ($0.id, nil) }
        entries += WidgetStripWindow.appEntries(env["FREEDESK_WIDGET_STRIP_APPS"])
        let strip = WidgetStripWindow(host: widgetHost, library: widgetLibrary, entries: entries)
        strip.orderFrontRegardless()
        widgetStrip = strip
    }

    /// The first start of a new install (this start created config.json)
    /// opens Settings on the widget gallery with the welcome note. Not in
    /// demo mode, which writes its own configuration.
    private func openGalleryOnNewInstall() {
        MainActor.assumeIsolated {
            guard appConfig.isNewInstall, !DemoMode.isOn else { return }
            guard ProcessInfo.processInfo.environment["FREEDESK_OPEN_SETTINGS"] == nil else { return }
            // The "+ widget" picker above the Dock opens once, with a
            // welcome line. Without a Dock (FREEDESK_DOCK=off, or
            // dock.addWidgetTile off) the Settings gallery opens instead.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    (self.widgetHost.builtIn(AddWidgetWidget.id) as? AddWidgetWidget)?.showsWelcome = true
                    if self.widgetHost.openPanel(widgetId: AddWidgetWidget.id) {
                        self.log("new install: opened the widget picker above the Dock")
                    } else {
                        self.log("new install: no + widget tile; opening the widget gallery in Settings")
                        self.settings.showGallery(welcome: true)
                    }
                }
            }
        }
    }

    /// Fits the new-install defaults to this Mac, once, before the user
    /// sees them:
    /// - the screenshots widget shows the folder where macOS saves
    ///   screenshots now (Desktop when it was never changed), and FreeDesk
    ///   does not change the macOS setting until the user turns it on in
    ///   Settings › Widgets › Screenshots;
    /// - without a display with a camera notch, the notch bar is off (it
    ///   would cover the middle of the menu bar).
    @MainActor private func adaptNewInstall() {
        let base = appConfig.active
        var c = base
        let capture = UserDefaults(suiteName: "com.apple.screencapture")
        let location = capture?.string(forKey: "location-screenshot") ?? capture?.string(forKey: "location")
        let home = NSHomeDirectory()
        var folder = (location?.isEmpty == false ? location! : home + "/Desktop")
        if folder.hasPrefix(home + "/") { folder = "~" + folder.dropFirst(home.count) }
        c.widgets.screenshots.folder = folder
        c.widgets.screenshots.changeMacOSSettings = false
        let hasNotch = NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
        if !hasNotch { c.notch.enabled = false }
        guard c != base else { return }
        appConfig.save(c, base: base)
        log("new install: screenshots folder \(folder) (macOS setting left as it is); notch \(hasNotch ? "on" : "off: no display has a notch")")
    }

    /// `FREEDESK_OPEN_WIDGET=<widget id>` opens the panel of that widget's
    /// first Dock tile 1.5 seconds after the start (once the Dock has laid
    /// out its tiles), as a click does; for screenshots.
    private func openWidgetFromEnvironment() {
        guard let id = ProcessInfo.processInfo.environment["FREEDESK_OPEN_WIDGET"], !id.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                if self?.widgetHost.openPanel(widgetId: id) != true {
                    self?.log("FREEDESK_OPEN_WIDGET: no tile of \(id) in the Dock")
                }
            }
        }
    }

    /// `FREEDESK_OPEN_SETTINGS=1` (or a tab name such as `dock`) opens Settings
    /// at start.
    private func openSettingsFromEnvironment() {
        guard let value = ProcessInfo.processInfo.environment["FREEDESK_OPEN_SETTINGS"], !value.isEmpty else { return }
        let tab = SettingsTab(argument: value)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.settings.show(tab: tab) }
        }
    }

    /// Opening FreeDesk again (Finder, Spotlight, `open -a FreeDesk`) while it
    /// runs opens Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { settings?.show() }
        return false
    }

    private func showNotchMenu(_ event: NSEvent) {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        let file = NSMenuItem(title: "Open config.json", action: #selector(openConfigFile), keyEquivalent: "")
        file.target = self
        menu.addItem(file)
        menu.addItem(.separator())
        MainActor.assumeIsolated {
            menu.addItem(DockRuntime.shared.turnOffMenuItem())
        }
        NSMenu.popUpContextMenu(menu, with: event, for: container)
    }

    @objc private func openSettings() { MainActor.assumeIsolated { settings.show() } }

    @objc private func openConfigFile() {
        MainActor.assumeIsolated { _ = NSWorkspace.shared.open(appConfig.configURL) }
    }

    private func defaultPages() -> [PageContent] {
        [ .meetings([]) ]
    }

    /// Turns calendar reading on or off for the whole app (the service asks
    /// for access the first time it is used) and updates the notch.
    private func updateCalendarUse() {
        let service = CalendarService.shared
        service.setInUse(calendarInUse)
        if calendarSubscription == nil {
            calendarSubscription = service.changes.sink { [weak self] in self?.refresh() }
        }
        refresh()
    }

    /// The notch bar and the meetings page from the service's stored
    /// events. Without the meetings page, or without access, the bar shows
    /// no meeting ("No calendar access" when access was refused).
    private func refresh() {
        let service = CalendarService.shared
        let access = service.access
        if notchShowsMeetings && access == .granted {
            lastCards = meetings.cards(now: service.now())
            barMessage = nil
        } else {
            lastCards = []
            barMessage = notchShowsMeetings && access == .denied ? "No calendar access" : nil
        }
        carousel.acknowledged = acknowledged
        rebuildPages()
        updateBar()
        if isExpanded { setExpanded(true, force: true) }
    }

    // MARK: bar

    /// Follows the dictation state of the controls (W8).
    private func startDictationState() {
        MainActor.assumeIsolated {
            dictationSubscription = ControlsCenter.shared.phase
                .removeDuplicates()
                .sink { [weak self] phase in self?.dictationChanged(phase) }
        }
    }

    private func dictationChanged(_ phase: DictationPhase) {
        dictation = phase
        if phase.isRecording {
            if recordingTimer == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateBar() }
                RunLoop.main.add(t, forMode: .common)
                recordingTimer = t
            }
        } else {
            recordingTimer?.invalidate()
            recordingTimer = nil
        }
        updateBar()
    }

    /// Shows the current bar state and resizes the collapsed bar to it.
    private func updateBar() {
        guard bandView != nil else { return }
        let state = NotchBarState.make(dictation: dictation, next: lastCards.first, showsMeetings: notchShowsMeetings,
                                       message: barMessage, now: Date())
        bandView.apply(state)
        if !isExpanded { applyCollapsedFrame() }
        updateFlash()
    }

    /// Compose the carousel pages in the order of `notch.pages` in the
    /// configuration; a page without data is left out. Preserves the current
    /// page index when still valid.
    private func rebuildPages() {
        var pages: [PageContent] = []
        for name in notchPages {
            switch name {
            case "meetings": pages.append(.meetings(lastCards))
            default:
                // A widget page: shown once its file exists (a missing file
                // leaves the page out; an unusable file shows its error).
                let state = MainActor.assumeIsolated { widgetLibrary.states[name] }
                guard let state, state != .missing else { break }
                pages.append(.widget(notchBinder(name)))
            }
        }
        // The panel needs at least one page. Only selected pages are shown:
        // when none of them has data, one page says so.
        if pages.isEmpty {
            pages = [.simple(kicker: "notch", title: "No data for the selected pages",
                             meta: notchPages.joined(separator: ", "))]
        }
        let keep = min(carousel.index, pages.count - 1)
        carousel.pages = pages
        carousel.index = max(0, keep)
        resizeToCurrentPage()   // a page can change height between refreshes
    }

    /// The binder of a widget notch page, created once per widget id.
    private func notchBinder(_ id: String) -> WidgetPanelBinder {
        // A page that comes back (its file was removed and written again)
        // shows the current document, not the one it had before.
        if let b = notchBinders[id] {
            MainActor.assumeIsolated { b.refresh() }
            return b
        }
        return MainActor.assumeIsolated {
            let b = WidgetPanelBinder(widgetId: id, surface: .notch, library: widgetLibrary)
            b.onViewReplaced = { [weak self] in self?.carousel.installContent(); self?.resizeToCurrentPage() }
            b.onOpenedURL = { [weak self] in self?.setExpanded(false) }
            b.onFreeTextEditing = { [weak self] editing in self?.freeTextEditing(editing) }
            b.onScrollActivity = { [weak self] active in self?.scrollActivityChanged(active) }
            b.onContentHeightChanged = { [weak self] in self?.resizeToCurrentPage() }
            b.surfaceFrame = { [weak self] in self?.panel.frame ?? .zero }
            notchBinders[id] = b
            return b
        }
    }

    /// While the free-text editor is open the panel must not collapse; when
    /// it closes, a pointer already outside collapses the panel.
    private func freeTextEditing(_ editing: Bool) {
        feedbackEditorOpen = editing
        if editing { closeWork?.cancel() }
        else if !container.isMouseInside { scheduleCollapse() }
    }

    /// Leaves reason mode on every widget page without recording anything.
    private func endReasonMode() {
        MainActor.assumeIsolated { for b in notchBinders.values { b.endReasonMode() } }
    }

    /// Hold the pointer-exit collapse while a scroll gesture or its momentum is
    /// running, and re-arm it once the gesture settles.
    private func scrollActivityChanged(_ active: Bool) {
        scrollActive = active
        if active {
            closeWork?.cancel()
        } else if collapsePending {
            collapsePending = false
            scheduleCollapse()
        }
    }

    // MARK: ≤5-minute flash

    /// A click on a red card: only a red meeting can be acknowledged, so a
    /// click while it is amber does not stop the flash at 5 minutes.
    private func acknowledge(_ id: String) {
        guard let card = lastCards.first(where: { $0.id == id }) else { return }
        MainActor.assumeIsolated { MeetingAcknowledgementCenter.shared.acknowledge(card) }
    }

    /// An acknowledgement from any surface (here, a Dock calendar tile, the
    /// calendar panel) stops the notch's flash.
    private func followAcknowledgements() {
        MainActor.assumeIsolated {
            acknowledgementSubscription = MeetingAcknowledgementCenter.shared.changed.sink { [weak self] in
                guard let self, self.carousel != nil else { return }
                self.carousel.acknowledged = self.acknowledged
                self.updateFlash()
            }
        }
    }

    /// The bar and the red cards flash (the mock's brightness step, 1-second
    /// period) while a red meeting is not acknowledged. The timer runs only
    /// while a flash is on the screen (`NotchFlash.needsTimer`): the bar's
    /// meeting flashes, or the panel shows the meetings page with a flashing
    /// card. It changes only the flashing parts.
    private func updateFlash() {
        guard bandView != nil, carousel != nil else { return }
        let needed = notchEnabled && NotchFlash.needsTimer(bar: bandView.state, cards: lastCards, acknowledged: acknowledged,
                                           expanded: isExpanded, meetingsPageShown: carousel.showsMeetings)
        if needed {
            if flashTimer == nil {
                let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.flashStep() }
                RunLoop.main.add(t, forMode: .common)
                flashTimer = t
            }
        } else {
            flashTimer?.invalidate()
            flashTimer = nil
            flashBright = false
        }
        applyFlashStep()
    }

    private func flashStep() {
        flashBright.toggle()
        applyFlashStep()
    }

    private func applyFlashStep() {
        bandView.flashBright = flashBright && bandView.state.flashes(acknowledged)
        carousel.flashBright = flashBright && isExpanded && carousel.showsMeetings
    }

    // MARK: text-hugging collapsed size

    private func flankWidths() -> (left: CGFloat, right: CGFloat) {
        CollapsedBandView.flankWidths(bandView.state)
    }

    private func applyCollapsedFrame() {
        let (l, r) = flankWidths()
        let (frame, gapMinX) = geo.collapsedFrame(leftFlank: l, rightFlank: r, barExtra: barExtra)
        bandView.gapMinX = gapMinX
        // The recording time changes every second with the same width: skip
        // the window update when the frame is the same.
        if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
        bandView.frame = NSRect(x: 0, y: 0, width: frame.width, height: bandHeight)
        carousel.frame = NSRect(x: 0, y: 0, width: frame.width, height: 0)
    }

    // MARK: expand / collapse (animated)

    private func hoverChanged(_ hovering: Bool) {
        if hovering {
            closeWork?.cancel()
            collapsePending = false
            let w = DispatchWorkItem { [weak self] in self?.setExpanded(true) }
            openWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: w)
        } else {
            openWork?.cancel()
            // Reaching for the free-text editor means leaving the panel; that
            // must not close the thing being typed into.
            if feedbackEditorOpen { return }
            // Mid-scroll the pointer can drift out; defer rather than collapse
            // under the reader's hand.
            if scrollActive { collapsePending = true; return }
            scheduleCollapse()
        }
    }

    private func scheduleCollapse() {
        guard !feedbackEditorOpen else { return }
        let w = DispatchWorkItem { [weak self] in self?.setExpanded(false) }
        closeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: w)
    }

    /// Each page states its own height; the panel is sized to whichever one is
    /// showing rather than to the tallest.
    private func pageHeight(_ page: PageContent) -> CGFloat {
        switch page {
        case .meetings(let cards): return CarouselPanelView.panelHeight(cards: cards, width: pageWidth)
        case .widget(let b): return CarouselPanelView.widgetPageHeight(b, width: pageWidth)
        case .simple: return CarouselPanelView.panelHeight(meetingCards: 1)
        }
    }

    private func currentPanelHeight() -> CGFloat {
        guard carousel.pages.indices.contains(carousel.index) else {
            return CarouselPanelView.panelHeight(cards: lastCards, width: pageWidth)
        }
        return pageHeight(carousel.pages[carousel.index])
    }

    /// The panel width of the page shown now.
    private func currentPanelWidth() -> CGFloat {
        pageWidth
    }

    /// Grow or shrink the open panel to the page the user just navigated to.
    private func resizeToCurrentPage() {
        guard isExpanded else { return }
        let (frame, gapMinX) = geo.expandedFrame(width: currentPanelWidth(),
                                                 panelHeight: currentPanelHeight(), barExtra: barExtra)
        guard frame != panel.frame else { return }
        bandView.gapMinX = gapMinX
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            self?.layoutBandAndCarousel(in: frame)
            // A shorter page can leave the pointer outside the panel without
            // a mouseExited; the panel would then stay open.
            self?.container.syncHoverWithPointer()
        })
    }

    private func layoutBandAndCarousel(in frame: NSRect) {
        let w = frame.width
        if isExpanded {
            bandView.frame = NSRect(x: 0, y: frame.height - bandHeight, width: w, height: bandHeight)
            carousel.frame = NSRect(x: 0, y: 0, width: w, height: frame.height - bandHeight)
        } else {
            bandView.frame = NSRect(x: 0, y: 0, width: w, height: bandHeight)
            carousel.frame = NSRect(x: 0, y: 0, width: w, height: 0)
            carousel.isHidden = true
        }
    }

    /// Shows or removes the notch bar for `notch.enabled`. Off: the panel
    /// is collapsed and taken off the screen, so nothing of it shows and it
    /// takes no hover or click; the flash timer stops. On: the bar is
    /// ordered in again at its collapsed size.
    private func applyNotchEnabled() {
        guard panel != nil else { return }
        if notchEnabled {
            openWork?.cancel()
            applyCollapsedFrame()
            panel.orderFrontRegardless()
            // Put the window into the space above the menu bar again, as
            // at start (after it was ordered in).
            space.windows = []
            space.windows = [panel]
            log("notch: on")
        } else {
            openWork?.cancel()
            closeWork?.cancel()
            if isExpanded { setExpanded(false) }
            panel.orderOut(nil)
            flashTimer?.invalidate()
            flashTimer = nil
            log("notch: off (notch.enabled is false)")
        }
    }

    private func setExpanded(_ expanded: Bool, force: Bool = false) {
        if expanded && !notchEnabled { return }
        guard expanded != isExpanded || force else { return }
        if !expanded {
            endReasonMode()
            // Expanded list cards last only while the notch is open.
            MainActor.assumeIsolated { for b in notchBinders.values { b.view.panelClosed() } }
        }
        isExpanded = expanded
        bandView.cornerRadius = expanded ? 0 : 11

        let frame: NSRect
        if expanded {
            carousel.isHidden = false
            let (f, gapMinX) = geo.expandedFrame(width: currentPanelWidth(),
                                                 panelHeight: currentPanelHeight(), barExtra: barExtra)
            bandView.gapMinX = gapMinX
            frame = f
        } else {
            let (l, r) = flankWidths()
            let (f, gapMinX) = geo.collapsedFrame(leftFlank: l, rightFlank: r, barExtra: barExtra)
            bandView.gapMinX = gapMinX
            frame = f
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in self?.layoutBandAndCarousel(in: frame) })
        updateFlash()
    }

    private func log(_ s: String) {
        FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
