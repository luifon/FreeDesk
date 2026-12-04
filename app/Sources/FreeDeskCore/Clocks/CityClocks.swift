import Foundation

/// The time in one configured city, relative to the operator's own time
/// zone, at one moment. `CityClocks.reading` makes it; the clocks widget
/// (W12) shows it on its tile and in its panel.
public struct ClockReading: Equatable, Sendable {
    /// The city name from the configuration.
    public let city: String
    /// The tile label: the configured short label, or the first three
    /// letters of the city, in capitals.
    public let tileLabel: String
    public let timeZoneId: String
    /// `HH:mm` (24-hour) in the city, or `nil` when the time zone id is not
    /// known to macOS.
    public let time: String?
    /// The city's UTC offset minus the local UTC offset, in seconds.
    public let offsetSeconds: Int
    /// The calendar day in the city minus the local calendar day: -1 when
    /// the city is still on yesterday, +1 when it is already on tomorrow.
    public let dayDifference: Int
    /// The city observes daylight saving time at this moment.
    public let isDaylightSaving: Bool
    /// The next moment when `offsetSeconds` changes because one of the two
    /// zones changes its daylight saving time, if there is one in the next
    /// 400 days.
    public let nextOffsetChange: OffsetChange?
}

/// A future change of the offset between a city and the local time zone.
public struct OffsetChange: Equatable, Sendable {
    /// The moment of the change (the daylight saving transition).
    public let date: Date
    /// The offset in seconds from that moment.
    public let offsetSeconds: Int
}

/// The calculations of the clocks widget: city time, offset from local
/// time, day difference and daylight saving changes. The functions take
/// the moment and the local time zone as arguments, so tests can give any
/// date (for example the days around a daylight saving change).
public enum CityClocks {
    /// The panel shows an offset change this many seconds before it happens.
    public static let changeNoticeSeconds: TimeInterval = 14 * 86_400
    /// How far ahead `nextOffsetChange` looks.
    static let changeSearchSeconds: TimeInterval = 400 * 86_400

    public static func reading(_ clock: CityClock, local: TimeZone, now: Date) -> ClockReading {
        let label = tileLabel(clock)
        guard let zone = TimeZone(identifier: clock.timeZone) else {
            return ClockReading(city: clock.city, tileLabel: label, timeZoneId: clock.timeZone, time: nil,
                                offsetSeconds: 0, dayDifference: 0, isDaylightSaving: false, nextOffsetChange: nil)
        }
        return ClockReading(city: clock.city, tileLabel: label, timeZoneId: clock.timeZone,
                            time: timeText(now, in: zone),
                            offsetSeconds: offset(zone, from: local, at: now),
                            dayDifference: dayDifference(zone, from: local, at: now),
                            isDaylightSaving: zone.isDaylightSavingTime(for: now),
                            nextOffsetChange: nextOffsetChange(zone, from: local, after: now))
    }

    /// The tile label of `clock`: its short label, or the first three
    /// letters of the city, in capitals.
    public static func tileLabel(_ clock: CityClock) -> String {
        let short = clock.short.trimmingCharacters(in: .whitespaces)
        let base = short.isEmpty ? String(clock.city.trimmingCharacters(in: .whitespaces).prefix(3)) : short
        return base.uppercased()
    }

    /// `zone`'s UTC offset minus `local`'s, at `date`, in seconds.
    public static func offset(_ zone: TimeZone, from local: TimeZone, at date: Date) -> Int {
        zone.secondsFromGMT(for: date) - local.secondsFromGMT(for: date)
    }

    /// The calendar day in `zone` minus the calendar day in `local`, at
    /// `date`. Usually -1, 0 or +1; two zones more than 24 hours apart (for
    /// example UTC+14 and UTC-11) can give ±2.
    public static func dayDifference(_ zone: TimeZone, from local: TimeZone, at date: Date) -> Int {
        dayNumber(date, in: zone) - dayNumber(date, in: local)
    }

    /// The next daylight saving transition of `zone` or `local` after
    /// `date` at which the offset between the two zones changes. A
    /// transition in both zones at the same moment that keeps the offset
    /// (two zones with the same rules) is skipped. Changes of a zone's
    /// standard offset that are not daylight saving transitions are not
    /// found: macOS gives only daylight saving transitions.
    public static func nextOffsetChange(_ zone: TimeZone, from local: TimeZone, after date: Date) -> OffsetChange? {
        let current = offset(zone, from: local, at: date)
        let limit = date.addingTimeInterval(changeSearchSeconds)
        var t = date
        for _ in 0..<16 {
            let candidates = [zone.nextDaylightSavingTimeTransition(after: t),
                              local.nextDaylightSavingTimeTransition(after: t)].compactMap { $0 }
            guard let next = candidates.min(), next <= limit else { return nil }
            let after = offset(zone, from: local, at: next)
            if after != current { return OffsetChange(date: next, offsetSeconds: after) }
            t = next
        }
        return nil
    }

