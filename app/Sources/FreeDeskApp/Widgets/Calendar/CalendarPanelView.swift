import AppKit
import Combine
import FreeDeskCore

/// What the panel's parts read to draw: the events of the view's range, the
/// calendars' colors, the time and the navigation.
@MainActor
struct CalendarPanelModel {
    var now: Date
    var days: CalendarDays
    var nav: CalendarNavigation
    var selection: CalendarSelection
    var legend: [CalendarLegendEntry]
    var appearance: CalendarAppearance
    var colors: [String: NSColor]
    var rules: MeetingUrgencyRules
    var flashBright: Bool
    /// The shared acknowledgements: an acknowledged meeting stays red but
    /// does not flash.
    var acknowledged = MeetingAcknowledgements()

    func color(_ calendar: String) -> NSColor { colors[calendar] ?? CalendarStyle.color(appearance.color(calendar)) }
    /// The shown name of a calendar title.
    func name(_ calendar: String) -> String { appearance.name(calendar) }
    func state(_ e: CalendarEvent) -> EventTimeState { EventTimeState.of(e, now: now, rules: rules) }
    /// The bright flash step applies to `e` now.
    func brightStep(_ e: CalendarEvent) -> Bool { flashBright && acknowledged.flashes(e, now: now, rules: rules) }
}

/// The calendar panel of the approved mock (640 × 580 points): header with
/// ‹ Today › and Day / Week / Month, the legend, the time grid or month
/// grid, the picked day's meeting list, and the details box.
@MainActor
final class CalendarPanelView: NSView, WidgetPanelContent {
    private unowned let widget: CalendarWidget
    private var nav: CalendarNavigation
    private var model: CalendarPanelModel
    var onOpenedURL: (() -> Void)?

    private let header = CalendarHeaderView()
    private let legend = CalendarLegendView()
    private let dayHeader = CalendarDayHeaderView()
    private let gridScroll = CalendarScrollView()
    private let grid = CalendarTimeGridView()
    private let month = CalendarMonthView()
    private let agendaTitle = CalendarAgendaTitleView()
    private let agendaScroll = CalendarScrollView()
    private let agenda = CalendarAgendaView()
    private let details = CalendarDetailsView()
    private let message = CalendarMessageView()
    private var subscriptions = Set<AnyCancellable>()
    /// The time grid scrolls to the current time once per opening and after
    /// each move to another day or week.
    private var scrollPending = true

    static let headerHeight: CGFloat = 36
    static let agendaHeight: CGFloat = 150

    init(widget: CalendarWidget) {
        self.widget = widget
        let service = widget.service
        let now = service.now()
        nav = CalendarNavigation(now: now, days: service.days, mode: widget.lastMode)
        model = CalendarPanelModel(now: now, days: service.days, nav: nav, selection: CalendarSelection(events: []),
                                   legend: [], appearance: CalendarAppearance(), colors: [:], rules: service.rules, flashBright: false)
        super.init(frame: NSRect(origin: .zero, size: CalendarWidget.panelSize))
        wantsLayer = true

        gridScroll.documentView = grid
        agendaScroll.documentView = agenda
        for v in [header, legend, dayHeader, gridScroll, month, agendaTitle, agendaScroll, message, details] as [NSView] {
            addSubview(v)
        }
        details.isHidden = true

        header.onStep = { [weak self] n in self?.navigate { $0.step(n, now: $1.now, days: $1.days) } }
        header.onToday = { [weak self] in self?.navigate { $0.goToday(now: $1.now, days: $1.days) } }
        header.onMode = { [weak self] m in
            self?.widget.lastMode = m
            self?.navigate { nav, _ in nav.setMode(m) }
        }
        legend.onToggle = { [weak self] entry in self?.toggle(entry) }
        dayHeader.onPick = { [weak self] d in self?.pick(d) }
        month.onPick = { [weak self] d in self?.pick(d) }
        dayHeader.onOpen = { [weak self] e in self?.showDetails(e) }
        grid.onOpen = { [weak self] e in self?.showDetails(e) }
        agenda.onOpen = { [weak self] e in self?.showDetails(e) }
        details.onClose = { [weak self] in self?.details.isHidden = true }
        details.onOpenURL = { [weak self] url in
            if NSWorkspace.shared.open(url) { self?.onOpenedURL?() }
        }
        message.onOpenSettings = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
        }

        widget.dataChanged.sink { [weak self] in MainActor.assumeIsolated { self?.reload() } }.store(in: &subscriptions)
        widget.flashChanged.sink { [weak self] in MainActor.assumeIsolated { self?.flash() } }.store(in: &subscriptions)
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func preferredHeight(width: CGFloat) -> CGFloat { CalendarWidget.panelSize.height }

