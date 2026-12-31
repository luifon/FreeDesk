import Foundation
import FreeDeskCore

/// Synthetic widget documents for `FREEDESK_MOCK=1` and `FREEDESK_DEMO=1`: the
/// notch news, weather and finance pages and the Dock lists "Tasks", "Needs
/// me" and "Agents", without reading any file. A list button acts as the
/// producer would answer (`answer(_:removing:)`).
///
/// SYNTHETIC ONLY. This repo is public. Never put real names, holdings,
/// figures, interests or ranking reasons here; the secret scanner cannot find
/// plain personal text.
enum MockWidgets {
    static let widgets = [
        CustomWidget(id: "news", file: "news.widget.json", surfaces: [.notch]),
        CustomWidget(id: "weather", file: "weather.widget.json", surfaces: [.notch]),
        CustomWidget(id: "finance", file: "finance.widget.json", surfaces: [.notch]),
        CustomWidget(id: "tasks", file: "tasks.widget.json", surfaces: [.dock], dismissUntilChanged: true),
        CustomWidget(id: "needs-me", file: "needs-me.widget.json", surfaces: [.dock], tagColors: needsMeTagColors),
        CustomWidget(id: "agents", file: "agents.widget.json", surfaces: [.dock], dismissUntilChanged: true),
    ]

    /// The invented categories of "What needs me": the ones its tasks have,
    /// then others without a task.
    private static let categories = [
        "Admin", "Garden", "Health", "Home", "Travel", "Book Club", "Bicycle Repair", "Choir", "Cooking Class", "Photography",
        "Neighbourhood Party", "Language Course", "Model Trains", "Allotment", "Birdwatching", "Chess", "Pottery", "Sailing",
        "Family Archive", "Board Games", "Running", "Volunteering", "Woodwork", "Astronomy", "Music Festival",
    ]

    /// The categories of the list; `FREEDESK_MOCK_TAGS` sets how many.
    static let needsMeTags: [String] = {
        let wanted = ProcessInfo.processInfo.environment["FREEDESK_MOCK_TAGS"].flatMap { Int($0) } ?? 5
        return categories.prefix(max(5, wanted)).sorted()
    }()

    /// The demo's colors, then colors for the other categories, a white, a
    /// black and a dark blue included.
    private static let needsMeTagColors: [TagColor] = {
        let more = ["#ffb454", "#f2f2f2", "#000000", "#1a2a6c", "#ff7a59", "#d4e157", "#2ec4b6"]
        let known = Set(DemoMode.needsMeTagColors.map(\.tag))
        return DemoMode.needsMeTagColors + categories.filter { !known.contains($0) }.enumerated().map {
            TagColor(tag: $0.element, color: more[$0.offset % more.count])
        }
    }()

    static func documents(now: Date = Date()) -> [WidgetDocument] {
        [news(now), weather(now), finance(now), tasks(now), needsMe(now), agents(now)]
    }

    /// The document after the producer handled a button of item `itemId`:
    /// the item is removed and the counts in the tile and the header follow.
    /// `nil` when the document is not a list or has no such item.
    static func answer(_ document: WidgetDocument, removing itemId: String) -> WidgetDocument? {
        guard case .list(var panel) = document.panel, panel.allItems.contains(where: { $0.id == itemId }) else { return nil }
        for i in panel.groups.indices { panel.groups[i].items.removeAll { $0.id == itemId } }
        panel.groups.removeAll { $0.items.isEmpty }
        var next = document
        let summary = countText(document.id, panel.allItems)
        panel.header = summary.text
        next.panel = .list(panel)
        switch document.tile {
        case .text(let label, _, _)?:
            next.tile = .text(label: label, value: summary.text, level: summary.level)
        case .item?:
            // The next listed item becomes the most pressing one.
            let first = panel.allItems.first
            next.tile = .item(label: "Needs me · \(panel.allItems.count)", title: first?.title ?? "Nothing open",
                              detail: first?.meta, level: first?.badge?.level)
        default:
            break
        }
        return next
    }

    /// The count line of a synthetic list ("2 open · 1 urgent", "1 waiting").
    private static func countText(_ id: String, _ items: [ListPanel.Item]) -> (text: String, level: WidgetLevel?) {
        let urgent = items.filter { $0.badge?.level == .bad }.count
        if id == "agents" {
            let waiting = items.filter { $0.badge?.text == "waiting" }.count
            return (waiting > 0 ? "\(waiting) waiting" : "\(items.count) working", waiting > 0 ? .warn : nil)
        }
        if items.isEmpty { return ("Nothing open", nil) }
        return (urgent > 0 ? "\(items.count) open · \(urgent) urgent" : "\(items.count) open", urgent > 0 ? .warn : nil)
    }

