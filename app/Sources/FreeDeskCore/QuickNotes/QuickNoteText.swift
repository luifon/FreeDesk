import Foundation

/// Texts of the quick-note tile and panel.
public enum QuickNoteText {
    /// The time shown next to a note: `14:05` on the day of `now`,
    /// `Tue 14:05` in the 6 days before, `28 Nov 14:05` earlier in the same
    /// year, `28 Nov 2025` in an earlier year. A note dated after `now` (a
    /// clock that was set back) is shown with its date and time.
    public static func time(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if days == 0 {
            f.dateFormat = "HH:mm"
        } else if days > 0 && days < 7 {
            f.dateFormat = "EEE HH:mm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            f.dateFormat = "d MMM HH:mm"
        } else {
            f.dateFormat = "d MMM yyyy"
        }
        return f.string(from: date)
    }

    /// The tile label: `note` with an empty queue, else `3 queued`.
    public static func tileLabel(pending: Int) -> String {
        pending == 0 ? "note" : "\(pending) queued"
    }

    /// The panel header's right side.
    public static func headerCount(pending: Int) -> String {
        pending == 1 ? "1 note queued" : "\(pending) notes queued"
    }
}