    /// Esc closes the details box first.
    func handleCancel() -> Bool {
        guard !details.isHidden else { return false }
        details.isHidden = true
        return true
    }

    func surroundingClicked() { details.isHidden = true }

    // MARK: State

    private func navigate(_ change: (inout CalendarNavigation, CalendarPanelModel) -> Void) {
        let before = nav
        change(&nav, model)
        if nav.mode != before.mode || nav.anchor != before.anchor { scrollPending = true }
        details.isHidden = true
        reload()
    }

    private func pick(_ day: Date) {
        nav.pick(day, days: model.days)
        reload()
    }

    private func toggle(_ entry: CalendarLegendEntry) {
        widget.hidden = entry.toggled(widget.hidden)
        reload()
    }

    /// A click on a meeting shows its details; on a flashing meeting it
    /// also acknowledges it on every surface.
    private func showDetails(_ e: CalendarEvent) {
        widget.acknowledgements.acknowledge(e)
        details.show(e, model: model)
        details.isHidden = false
        needsLayout = true
    }

    /// Reads the events of the view's range again and redraws every part.
    func reload() {
        let service = widget.service
        let days = service.days
        let now = service.now()
        let range = nav.range(days: days)
        let start = min(range.start, nav.picked)
        let end = max(range.end, days.endOfDay(nav.picked))
        let events = service.events(from: start, to: end)
        let hidden = widget.hidden

        let look = service.appearance()
        let known = service.knownCalendarTitles()
        var present = Set(events.map(\.calendar))
        // Calendars hidden in the configuration are not in the legend
        // (`known` leaves them out; a title also hidden in the legend before
        // is left out here).
        present.formUnion(hidden.subtracting(service.hidden))
        present.formUnion(look.namedTitles.filter { known.contains($0) })
        let legendList = look.legend(present: Array(present))
        var colors: [String: NSColor] = [:]
        for title in present { colors[title] = CalendarStyle.color(look.color(title)) }

        model = CalendarPanelModel(now: now, days: days, nav: nav, selection: CalendarSelection(events: events, hidden: hidden),
                                   legend: legendList, appearance: look, colors: colors, rules: service.rules,
                                   flashBright: widget.flashBright, acknowledged: widget.acknowledgements.state)

        header.show(nav: nav, title: nav.title(days: days))
        legend.show(legendList, hidden: hidden)
        let access = service.access
        message.isHidden = access == .granted
        if access != .granted { message.show(access) }
        let timeGrid = nav.mode != .month && access == .granted
        dayHeader.isHidden = !timeGrid
        gridScroll.isHidden = !timeGrid
        month.isHidden = nav.mode != .month || access != .granted
        agendaTitle.show(day: nav.picked, count: model.selection.on(nav.picked, days: days).count, days: days)
        agenda.show(model)
        if timeGrid {
            dayHeader.show(model)
            grid.show(model)
        } else {
            month.show(model)
        }
        if !details.isHidden, let e = details.event {
            // Keep the box only on a meeting that still exists and whose
            // calendar is not hidden.
            let visible = model.selection.events.filter { !hidden.contains($0.calendar) }
            if let fresh = visible.first(where: { $0.id == e.id }) { details.show(fresh, model: model) }
            else { details.isHidden = true }
        }
        needsLayout = true
        needsDisplay = true
    }

    private func flash() {
        model.flashBright = widget.flashBright
        model.acknowledged = widget.acknowledgements.state
        grid.flash(model)
        agenda.flash(model)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        header.frame = NSRect(x: 0, y: 0, width: w, height: Self.headerHeight)
        let legendH = legend.preferredHeight(width: w)
        legend.frame = NSRect(x: 0, y: Self.headerHeight, width: w, height: legendH)
        let gridTop = Self.headerHeight + legendH
        let gridBottom = h - Self.agendaHeight - 1          // 1-point line above the list
        month.frame = NSRect(x: 0, y: gridTop, width: w, height: gridBottom - gridTop)
        message.frame = month.frame
        let headH = dayHeader.preferredHeight
        dayHeader.frame = NSRect(x: 0, y: gridTop, width: w, height: headH)
        gridScroll.frame = NSRect(x: 0, y: gridTop + headH, width: w, height: max(0, gridBottom - gridTop - headH))
        let docH = CGFloat(24 * TimeGridLayout.hourHeight)
        grid.frame = NSRect(x: 0, y: 0, width: gridScroll.contentSize.width, height: docH)
        if scrollPending && !gridScroll.isHidden {
            scrollPending = false
            let y = min(CGFloat(TimeGridLayout.initialScroll(now: model.now, days: model.days)),
                        max(0, docH - gridScroll.contentSize.height))
            gridScroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            gridScroll.reflectScrolledClipView(gridScroll.contentView)
        }
        agendaTitle.frame = NSRect(x: 0, y: h - Self.agendaHeight, width: w, height: CalendarAgendaTitleView.height)
        agendaScroll.frame = NSRect(x: 0, y: agendaTitle.frame.maxY, width: w, height: h - agendaTitle.frame.maxY)
        agenda.frame = NSRect(x: 0, y: 0, width: agendaScroll.contentSize.width,
                              height: max(agendaScroll.contentSize.height, agenda.contentHeight(width: agendaScroll.contentSize.width)))
        let dh = min(details.contentHeight, 500)
        details.frame = NSRect(x: w - 8 - CalendarDetailsView.width, y: 40, width: CalendarDetailsView.width, height: dh)
    }

