import Foundation

/// Meetings whose red flash the operator stopped. One state for every
/// surface: a click on a notch card, on a flashing Dock calendar tile or on
/// a flashing row or block of the calendar panel acknowledges the meeting,
/// and the notch bar, the notch cards, every Dock calendar tile and the
/// panel stop flashing for it. The red or amber background stays: it is the
/// urgency, and only the flash stops.
///
/// - Only a red meeting (5 minutes or less before the start, or live) can be
///   acknowledged. A click while it is amber or calm records nothing, so the
///   flash still starts at 5 minutes.
/// - An acknowledgement is keyed by the occurrence id (`CalendarEvent.id`,
///   one per calendar copy) and kept until the occurrence ends, also while
///   the meeting is not among the cards shown, and across a FreeDesk restart
///   (`MeetingAcknowledgementStore`).
public struct MeetingAcknowledgements: Equatable, Sendable {
    /// Occurrence id → end of the occurrence.
    public private(set) var entries: [String: Date] = [:]

    public init(entries: [String: Date] = [:]) { self.entries = entries }

    /// Records the occurrence `id` when `urgency` is red; returns true when
    /// it was recorded.
    @discardableResult
    public mutating func acknowledge(id: String, end: Date, urgency: MeetingUrgency) -> Bool {
        guard urgency == .now else { return false }
        entries[id] = end
        return true
    }

    /// Records a notch card when it is red.
    @discardableResult
    public mutating func acknowledge(_ card: NotchMeetingCard) -> Bool {
        acknowledge(id: card.id, end: card.end, urgency: card.urgency)
    }

    /// Records `event` when it is red at `now`.
    @discardableResult
    public mutating func acknowledge(_ event: CalendarEvent, now: Date, rules: MeetingUrgencyRules = .init()) -> Bool {
        guard EventTimeState.of(event, now: now, rules: rules) == .now else { return false }
        entries[event.id] = event.end
        return true
    }

    /// Records every event that flashes at `now` (a click on a flashing Dock
    /// tile, which flashes while any meeting flashes); returns true when one
    /// was recorded.
    @discardableResult
    public mutating func acknowledgeFlashing(_ events: [CalendarEvent], now: Date,
                                             rules: MeetingUrgencyRules = .init()) -> Bool {
        var any = false
        for e in events where flashes(e, now: now, rules: rules) {
            entries[e.id] = e.end
            any = true
        }
        return any
    }

    public func contains(_ id: String) -> Bool { entries[id] != nil }

    /// A card flashes while it is red and not acknowledged.
    public func flashes(_ card: NotchMeetingCard) -> Bool { card.flashes && !contains(card.id) }

    /// An event flashes while it is red at `now` and not acknowledged.
    public func flashes(_ event: CalendarEvent, now: Date, rules: MeetingUrgencyRules = .init()) -> Bool {
        EventTimeState.of(event, now: now, rules: rules) == .now && !contains(event.id)
    }

    /// True while one of `events` flashes (the Dock tile flashes then).
    public func anyFlashes(_ events: [CalendarEvent], now: Date, rules: MeetingUrgencyRules = .init()) -> Bool {
        events.contains { flashes($0, now: now, rules: rules) }
    }

    /// Drops the acknowledgements of occurrences that ended at or before
    /// `now`.
    public mutating func prune(now: Date) {
        entries = entries.filter { $0.value > now }
    }
}

/// `meeting-acknowledgements.json` in FreeDesk's support folder: the
/// acknowledgements kept across a restart. FreeDesk is the only writer; each
/// write goes to a temporary file that then replaces the file. A file that
/// cannot be read gives no acknowledgements (the meetings flash again).
///
/// Format: `{ "format": "freedesk.meeting-acknowledgements/1",
/// "acknowledged": [ { "id": "<occurrence id>", "end": "<ISO 8601>" } ] }`.
public struct MeetingAcknowledgementStore: Sendable {
    public static let fileName = "meeting-acknowledgements.json"
    public static let format = "freedesk.meeting-acknowledgements/1"
    /// More entries than this are not read (a damaged or wrong file).
    public static let maxEntries = 1000

    public let url: URL

    public init(url: URL) { self.url = url }

    /// The stored acknowledgements of occurrences that have not ended at
    /// `now`; empty when the file is missing or cannot be read.
    public func load(now: Date) -> MeetingAcknowledgements {
        guard let data = try? Data(contentsOf: url) else { return MeetingAcknowledgements() }
        return Self.decode(data, now: now)
    }

    public func save(_ acks: MeetingAcknowledgements) throws {
        let data = try Self.encode(acks)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
        try data.write(to: temporary)
        if rename(temporary.path, url.path) != 0 {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "cannot replace \(url.lastPathComponent): \(message)"])
        }
    }

    private struct File: Codable {
        struct Entry: Codable {
            var id: String
            var end: String
        }
        var format: String
        var acknowledged: [Entry]
    }

    private static func dateFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }

    public static func encode(_ acks: MeetingAcknowledgements) throws -> Data {
        let f = dateFormatter()
        let entries = acks.entries.sorted { $0.key < $1.key }.map { File.Entry(id: $0.key, end: f.string(from: $0.value)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(File(format: format, acknowledged: entries))
    }

    /// Reads `data`; entries with a bad date and entries that ended at or
    /// before `now` are left out. Another format or invalid JSON gives no
    /// entries.
    public static func decode(_ data: Data, now: Date) -> MeetingAcknowledgements {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.format == format else {
            return MeetingAcknowledgements()
        }
        let f = dateFormatter()
        var entries: [String: Date] = [:]
        for e in file.acknowledged.prefix(maxEntries) {
            guard !e.id.isEmpty, let end = f.date(from: e.end), end > now else { continue }
            entries[e.id] = end
        }
        return MeetingAcknowledgements(entries: entries)
    }
}
