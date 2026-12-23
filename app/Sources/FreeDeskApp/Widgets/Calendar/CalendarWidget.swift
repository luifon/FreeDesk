import AppKit
import Combine
import FreeDeskCore

/// The calendar widget (W1): a 150-point Dock tile with the next meeting and
/// a 640 × 580 panel with the Day, Week and Month views and the picked day's
/// meeting list, as in the approved mock.
@MainActor
final class CalendarWidget: BuiltInWidgetProvider, TileClickAware {
    let id = BuiltInWidget.calendar.rawValue
    /// The tile width: 139 points for the text and the padding, plus the
    /// calendar icon before the label (`TileLabelIcon`).
    static let tileWidth: CGFloat = ceil(139 + (TileLabelIcon.forWidget(BuiltInWidget.calendar.rawValue)?.advance ?? 0))
    static let panelSize = NSSize(width: 640, height: 580)

    let service = CalendarService.shared
    private let tileSubject = PassthroughSubject<Void, Never>()
    /// Publishes when the panel must read the events again (new data, a new
    /// minute, an access change).
    let dataChanged = PassthroughSubject<Void, Never>()
    /// Publishes on each flash step while a meeting is red.
    let flashChanged = PassthroughSubject<Void, Never>()

    private(set) var tile: CalendarTileModel
    private(set) var tileColor: HexColor = .fallback
    /// The bright step of the flash (the mock's `brightness(1.45)`, 1 second
    /// period).
    private(set) var flashBright = false
    private var flashTimer: Timer?
    private var subscription: AnyCancellable?
    private var acknowledgementSubscription: AnyCancellable?
    /// The shared acknowledgements (notch, every Dock tile, the panel).
    let acknowledgements = MeetingAcknowledgementCenter.shared

    /// The view chosen last (Day, Week or Month); the panel opens on it.
    var lastMode: CalendarViewMode = .week
    /// Calendars hidden through the legend; kept across restarts.
    var hidden: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: Self.hiddenKey) }
    }
    private static let hiddenKey = "calendar.hiddenCalendars"

    private lazy var face = CalendarTileFace(widget: self)
    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { tileSubject.eraseToAnyPublisher() }

    init() {
        tile = CalendarTileModel(event: nil, calendarName: "", timing: "Calendar", title: "", urgency: nil)
        subscription = service.changes.sink { [weak self] in
            MainActor.assumeIsolated { self?.recompute() }
        }
        // An acknowledgement on any surface stops this widget's flash on
        // every display and in the panel.
        acknowledgementSubscription = acknowledgements.changed.sink { [weak self] in
            MainActor.assumeIsolated { self?.recompute() }
        }
        recompute()
    }

    /// A click on the tile while it flashes acknowledges every flashing
    /// meeting (the host still opens the panel).
    func tileClicked() {
        acknowledgements.acknowledgeFlashing(nearEvents(now: service.now()))
    }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        // The app delegate applies `widgets.calendar` to the service
        // (`CalendarService.configure`), also without a calendar tile.
        if mock { service.useMockFromEnvironment() }
        recompute()
    }

    /// Opening the panel reads the access state again (a grant in System
    /// Settings shows at once).
    func makePanel() -> WidgetPanelSource {
        service.recheckAccess()
        return CalendarPanelSource(widget: self)
    }

    /// The events of the next two weeks (and the last day, for a meeting
    /// that is still running), for the tile and the flash: a slice of the
    /// service's shared window.
    private func nearEvents(now: Date) -> [CalendarEvent] {
        service.events(from: now.addingTimeInterval(-86400), to: now.addingTimeInterval(14 * 86400))
    }

    private func recompute() {
        let now = service.now()
        let events = nearEvents(now: now)
        let look = service.appearance()
        // After a long break the next meeting can lie beyond the window.
        // When every nearer meeting is hidden, the next shown one can lie
        // beyond the 14-day slice too (`CalendarService.nextMeeting`).
        let candidates = events + (service.nextMeeting(now: now).map { [$0] } ?? [])
        tile = CalendarTileModel.make(events: candidates, now: now, days: service.days, rules: service.rules, name: look.name)
        if let e = tile.event { tileColor = look.color(e.calendar) }
        // The tile and the panel flash while a red meeting is not
        // acknowledged; the red background stays after an acknowledgement.
        setFlashing(acknowledgements.state.anyFlashes(events, now: now, rules: service.rules))
        tileSubject.send()
        dataChanged.send()
    }

    private func setFlashing(_ on: Bool) {
        if on, flashTimer == nil {
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.flashBright.toggle()
                    self.tileSubject.send()
                    self.flashChanged.send()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            flashTimer = t
        } else if !on, let t = flashTimer {
            t.invalidate()
            flashTimer = nil
            flashBright = false
        }
    }
}