    static let reasons: [RankedListPanel.Reason] = [
        .init(key: "dup", label: "dup"), .init(key: "old", label: "old"),
        .init(key: "knew-it", label: "knew it"), .init(key: "off-topic", label: "off-topic"),
        .init(key: "weak-piece", label: "weak piece"), .init(key: "other", label: "other…", freeText: true),
    ]

    /// Varied sources and ages, one title long enough to wrap, some items
    /// voted (one with a reason, one with free text) and some opened.
    static func news(_ now: Date) -> WidgetDocument {
        func at(_ hoursAgo: Double) -> Date { now.addingTimeInterval(-hoursAgo * 3600) }
        func u(_ s: String) -> URL? { URL(string: s) }
        typealias I = RankedListPanel.Item
        let items: [I] = [
            I(id: "n1", title: "Swift 6.2 ships typed throws for the standard library", source: "Swift Forums",
              openURL: u("https://forums.swift.org/"), publishedAt: at(2.1), why: "matches a language you follow", vote: 1),
            I(id: "n2", title: "Apple opens the notch area to third-party widgets in the next macOS point release, with a new entitlement",
              source: "Ars Technica", openURL: u("https://arstechnica.com/"), publishedAt: at(4.6), why: "directly relevant to this project"),
            I(id: "n3", title: "Postgres 18 beta lands asynchronous I/O", source: "LWN", openURL: u("https://lwn.net/"),
              publishedAt: at(7.0), why: "a database you use", opened: true),
            I(id: "n4", title: "Rust 1.90 stabilises async closures", source: "Hacker News", openURL: u("https://news.ycombinator.com/"),
              publishedAt: at(9.5), why: "a language you follow", vote: -1, voteReason: "dup"),
            I(id: "n5", title: "A field guide to debugging CoreGraphics window levels", source: "Hacker News",
              openURL: u("https://news.ycombinator.com/"), publishedAt: at(13.0), why: "same private API this widget uses", vote: -1),
            I(id: "n6", title: "Central bank holds rates, signals one cut before year end", source: "Reuters",
              openURL: u("https://www.reuters.com/"), publishedAt: at(18.0), why: "macro news you track", vote: -1,
              voteReason: "other", voteNote: "not what I wanted"),
            I(id: "n7", title: "Wayland finally gets colour management", source: "Phoronix", openURL: u("https://www.phoronix.com/"),
              publishedAt: at(23.0), why: "a topic you follow", opened: true),
            I(id: "n8", title: "GitHub Actions adds native ARM runners for open-source repos", source: "GitHub",
              openURL: u("https://github.blog/"), publishedAt: at(30.0), why: "relevant to CI"),
            I(id: "n9", title: "The Verge reviews the new mini PCs for home servers", source: "The Verge",
              openURL: u("https://www.theverge.com/"), publishedAt: at(38.0), why: "hardware you follow"),
            I(id: "n10", title: "SQLite adds a JSONB storage format", source: "Hacker News", openURL: u("https://news.ycombinator.com/"),
              publishedAt: at(46.0), why: "a database you use"),
            I(id: "n11", title: "Study finds sleep regularity beats duration for cardiovascular risk", source: "Nature",
              openURL: u("https://www.nature.com/"), publishedAt: at(55.0), why: "a health topic"),
            I(id: "n12", title: "Vercel drops per-seat pricing for hobby projects", source: "TechCrunch",
              openURL: u("https://techcrunch.com/"), publishedAt: at(69.0), why: "a platform you use"),
            I(id: "n13", title: "A minimal terminal multiplexer in 900 lines of C", source: "Hacker News",
              openURL: u("https://news.ycombinator.com/"), publishedAt: at(80.0), why: "weekend-read shape"),
        ]
        let brief = "Quiet morning overall. The one thing worth your time is Apple's widget entitlement, "
            + "which would replace the private-API trick this widget relies on. nothing else stood out."
        return WidgetDocument(id: "news", title: "News", asOf: now.addingTimeInterval(-1800), staleAfter: 2 * 86400,
                              tile: .icon(glyph: "newspaper", label: "13 new", level: nil),
                              panel: .rankedList(RankedListPanel(brief: brief, caption: "RANKED", reasons: reasons, items: items)))
    }

    static func weather(_ now: Date) -> WidgetDocument {
        WidgetDocument(id: "weather", title: "Weather", asOf: now, staleAfter: 3600,
                       tile: .text(label: "São Paulo", value: "25° Overcast", level: nil),
                       panel: .forecast(ForecastPanel(header: "São Paulo", current: .init(temperature: 24.6, feelsLike: 25.9, condition: .cloudy, label: "Overcast"),
                                                      high: 29.6, low: 17.8, hourly: [
                                                          .init(label: "15h", temperature: 26, condition: .mostlyClear),
                                                          .init(label: "17h", temperature: 24, condition: .partlyCloudy),
                                                          .init(label: "19h", temperature: 21, condition: .cloudy),
                                                          .init(label: "21h", temperature: 19, condition: .rain),
                                                          .init(label: "23h", temperature: 18, condition: .cloudy),
                                                      ])))
    }

