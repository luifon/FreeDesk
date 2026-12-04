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

    /// Lines a note shows in the panel list while it is folded.
    public static let foldedLines = 4
    /// Lines an opened note shows at most (the 4,000-character limit fits
    /// in this at the panel width).
    public static let maxExpandedLines = 400

    /// How many lines of a note with `total` wrapped lines the list shows:
    /// all of them when the note is opened or has at most `foldedLines`.
    public static func shownLineCount(total: Int, expanded: Bool) -> Int {
        expanded ? min(total, maxExpandedLines) : min(total, foldedLines)
    }

    /// The panel header's right side.
    public static func headerCount(pending: Int) -> String {
        pending == 1 ? "1 note queued" : "\(pending) notes queued"
    }
}

/// The id of the note being added from the panel. A failed add keeps the
/// id, so a retry of the same text uses it again: when the failed write
/// reached the file (`QuickNoteStore.StoreError.notOnDisk`), the store
/// finds the line and does not write a copy. Another text gets a new id.
public struct QuickNoteSubmission: Equatable, Sendable {
    private var current: (id: String, text: String)?
    private let makeId: @Sendable () -> String

    public init(makeId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.makeId = makeId
    }

    public static func == (a: QuickNoteSubmission, b: QuickNoteSubmission) -> Bool {
        a.current?.id == b.current?.id && a.current?.text == b.current?.text
    }

    /// The id for adding `text` (compared after `QuickNoteQueue.checkedText`
    /// trimming).
    public mutating func id(for text: String) -> String {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let current, current.text == key { return current.id }
        let id = makeId()
        current = (id, key)
        return id
    }

    /// The note is on disk; the next add gets a new id.
    public mutating func finished() { current = nil }
}