/// The Dock tile: the next meeting's calendar, start and countdown in the
/// calendar's color above its title, a 3-point line in the calendar's color
/// at the left, and the urgency background (amber at 15 minutes or less,
/// red with a flash at 5 minutes or less and while live).
@MainActor
final class CalendarTileFace: TileFace {
    private unowned let widget: CalendarWidget

    init(widget: CalendarWidget) { self.widget = widget }

    /// The approved width, wider (up to `WidgetTileView.itemMaxWidth`)
    /// when the meeting title needs it (`TileTextFit`).
    var tileWidth: CGFloat { valueFit(minWidth: max(CalendarWidget.tileWidth, labelWidth)).width }

    /// The width that shows the whole label "NAME · 13:00 · IN 12M", at
    /// most the largest tile width.
    private var labelWidth: CGFloat {
        let t = widget.tile
        guard widget.service.access == .granted, t.event != nil else { return 0 }
        let name = t.calendarName.uppercased(), rest = TileTextFit.separator + t.timing.uppercased()
        // On amber and red the name is inside its label (semibold, padded).
        let nameW = CalendarDraw.calendarNameWidth(name, font: Self.labelFont, labelled: t.urgency.map(CalendarNameLabel.shown) ?? false,
                                                 kern: 0.7)
        let icon = TileLabelIcon.forWidget(widget.id)?.advance ?? 0
        return min(WidgetTileView.itemMaxWidth, ceil(nameW + CalendarDraw.width(rest, Self.labelFont, kern: 0.7) + icon) + 16)
    }

    /// The value lines: the meeting title on one line, or wrapped onto two.
    private func valueFit(minWidth: CGFloat) -> TileTextFit.Layout {
        let title = widget.service.access == .granted ? widget.tile.title : ""
        return TileTextFit.layout(title: title, detail: nil, minWidth: minWidth, maxWidth: WidgetTileView.itemMaxWidth,
                                  padding: 16, measure: { PanelDrawing.width($0, Self.valueFont) })
    }

    var toolTip: String? {
        switch widget.service.access {
        case .denied: return "FreeDesk has no access to Calendars. Grant it in Settings › Permissions."
        case .asking: return "Waiting for Calendars access"
        default: break
        }
        guard let e = widget.tile.event else { return nil }
        let days = widget.service.days
        return "\(e.displayTitle)\n\(widget.tile.calendarName) · \(CalendarText.span(e, days.calendar, separator: "–"))"
    }

    private static let labelFont = Theme.mono(8.5)
    private static let valueFont = Theme.mono(11)

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let t = widget.tile
        let state: EventTimeState = t.urgency.map { $0 == .now ? .now : .soon } ?? .later
        let urgent = CalendarStyle.urgent(state)
        var fill = urgent?.fill ?? CalendarStyle.panel
        if state == .now && widget.flashBright { fill = CalendarStyle.flashed(fill) }

        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        fill.setFill(); shape.fill()

