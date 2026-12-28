import AppKit
import Combine
import FreeDeskCore

@MainActor
final class AIUsageWidget: BuiltInWidgetProvider, UsageAwareWidget {
    let id = BuiltInWidget.aiUsage.rawValue
    static let tileWidth: CGFloat = 136

    private var inUse = false
    private var mock = false
    private var timer: Timer?
    private var subscription: AnyCancellable?
    fileprivate var state = OrcaUsageFeed.State()
    fileprivate var page = 0

    fileprivate var visible: ArraySlice<AIUsageProvider> {
        state.providers.dropFirst(page * 2).prefix(2)
    }

    fileprivate let changed = PassthroughSubject<Void, Never>()
    private lazy var face = AIUsageTileFace(widget: self)

    var tileFace: TileFace { face }
    var tileChanged: AnyPublisher<Void, Never> { changed.eraseToAnyPublisher() }

    func configure(_ config: FreeDeskConfig, mock: Bool) {
        guard self.mock != mock else { return }
        self.mock = mock
        updateTimer()
    }

    func setInUse(_ inUse: Bool) {
        guard self.inUse != inUse else { return }
        self.inUse = inUse
        updateTimer()
    }

    func makePanel() -> WidgetPanelSource { AIUsagePanelSource(widget: self) }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        subscription = nil
        page = 0
        guard inUse else { return }
        if mock {
            state = .init(providers: [("claude", 74.0), ("codex", 28.0)].map { id, used in
                AIUsageProvider(id: id, snapshot: .init(observedAt: Date().timeIntervalSince1970,
                    usedPercent: used, resetsAt: Date().timeIntervalSince1970 + 86400))
            })
            changed.send()
            return
        }
        let feed = OrcaUsageFeed.shared
        subscription = feed.state.sink { [weak self] next in
            guard let self else { return }
            if state.providers.map(\.id) != next.providers.map(\.id) { page = 0 }
            state = next
            changed.send()
        }
        feed.refresh()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let pages = max(1, (self.state.providers.count + 1) / 2)
                self.page = (self.page + 1) % pages
                OrcaUsageFeed.shared.refresh()
                self.changed.send()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

@MainActor
private final class AIUsageTileFace: TileFace {
    private unowned let widget: AIUsageWidget
    init(widget: AIUsageWidget) { self.widget = widget }

    var tileWidth: CGFloat { AIUsageWidget.tileWidth }
    var toolTip: String? {
        if widget.state.providers.isEmpty { return widget.state.message }
        let summaries = widget.state.providers.map { provider in
            "\(provider.name) · \(provider.period.rawValue) · \(provider.reading(at: Date()).summary)"
        }
        return (["AI usage remaining"] + summaries).joined(separator: "\n")
    }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shell = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        Theme.surface.setFill()
        shell.fill()
        (hovering || open ? Theme.amber : Theme.border).setStroke()
        shell.stroke()

        let visible = widget.visible
        if visible.isEmpty {
            drawCentered("AI usage", font: Theme.mono(11), color: Theme.ink,
                         at: NSPoint(x: bounds.midX, y: bounds.midY + 8))
            drawCentered(widget.state.message, font: Theme.mono(8), color: Theme.muted,
                         at: NSPoint(x: bounds.midX, y: bounds.midY - 9))
            return
        }
        for (index, provider) in visible.enumerated() {
            let slot = bounds.width / CGFloat(visible.count)
            let center = NSPoint(x: bounds.minX + slot * (CGFloat(index) + 0.5), y: bounds.midY + 6)
            drawGauge(provider.reading(at: Date()), provider: provider, at: center)
            let width = (provider.name as NSString).size(withAttributes: [.font: Theme.mono(8)]).width
            let size = 8 * min(1, (slot - 4) / max(1, width))
            drawCentered(provider.name, font: Theme.mono(size), color: Theme.muted,
                         at: NSPoint(x: center.x, y: bounds.minY + 6))
        }
    }

    private func drawGauge(_ reading: AIUsageReading, provider: AIUsageProvider, at center: NSPoint) {
        let radius: CGFloat = 15
        let circle = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                                width: radius * 2, height: radius * 2))
        circle.lineWidth = 2
        Theme.border2.setStroke()
        circle.stroke()

        let color = reading.color(for: provider)
        let critical = reading.warning == .critical
        if case .available(let remaining, _) = reading, remaining > 0 {
            color.setStroke()
            let lineWidth: CGFloat = critical ? 3 : 2
            if remaining == 100 {
                circle.stroke()
            } else {
                let arc = NSBezierPath()
                arc.lineWidth = lineWidth
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                              endAngle: 90 - CGFloat(remaining * 3.6), clockwise: true)
                arc.stroke()
            }
        }
        if case .stale = reading {
            if let last = reading.percentText {
                drawCentered(last, font: Theme.mono(9), color: color,
                             at: NSPoint(x: center.x, y: center.y + 4))
                drawCentered("OLD", font: Theme.monoFace(7, .bold), color: color,
                             at: NSPoint(x: center.x, y: center.y - 5))
            } else {
                drawCentered("OLD", font: Theme.monoFace(9, .bold), color: color, at: center)
            }
        } else {
            drawCentered(reading.percentText ?? "–", font: Theme.monoFace(10, critical ? .bold : .medium),
                         color: color, at: center)
        }
    }

    private func drawCentered(_ text: String, font: NSFont, color: NSColor, at center: NSPoint) {
        let value = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        value.draw(at: NSPoint(x: center.x - value.size().width / 2, y: center.y - value.size().height / 2))
    }
}

