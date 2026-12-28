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
    private let directory = FreeDeskPaths.standard.aiUsageDirectory
    private var readings: [AIUsageProvider: AIUsageReading] = [:]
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

    fileprivate func reading(for provider: AIUsageProvider) -> AIUsageReading {
        readings[provider] ?? .unavailable
    }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        refresh()
        guard inUse, !mock else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refresh() {
        let now = Date()
        var next: [AIUsageProvider: AIUsageReading] = [:]
        if inUse {
            for provider in AIUsageProvider.allCases {
                if mock {
                    next[provider] = .available(remaining: provider == .claude ? 26 : 72,
                                                resetsAt: now.addingTimeInterval(86400))
                } else {
                    let url = directory.appendingPathComponent(provider.fileName)
                    next[provider] = loadReading(url, at: now)
                }
            }
        }
        guard readings != next else { return }
        readings = next
        changed.send()
    }

    private func loadReading(_ url: URL, at now: Date) -> AIUsageReading {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unavailable }
        defer { try? handle.close() }
        let limit = 16_384
        guard let data = try? handle.read(upToCount: limit), data.count < limit,
              let snapshot = try? JSONDecoder().decode(AIUsageSnapshot.self, from: data) else { return .unavailable }
        return snapshot.reading(at: now)
    }
}

@MainActor
private final class AIUsageTileFace: TileFace {
    private unowned let widget: AIUsageWidget
    init(widget: AIUsageWidget) { self.widget = widget }

    var tileWidth: CGFloat { AIUsageWidget.tileWidth }
    var toolTip: String? {
        let summaries = AIUsageProvider.allCases.map { provider in
            "\(provider.name): \(widget.reading(for: provider).summary)"
        }
        return (["Weekly usage remaining"] + summaries).joined(separator: "\n")
    }

    func drawTile(in bounds: NSRect, hovering: Bool, open: Bool) {
        let shell = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        Theme.surface.setFill()
        shell.fill()
        (hovering || open ? Theme.amber : Theme.border).setStroke()
        shell.stroke()

        for (index, provider) in AIUsageProvider.allCases.enumerated() {
            let center = NSPoint(x: bounds.minX + bounds.width * (index == 0 ? 0.26 : 0.74),
                                 y: bounds.midY + 6)
            drawGauge(widget.reading(for: provider), provider: provider, at: center)
            drawCentered(provider.name, font: Theme.mono(8), color: Theme.muted,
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
    let title = "Weekly AI usage"
    let headerRight: String? = nil
    let fixedSize: NSSize? = NSSize(width: 340, height: 174)
    let drawsOwnHeader = false
    let autoDismissAfter: TimeInterval? = 5
    var onViewReplaced: (() -> Void)?
    var onOpenedURL: (() -> Void)?
    var onFreeTextEditing: ((Bool) -> Void)?
    var surfaceFrame: () -> NSRect = { .zero }

    init(widget: AIUsageWidget) { view = AIUsagePanelView(widget: widget) }
    func refresh() { view.needsDisplay = true }
    func endReasonMode() {}
}

@MainActor
private final class AIUsagePanelView: NSView, WidgetPanelContent {
    private unowned let widget: AIUsageWidget
    private var subscription: AnyCancellable?

    init(widget: AIUsageWidget) {
        self.widget = widget
        super.init(frame: .zero)
        subscription = widget.changed.sink { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    nonisolated func preferredHeight(width: CGFloat) -> CGFloat { 126 }

    override func draw(_ dirtyRect: NSRect) {
        for (index, provider) in AIUsageProvider.allCases.enumerated() {
            let top = bounds.maxY - CGFloat(index) * 62
            let reading = widget.reading(for: provider)
            draw(provider.name, at: NSPoint(x: 4, y: top - 20), size: 13, color: Theme.ink)
            draw(reading.summary, at: NSPoint(x: 154, y: top - 20), size: 12, color: reading.color(for: provider))

            let detail: String
            switch reading {
            case .available(_, let reset):
                detail = reset.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" }
                    ?? "Reset time unavailable"
            case .stale(let lastRemaining, let age, let reset):
                let ageText = WidgetFreshness.ageText(age)
                draw(ageText == "now" ? "Last sample just now" : "Last sample \(ageText) ago",
                     at: NSPoint(x: 4, y: top - 54), size: 11, color: Theme.muted)
                if let reset {
                    let label = lastRemaining == nil ? "Reset was" : "Resets"
                    detail = "\(label) \(reset.formatted(date: .abbreviated, time: .shortened))"
                } else {
                    detail = "Reset time unavailable"
                }
            case .unavailable: detail = "Waiting for a weekly quota reading"
            }
            draw(detail, at: NSPoint(x: 4, y: top - 39), size: 11, color: Theme.muted)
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
        case .normal: return provider == .claude ? Theme.claude : Theme.ink
        case nil: return Theme.muted
        }
    }
}