    override func draw(_ dirtyRect: NSRect) {
        CalendarDraw.fill(bounds, CalendarStyle.bg)
        let w = bounds.width
        CalendarDraw.hLine(y: Self.headerHeight - 1, x0: 0, x1: w, CalendarStyle.line2)
        CalendarDraw.hLine(y: Self.headerHeight + legend.preferredHeight(width: w) - 1, x0: 0, x1: w, CalendarStyle.line)
        CalendarDraw.hLine(y: bounds.height - Self.agendaHeight - 1, x0: 0, x1: w, CalendarStyle.line2)
    }
}

/// A scroll view without background and with overlay scrollers.
final class CalendarScrollView: NSScrollView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = false
        scrollerStyle = .overlay
        autohidesScrollers = true
        contentView.drawsBackground = false
        verticalScrollElasticity = .allowed
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

/// The header row: `┌── CALENDAR`, ‹ Today ›, the range, and Day / Week /
/// Month at the right.
@MainActor
final class CalendarHeaderView: CalendarCanvas {
    var onStep: ((Int) -> Void)?
    var onToday: (() -> Void)?
    var onMode: ((CalendarViewMode) -> Void)?
    private var nav: CalendarNavigation?
    private var title = ""

    static let buttonFont = CalendarStyle.mono(10)

    func show(nav: CalendarNavigation, title: String) {
        self.nav = nav
        self.title = title
        needsDisplay = true
    }

    /// The mock's button: 1-point border, 5-point corners, amber when
    /// selected or under the pointer.
    static func drawButton(_ text: String, at x: CGFloat, midY: CGFloat, selected: Bool, hover: Bool) -> NSRect {
        let w = ceil(CalendarDraw.width(text, buttonFont)) + 12
        let r = NSRect(x: x, y: midY - 9, width: w, height: 18)
        let fill = selected ? CalendarStyle.button.mixed(with: CalendarStyle.amber, 0x14 / 255) : CalendarStyle.button
        CalendarDraw.fill(r, fill, radius: 5)
        CalendarDraw.stroke(r, selected || hover ? CalendarStyle.amber : CalendarStyle.line2, radius: 5)
        let tw = CalendarDraw.width(text, buttonFont)
        CalendarDraw.text(text, at: NSPoint(x: r.midX - tw / 2, y: r.minY + 2.5), font: buttonFont,
                          color: selected ? CalendarStyle.amber : CalendarStyle.ink)
        return r
    }

    override func draw(_ dirtyRect: NSRect) {
        regions.removeAll()
        guard let nav else { return }
        let midY = bounds.midY
        let tagFont = CalendarStyle.mono(12, .semibold)
        var x: CGFloat = 10
        x += CalendarDraw.text("┌── CALENDAR", at: NSPoint(x: x, y: midY - 8), font: tagFont, color: CalendarStyle.amber, kern: 1.2)
        x += 5
        for (label, key, action) in [("‹", "prev", { [weak self] in self?.onStep?(-1) }),
                                     ("Today", "today", { [weak self] in self?.onToday?() }),
                                     ("›", "next", { [weak self] in self?.onStep?(1) })] as [(String, String, () -> Void)] {
            let r = Self.drawButton(label, at: x, midY: midY, selected: false, hover: hoverKey == key)
            regions.append(Region(rect: r, key: key, action: action))
            x = r.maxX + 5
        }
        // Day / Week / Month from the right edge.
        let modes = CalendarViewMode.allCases
        let widths = modes.map { ceil(CalendarDraw.width($0.label, Self.buttonFont)) + 12 }
        var right = bounds.width - 10 - widths.reduce(0, +) - CGFloat(modes.count - 1) * 5
        let rangeFont = CalendarStyle.mono(12)
        CalendarDraw.text(title, at: NSPoint(x: x + 6, y: midY - 8), font: rangeFont, color: CalendarStyle.ink,
                          maxWidth: max(20, right - x - 16))
        for m in modes {
            let r = Self.drawButton(m.label, at: right, midY: midY, selected: nav.mode == m, hover: hoverKey == m.rawValue)
            regions.append(Region(rect: r, key: m.rawValue, action: { [weak self] in self?.onMode?(m) }))
            right = r.maxX + 5
        }
    }
}