@MainActor
private final class AIUsagePanelSource: WidgetPanelSource {
    let widgetId = BuiltInWidget.aiUsage.rawValue
    let view: NSView & WidgetPanelContent
    let title = "AI usage remaining"
    let headerRight: String? = nil
    let fixedSize: NSSize?
    let drawsOwnHeader = false
    let autoDismissAfter: TimeInterval?
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: AIUsageWidget) {
        let count = widget.state.providers.count
        fixedSize = NSSize(width: 372, height: 50 + CGFloat(min(5, max(2, count))) * 62)
        autoDismissAfter = count > 2 ? nil : 5
        view = AIUsagePanelView(widget: widget)
    }
    func refresh() { view.needsDisplay = true }
    func endReasonMode() {}
}

@MainActor
private final class AIUsagePanelView: NSScrollView, WidgetPanelContent {
    private var subscription: AnyCancellable?

    init(widget: AIUsageWidget) {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        let rows = UsageRows(widget: widget)
        documentView = rows
        subscription = widget.changed.sink { [weak self] in self?.updateRows() }
        updateRows()
    }

    override func layout() {
        super.layout()
        updateRows()
    }

    private func updateRows() {
        guard let rows = documentView as? UsageRows else { return }
        let size = NSSize(width: contentSize.width, height: CGFloat(max(1, rows.widget.state.providers.count)) * 62)
        if rows.frame.size != size { rows.setFrameSize(size) }
        rows.needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    nonisolated func preferredHeight(width: CGFloat) -> CGFloat { 126 }
}

@MainActor
private final class UsageRows: NSView {
    let widget: AIUsageWidget
    override var isFlipped: Bool { true }

    init(widget: AIUsageWidget) {
        self.widget = widget
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        if widget.state.providers.isEmpty {
            draw(widget.state.message, at: NSPoint(x: 4, y: 6), size: 12, color: Theme.muted)
        }
        for (index, provider) in widget.state.providers.enumerated() {
            let top = CGFloat(index) * 62
            let reading = provider.reading(at: Date())
            let width = (provider.name as NSString).size(withAttributes: [.font: Theme.mono(13)]).width
            draw(provider.name, at: NSPoint(x: 4, y: top + 3), size: 13 * min(1, 145 / max(1, width)), color: Theme.ink)
            draw(reading.summary, at: NSPoint(x: 154, y: top + 3), size: 12, color: reading.color(for: provider))

            let detail: String
            switch reading {
            case .available(_, let reset):
                detail = reset.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" }
                    ?? "Reset time unavailable"
            case .stale(let lastRemaining, let age, let reset):
                let ageText = WidgetFreshness.ageText(age)
                draw(ageText == "now" ? "Last sample just now" : "Last sample \(ageText) ago",
                     at: NSPoint(x: 4, y: top + 40), size: 11, color: Theme.muted)
                if let reset {
                    let label = lastRemaining == nil ? "Reset was" : "Resets"
                    detail = "\(label) \(reset.formatted(date: .abbreviated, time: .shortened))"
                } else {
                    detail = "Reset time unavailable"
                }
            case .unavailable: detail = "Waiting for a quota reading"
            }
            draw(provider.period.rawValue.capitalized + " · " + detail, at: NSPoint(x: 4, y: top + 22), size: 11, color: Theme.muted)
        }
    }

    private func draw(_ text: String, at point: NSPoint, size: CGFloat, color: NSColor) {
        NSAttributedString(string: text, attributes: [.font: Theme.mono(size), .foregroundColor: color]).draw(at: point)
    }
}

private extension AIUsageReading {
    var summary: String {
        switch self {
        case .unavailable: "Unavailable"
        case .stale: percentText.map { "OLD · was \($0)" } ?? "OLD · Window reset"
        case .available: "\(percentText ?? "–") remaining"
        }
    }

    @MainActor
    func color(for provider: AIUsageProvider) -> NSColor {
        if case .stale = self { return Theme.warn }
        switch warning {
        case .critical: return NSColor(hex: 0xff627a)
        case .low: return Theme.warn
        case .normal: return provider.id == "claude" ? Theme.claude : Theme.ink
        case nil: return Theme.muted
        }
    }
}