    static func finance(_ now: Date) -> WidgetDocument {
        WidgetDocument(id: "finance", title: "Net worth", asOf: now, staleAfter: 2 * 86400,
                       tile: .text(label: "Net worth", value: "+0.26%", level: .ok),
                       panel: .summary(SummaryPanel(number: NumberStyle(currency: "BRL", locale: "pt_BR", fractionDigits: 0),
                                                    value: 1_234_567, delta: .init(abs: 3210, pct: 0.26),
                                                    lines: [.init(label: "Liquid", value: 456_789)],
                                                    series: [1_180_000, 1_192_000, 1_188_000, 1_205_000, 1_210_000, 1_202_000,
                                                             1_221_000, 1_218_000, 1_229_000, 1_224_000, 1_231_000, 1_240_000,
                                                             1_236_000, 1_247_000, 1_231_000, 1_234_567],
                                                    movers: [.init(name: "PETR4", deltaAbs: 1200, deltaPct: 1.8),
                                                             .init(name: "BTC", deltaAbs: -800, deltaPct: -0.9),
                                                             .init(name: "IVVB11", deltaAbs: 600, deltaPct: 0.4)])))
    }

    static func tasks(_ now: Date) -> WidgetDocument {
        WidgetDocument(id: "tasks", title: "Tasks", asOf: now, staleAfter: 300,
                       tile: .text(label: "Tasks", value: "3 open · 1 urgent", level: .warn),
                       panel: .list(ListPanel(header: "3 open · 1 urgent", empty: "Nothing open", groups: [
                           .init(title: "Thu 4 Dec", items: [
                               .init(id: "42", version: "1", changedAt: now, title: "Send the example report", meta: "writing",
                                     badge: .init(text: "urgent", level: .bad), openURL: URL(string: "https://example.com/42"),
                                     actions: [.init(id: "tasks.done", label: "Done"), .init(id: "outbox", label: "Snooze")]),
                               .init(id: "43", version: "7", changedAt: now, title: "Review the example pull request",
                                     meta: "acme/widget#12", actions: [.init(id: "dismiss", label: "Clear")]),
                           ]),
                           .init(title: "No date", items: [.init(id: "44", title: "Read the example article", meta: "reading")]),
                       ], note: "Synthetic example data.")))
    }