    /// `HH:mm` (24-hour) of `date` in `zone`.
    public static func timeText(_ date: Date, in zone: TimeZone) -> String {
        let c = calendar(zone).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// An offset in seconds as text: `same time`, `+1 h`, `−4 h`,
    /// `+8 h 30 min`, `−30 min`. The minus sign is U+2212, as in Settings.
    public static func offsetText(_ seconds: Int) -> String {
        if seconds == 0 { return "same time" }
        let sign = seconds > 0 ? "+" : "\u{2212}"
        let total = abs(seconds) / 60
        let (h, m) = (total / 60, total % 60)
        switch (h, m) {
        case (_, 0): return "\(sign)\(h) h"
        case (0, _): return "\(sign)\(m) min"
        default: return "\(sign)\(h) h \(m) min"
        }
    }

    /// A UTC offset as text: `UTC`, `UTC−3`, `UTC+12`, `UTC+5:30`. The
    /// minus sign is U+2212.
    public static func utcOffsetText(_ seconds: Int) -> String {
        if seconds == 0 { return "UTC" }
        let sign = seconds > 0 ? "+" : "\u{2212}"
        let total = abs(seconds) / 60
        let (h, m) = (total / 60, total % 60)
        return m == 0 ? "UTC\(sign)\(h)" : String(format: "UTC%@%d:%02d", sign, h, m)
    }

    /// The words for a day difference: `yesterday`, `tomorrow`, `+2 days`.
    public static func dayText(_ difference: Int) -> String? {
        switch difference {
        case 0: return nil
        case 1: return "tomorrow"
        case -1: return "yesterday"
        default: return difference > 0 ? "+\(difference) days" : "\u{2212}\(-difference) days"
        }
    }

    /// The first moment of the next minute after `date` (the moment the
    /// shown times change).
    public static func nextMinute(after date: Date) -> Date {
        let s = date.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (s / 60).rounded(.down) * 60 + 60)
    }

    /// The city part of a time zone id, for the local row's title:
    /// `America/Sao_Paulo` gives `Sao Paulo`,
    /// `America/Argentina/Buenos_Aires` gives `Buenos Aires`.
    public static func placeName(_ zoneId: String) -> String {
        let last = zoneId.split(separator: "/").last.map(String.init) ?? zoneId
        return last.replacingOccurrences(of: "_", with: " ")
    }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    /// A day count that grows by one each calendar day in `zone`.
    private static func dayNumber(_ date: Date, in zone: TimeZone) -> Int {
        let c = calendar(zone).dateComponents([.year, .month, .day], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let midnight = utc.date(from: DateComponents(year: c.year, month: c.month, day: c.day)) ?? date
        return Int((midnight.timeIntervalSince1970 / 86_400).rounded(.down))
    }
}

/// What the clocks widget shows at one moment: the tile's two clocks, the
/// panel rows (local time first, then every city), and the tile's tooltip.
public struct ClocksDisplay: Equatable, Sendable {
    public struct TileClock: Equatable, Sendable {
        public let label: String
        public let time: String
    }

    public struct Row: Equatable, Sendable {
        public let title: String
        /// The offset from local time, the day difference and a coming
        /// offset change, separated by ` · `.
        public let detail: String
        public let time: String
        /// The row is the local time (the first row).
        public let isLocal: Bool
        /// The time zone id is not known to macOS.
        public let isInvalid: Bool
    }

    /// The tile shows this many cities.
    public static let tileCount = 2

    public let tile: [TileClock]
    public let rows: [Row]
    public let toolTip: String

    public static func make(_ clocks: [CityClock], local: TimeZone, now: Date) -> ClocksDisplay {
        let readings = clocks.map { CityClocks.reading($0, local: local, now: now) }
        let tile = readings.prefix(tileCount).map { TileClock(label: $0.tileLabel, time: $0.time ?? "--:--") }

        var rows = [Row(title: "Here (\(CityClocks.placeName(local.identifier)))", detail: "your time",
                        time: CityClocks.timeText(now, in: local), isLocal: true, isInvalid: false)]
        for r in readings {
            guard let time = r.time else {
                rows.append(Row(title: r.city, detail: "unknown time zone \"\(r.timeZoneId)\"", time: "--:--",
                                isLocal: false, isInvalid: true))
                continue
            }
            var parts = [CityClocks.offsetText(r.offsetSeconds)]
            if let day = CityClocks.dayText(r.dayDifference) { parts.append(day) }
            if let change = r.nextOffsetChange, change.date.timeIntervalSince(now) <= CityClocks.changeNoticeSeconds {
                parts.append("\(CityClocks.offsetText(change.offsetSeconds)) from \(changeDateText(change.date, local: local))")
            }
            rows.append(Row(title: r.city, detail: parts.joined(separator: " · "), time: time,
                            isLocal: false, isInvalid: false))
        }

        let tip = rows.dropFirst().map { "\($0.title) \($0.time), \($0.detail)" }
        return ClocksDisplay(tile: tile, rows: rows,
                             toolTip: tip.isEmpty ? "No cities. Add them in Settings › Widgets." : tip.joined(separator: "\n"))
    }

    /// `Sun 1 Nov 03:00 UTC−3`: the moment in the local time zone, with the
    /// local UTC offset that applies from that moment. The offset makes a
    /// wall time unambiguous when the local clock goes back at the same
    /// moment (02:00 happens twice; the offset tells which one).
    static func changeDateText(_ date: Date, local: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = local
        f.dateFormat = "EEE d MMM HH:mm"
        return "\(f.string(from: date)) \(CityClocks.utcOffsetText(local.secondsFromGMT(for: date)))"
    }
}