/// The legend: one entry per calendar with its color; a click hides or
/// shows the calendar's meetings.
@MainActor
final class CalendarLegendView: CalendarCanvas {
    var onToggle: ((CalendarLegendEntry) -> Void)?
    private var items: [CalendarLegendEntry] = []
    private var hiddenCalendars: Set<String> = []

    static let font = CalendarStyle.mono(10.5)
    static let hint = "click a calendar to hide or show it"
    static let lineHeight: CGFloat = 17
    static let gap: CGFloat = 8
    static let padX: CGFloat = 10

    func show(_ items: [CalendarLegendEntry], hidden: Set<String>) {
        self.items = items
        self.hiddenCalendars = hidden
        needsDisplay = true
    }

    /// Entries wrap onto more lines, so every calendar keeps its toggle; a
    /// name wider than a line is shortened.
    private func lines(width: CGFloat) -> [[Int]] {
        let widths = items.map { Double(13 + CalendarDraw.width($0.name, Self.font)) }
        return FlowLayout.lines(widths: widths, available: Double(width - Self.padX * 2), gap: Double(Self.gap))
    }

    func preferredHeight(width: CGFloat) -> CGFloat {
        CGFloat(max(1, lines(width: width).count)) * Self.lineHeight + 4
    }

    override func draw(_ dirtyRect: NSRect) {
        regions.removeAll()
        let available = bounds.width - Self.padX * 2
        let rows = lines(width: bounds.width)
        var y: CGFloat = 2 + (Self.lineHeight - 14) / 2
        var lastEnd = Self.padX
        for row in rows {
            var x = Self.padX
            for i in row {
                let item = items[i]
                let nameW = min(CalendarDraw.width(item.name, Self.font), available - 13)
                let w = 13 + nameW
                let off = item.isHidden(hiddenCalendars)
                let alpha: CGFloat = off ? 0.35 : 1
                CalendarDraw.fill(NSRect(x: x, y: y + 3, width: 8, height: 8), CalendarStyle.color(item.color).withAlphaComponent(alpha), radius: 2)
                let ink = hoverKey == item.name ? CalendarStyle.amber : CalendarStyle.muted
                CalendarDraw.text(item.name, at: NSPoint(x: x + 13, y: y), font: Self.font, color: ink.withAlphaComponent(alpha),
                                  maxWidth: nameW + 1)
                let r = NSRect(x: x, y: y, width: w, height: 14)
                regions.append(Region(rect: r.insetBy(dx: -2, dy: -2), key: item.name, action: { [weak self] in self?.onToggle?(item) }))
                x += w + Self.gap
            }
            lastEnd = x
            y += Self.lineHeight
        }
        // The hint goes at the right of the last line when it fits there.
        let hintW = CalendarDraw.width(Self.hint, Self.font)
        if lastEnd + hintW <= bounds.width - Self.padX {
            CalendarDraw.text(Self.hint, at: NSPoint(x: bounds.width - Self.padX - hintW, y: y - Self.lineHeight),
                              font: Self.font, color: CalendarStyle.muted)
        }
    }
}

/// Shown in place of the grid without Calendars access.
@MainActor
final class CalendarMessageView: CalendarCanvas {
    var onOpenSettings: (() -> Void)?
    private var access: CalendarService.Access = .granted

    func show(_ access: CalendarService.Access) {
        self.access = access
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        regions.removeAll()
        let (title, detail): (String, String)
        switch access {
        case .denied:
            title = "FreeDesk has no access to Calendars"
            detail = "Allow FreeDesk in System Settings › Privacy & Security › Calendars."
        case .asking:
            title = "Waiting for Calendars access"
            detail = "macOS asks whether FreeDesk may read your calendars."
        case .notUsed, .granted:
            title = "Calendar is off"
            detail = "Turn on the calendar widget or the notch's meetings page in Settings."
        }
        CalendarDraw.text(title, at: NSPoint(x: 14, y: 16), font: CalendarStyle.mono(12, .semibold), color: CalendarStyle.ink)
        CalendarDraw.text(detail, at: NSPoint(x: 14, y: 36), font: CalendarStyle.mono(11), color: CalendarStyle.muted)
        if access == .denied {
            let r = CalendarHeaderView.drawButton("Open System Settings", at: 14, midY: 70, selected: false, hover: hoverKey == "open")
            regions.append(Region(rect: r, key: "open", action: { [weak self] in self?.onOpenSettings?() }))
        }
    }
}