        let calColor = CalendarStyle.color(widget.tileColor)
        if t.event != nil {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            calColor.setFill()
            NSRect(x: bounds.minX, y: bounds.minY, width: 3, height: bounds.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        shape.lineWidth = open ? 2 : 1
        (open || hovering ? CalendarStyle.amber : (urgent?.fill ?? CalendarStyle.line)).setStroke()
        shape.stroke()

        var label: String, value: String, labelColor: NSColor, valueColor: NSColor
        switch widget.service.access {
        case .denied:
            (label, value, labelColor, valueColor) = ("CALENDAR", "needs Calendars", CalendarStyle.faint, Theme.warn)
        case .asking:
            (label, value, labelColor, valueColor) = ("CALENDAR", "asking for access", CalendarStyle.faint, CalendarStyle.faint)
        case .notUsed:
            (label, value, labelColor, valueColor) = ("CALENDAR", "off", CalendarStyle.faint, CalendarStyle.faint)
        case .granted:
            label = t.label.uppercased()
            value = t.title
            if let urgent {
                (labelColor, valueColor) = (urgent.secondary, urgent.ink)
            } else if t.event == nil {
                (labelColor, valueColor) = (CalendarStyle.faint, CalendarStyle.faint)
            } else {
                (labelColor, valueColor) = (calColor, CalendarStyle.ink)
            }
        }
        // 10 points of padding at the left (after the color line), 6 at the
        // right.
        // The calendar icon before the label (`TileLabelIcon`), in the
        // label's color.
        let lines = widget.service.access == .granted ? valueFit(minWidth: bounds.width).lines : [value]
        let extra = CGFloat(max(0, lines.count - 1)) * WidgetTileView.secondLineDistance
        let layout = TileTextLayout(in: bounds, x: bounds.minX + 10, below: extra, labelFont: Self.labelFont)
        let labelOrigin = layout.labelOrigin
        let labelX = TileLabelIcon.forWidget(widget.id)?
            .draw(x: labelOrigin.x, middle: layout.labelMiddle(Self.labelFont), color: labelColor) ?? labelOrigin.x
        let x = labelOrigin.x, w = bounds.width - 16
        let labelRoom = w - (labelX - x)
        var textX = labelX
        if widget.service.access == .granted, t.event != nil {
            // The start time and the countdown always stay; the calendar
            // name is left out when the whole line does not fit (the tool
            // tip has it). Nothing is cut with "…".
            let name = t.calendarName.uppercased(), rest = t.timing.uppercased()
            let measure: (String) -> CGFloat = { CalendarDraw.width($0, Self.labelFont, kern: 0.7) }
            if CalendarNameLabel.shown(state) {
                // Amber and red: the name inside the near-black label, in the
                // calendar's own color, then " · 13:00 · IN 12M".
                let shown = TileTextFit.labelName(
                    name: name, rest: rest, width: labelRoom,
                    nameWidth: { CalendarDraw.calendarNameWidth($0, font: Self.labelFont, labelled: true, kern: 0.7) },
                    measure: measure)
                label = shown == nil ? rest : TileTextFit.separator + rest
                if let shown {
                    textX += CalendarDraw.calendarName(shown, at: NSPoint(x: labelX, y: labelOrigin.y), font: Self.labelFont,
                                                       color: calColor, labelled: true, kern: 0.7)
                }
            } else {
                label = TileTextFit.label(name: name, rest: rest, width: labelRoom, measure: measure)
            }
        }
        let l = NSAttributedString(string: label,
                                   attributes: [.font: Self.labelFont, .foregroundColor: labelColor, .kern: 0.7])
        l.draw(at: NSPoint(x: textX, y: labelOrigin.y))
        for (i, line) in lines.enumerated() {
            PanelDrawing.text(line, NSPoint(x: layout.valueOrigin.x, y: layout.valueOrigin.y - CGFloat(i) * WidgetTileView.secondLineDistance),
                              Self.valueFont, valueColor)
        }
    }
}

/// The panel's content for one opening.
@MainActor
final class CalendarPanelSource: WidgetPanelSource {
    let widgetId: String
    let view: NSView & WidgetPanelContent
    var title: String { "Calendar" }
    var headerRight: String? { nil }
    var fixedSize: NSSize? { CalendarWidget.panelSize }
    var drawsOwnHeader: Bool { true }
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: CalendarWidget) {
        widgetId = widget.id
        let v = CalendarPanelView(widget: widget)
        view = v
        v.onOpenedURL = { [weak self] in self?.onOpenedURL?() }
    }

    func refresh() { (view as? CalendarPanelView)?.reload() }
    func endReasonMode() {}
}
