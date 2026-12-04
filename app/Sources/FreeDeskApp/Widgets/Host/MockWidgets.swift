import Foundation
import FreeDeskCore

/// Synthetic widget documents for `FREEDESK_MOCK=1`: the notch news, weather
/// and finance pages and one Dock list, without reading any file.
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
    ]

    static func documents(now: Date = Date()) -> [WidgetDocument] {
        [news(now), weather(now), finance(now), tasks(now)]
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
}