    /// "What needs me": tasks grouped by urgency as cards, each with a tag
    /// and most with a description, the tag filter, a "When" button with an
    /// inline editor for the do-on day and the deadline, a Deferred group,
    /// and the most pressing task on the tile.
    static func needsMe(_ now: Date) -> WidgetDocument {
        typealias I = ListPanel.Item
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        func day(_ offset: Int) -> String {
            ItemEditDay.string(from: cal.date(byAdding: .day, value: offset, to: now) ?? now, calendar: cal)
        }
        func short(_ offset: Int) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_GB")
            f.calendar = cal
            f.timeZone = cal.timeZone
            f.dateFormat = "d MMM"
            return f.string(from: cal.date(byAdding: .day, value: offset, to: now) ?? now)
        }
        func buttons(do planned: Int?, due: Int?) -> [WidgetItemAction] {
            [WidgetItemAction(id: "needs-me.done", label: "Done"),
             WidgetItemAction(id: "needs-me.when", label: "When", edit: ItemEditor(fields: [
                 .init(key: "planned", label: "Do on", value: planned.map(day)),
                 .init(key: "due", label: "Deadline", value: due.map(day)),
             ]))]
        }
        func at(_ minutesAgo: Double) -> Date { now.addingTimeInterval(-minutesAgo * 60) }
        func schedule(do planned: Int? = nil, due: Int? = nil, urgent: Bool = false, state: ItemSchedule.State = .open,
                      until: Int? = nil) -> ItemSchedule {
            ItemSchedule(day: [planned, due].compactMap { $0 }.min().map(day), due: due.map(day), urgent: urgent, state: state,
                         deferredUntil: until.map { .day(day($0)) })
        }
        // In the order of the tile; the panel's groups come from Settings.
        let items: [I] = [
            I(id: "nm1", version: "1", changedAt: at(20), title: "Renew the example.com domain",
              meta: "due \(short(-2)) · overdue 2 d", badge: .init(text: "overdue", level: .bad),
              actions: buttons(do: nil, due: -2), tag: "Admin",
              body: "The registrar sends the invoice to the shared mailbox.\nPay it with the example card and keep the receipt.",
              schedule: schedule(due: -2)),
            I(id: "nm2", version: "1", changedAt: at(45), title: "Book the dentist appointment",
              meta: "due \(short(0))", badge: .init(text: "urgent", level: .warn), actions: buttons(do: nil, due: 0), tag: "Health",
              body: "Ask for a morning slot next week; the clinic opens at 08:00.", schedule: schedule(due: 0, urgent: true)),
            I(id: "nm3", version: "1", changedAt: at(90), title: "Water the plants on the balcony",
              meta: "do \(short(0))", actions: buttons(do: 0, due: nil), tag: "Home", schedule: schedule(do: 0)),
            I(id: "nm8", version: "1", changedAt: at(95), title: "Return the library books",
              meta: "due \(short(1))", actions: buttons(do: nil, due: 1), tag: "Home", schedule: schedule(due: 1)),
            I(id: "nm4", version: "1", changedAt: at(600),
              title: "Check in for the train to the coast and choose the seats for the return trip on Sunday evening",
              meta: "do \(short(2)) · due \(short(4))", actions: buttons(do: 2, due: 4), tag: "Travel",
              body: "The booking code is in the example travel app. Window seats if there are any.", schedule: schedule(do: 2, due: 4)),
            I(id: "nm5", version: "1", changedAt: at(1500), title: "Fix the dripping kitchen tap",
              meta: "do \(short(5))", actions: buttons(do: 5, due: nil), tag: "Home", schedule: schedule(do: 5)),
            I(id: "nm9", version: "1", changedAt: at(1600), title: "Buy a birthday present",
              meta: "do \(short(10))", actions: buttons(do: 10, due: nil), tag: "Home", schedule: schedule(do: 10)),
            I(id: "nm10", version: "1", changedAt: at(1700), title: "Compare the insurance offers",
              meta: "due \(short(21))", actions: buttons(do: nil, due: 21), tag: "Admin", schedule: schedule(due: 21)),
            I(id: "nm11", version: "1", changedAt: at(1800), title: "Book the yearly health check",
              meta: "do \(short(60))", actions: buttons(do: 60, due: nil), tag: "Health", schedule: schedule(do: 60)),
            I(id: "nm12", version: "1", changedAt: at(1900), title: "Renew the passport",
              meta: "due \(short(150))", actions: buttons(do: nil, due: 150), tag: "Travel", schedule: schedule(due: 150)),
            I(id: "nm6", version: "1", changedAt: at(3000), title: "Sort the old tax receipts",
              actions: buttons(do: nil, due: nil), tag: "Admin", schedule: schedule()),
            I(id: "nm13", version: "1", changedAt: at(3500), title: "Hang the new shelves",
              meta: "do \(short(3)) · waiting", actions: buttons(do: 3, due: nil), tag: "Home", schedule: schedule(do: 3, state: .waiting)),
            I(id: "nm7", version: "1", changedAt: at(4000), title: "Plan the summer holiday",
              meta: "deferred until \(short(10))", actions: buttons(do: nil, due: nil), tag: "Travel", schedule: schedule(until: 10)),
        ]
        return WidgetDocument(id: "needs-me", title: "What Needs Me", asOf: now, staleAfter: 2 * 86400,
                              tile: .item(label: "Needs me · 11", title: "Renew the example.com domain",
                                          detail: "overdue 2 d", level: .bad),
                              panel: .list(ListPanel(header: "11 open · 1 urgent · 1 overdue · 1 waiting · 1 deferred", empty: "Nothing open",
                                                     groups: [.init(items: items)], note: "Synthetic example data.", tagFilter: true,
                                                     style: .cards, groupsBySchedule: true, allTags: needsMeTags)))
    }

    /// "Agents": coding sessions that wait for an answer or still work.
    static func agents(_ now: Date) -> WidgetDocument {
        typealias I = ListPanel.Item
        let clear = WidgetItemAction(id: "agents.clear", label: "Clear", dismiss: true)
        func at(_ minutesAgo: Double) -> Date { now.addingTimeInterval(-minutesAgo * 60) }
        let items: [I] = [
            I(id: "ag1", version: "1", changedAt: at(2), title: "example-app · add the export button",
              meta: "asks a question", badge: .init(text: "waiting", level: .warn), actions: [clear]),
            I(id: "ag2", version: "1", changedAt: at(6), title: "docs-site · fix the broken links",
              meta: "finished", badge: .init(text: "waiting", level: .warn), actions: [clear]),
            I(id: "ag3", version: "1", changedAt: at(1), title: "api-server · write the migration tests",
              meta: "running for 12 min", badge: .init(text: "working", level: .ok), actions: [clear]),
        ]
        return WidgetDocument(id: "agents", title: "Agents", asOf: now, staleAfter: 2 * 86400,
                              tile: .text(label: "Agents", value: "2 waiting", level: .warn),
                              panel: .list(ListPanel(header: "2 waiting", empty: "No agent sessions",
                                                     groups: [.init(items: items)], note: "Synthetic example data.")))
    }
}
