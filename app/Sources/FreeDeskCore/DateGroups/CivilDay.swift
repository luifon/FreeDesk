import Foundation

/// A Gregorian day without a time zone. Counting days on it does not depend
/// on daylight saving (in some time zones a day starts at 01:00) or on the
/// calendar that the Mac shows.
struct CivilDay: Equatable {
    /// Noon UTC of the day.
    private let noon: Date

    private static let utc = gregorian(in: TimeZone(secondsFromGMT: 0)!)
    private static let daySeconds: TimeInterval = 86_400

    static func gregorian(in zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    private init(noon: Date) { self.noon = noon }

    /// `YYYY-MM-DD`; `nil` for a text that is not a day.
    init?(_ day: String) {
        guard let d = ItemEditDay.date(day, calendar: Self.utc) else { return nil }
        noon = d
    }

    /// The day that contains `date` in `zone`.
    static func of(_ date: Date, in zone: TimeZone) -> CivilDay {
        CivilDay(ItemEditDay.string(from: date, calendar: gregorian(in: zone))) ?? CivilDay(noon: date)
    }

    func days(to other: CivilDay) -> Int { Int((other.noon.timeIntervalSince(noon) / Self.daySeconds).rounded()) }

    func adding(days: Int) -> CivilDay { CivilDay(noon: noon.addingTimeInterval(Double(days) * Self.daySeconds)) }

    /// The same day of the month `months` later, or the last day of a
    /// shorter month.
    func adding(months: Int) -> CivilDay {
        CivilDay(noon: Self.utc.date(byAdding: .month, value: months, to: noon) ?? adding(days: months * 30).noon)
    }

    var components: (year: Int, month: Int, day: Int) {
        let c = Self.utc.dateComponents([.year, .month, .day], from: noon)
        return (c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }
}
