import Foundation

/// Reads and writes the focus timer state, `focus.json` in FreeDesk's
/// support folder. FreeDesk is the only writer. Each write goes to a
/// temporary file that then replaces `focus.json`, so a crash during a write
/// cannot leave half a file.
///
/// Format (version 1):
///
/// ```json
/// { "format": "freedesk.focus/1", "phase": "focus",
///   "endsAt": "2026-12-04T14:25:00.000Z", "left": 1500, "length": 1500,
///   "done": 2, "day": "2026-12-04" }
/// ```
///
/// `endsAt` is null while the timer is stopped. A file that cannot be read
/// (bad JSON, another format version, a value out of range: a length above
/// 240 minutes, `left` above `length`, an end time further away than the
/// phase length plus one day) is renamed to
/// `focus.json.unreadable` and the timer starts from its initial state, so
/// the file is kept for inspection and the next write does not fail again.
public struct FocusStore: Sendable {
    public static let fileName = "focus.json"
    public static let format = "freedesk.focus/1"

    public let url: URL

    public init(url: URL) { self.url = url }

    public enum LoadResult: Equatable, Sendable {
        /// No file: the timer was never used.
        case missing
        case loaded(FocusTimerState)
        /// The file could not be read; it was moved to `keptAt`.
        case unreadable(reason: String, keptAt: URL?)
    }

    public func load(now: Date = Date()) -> LoadResult {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable(reason: "\(error.localizedDescription)", keptAt: nil)
        }
        do {
            return .loaded(try Self.decode(data, now: now))
        } catch {
            let kept = url.appendingPathExtension("unreadable")
            let fm = FileManager.default
            try? fm.removeItem(at: kept)
            let moved = (try? fm.moveItem(at: url, to: kept)) != nil
            return .unreadable(reason: "\(error)", keptAt: moved ? kept : nil)
        }
    }

    public func save(_ state: FocusTimerState) throws {
        let data = try Self.encode(state)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
        try data.write(to: temporary)
        if rename(temporary.path, url.path) != 0 {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw FocusStoreError.invalid("cannot replace \(url.path): \(message)")
        }
    }

    // MARK: Coding

    private struct File: Codable {
        var format: String
        var phase: String
        var endsAt: String?
        var left: Double
        var length: Double
        var done: Int
        var day: String

        // `endsAt` is written as null while stopped, so the file always
        // shows every field.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(format, forKey: .format)
            try c.encode(phase, forKey: .phase)
            try c.encode(endsAt, forKey: .endsAt)
            try c.encode(left, forKey: .left)
            try c.encode(length, forKey: .length)
            try c.encode(done, forKey: .done)
            try c.encode(day, forKey: .day)
        }
    }

    private static func dateFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    static func encode(_ s: FocusTimerState) throws -> Data {
        let file = File(format: format, phase: s.phase.rawValue, endsAt: s.endsAt.map { dateFormatter().string(from: $0) },
                        left: s.left, length: s.length, done: s.done, day: s.day)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(file)
        data.append(0x0A)
        return data
    }

    static func decode(_ data: Data, now: Date = Date()) throws -> FocusTimerState {
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.format == format else { throw FocusStoreError.invalid("format \"\(file.format)\" is not \(format)") }
        guard let phase = FocusPhase(rawValue: file.phase) else { throw FocusStoreError.invalid("unknown phase \"\(file.phase)\"") }
        var endsAt: Date?
        if let raw = file.endsAt {
            guard let date = dateFormatter().date(from: raw) else { throw FocusStoreError.invalid("endsAt \"\(raw)\" is not a date") }
            endsAt = date
        }
        guard file.length.isFinite, file.length > 0, file.length <= FocusCycle.maxLength,
              file.left.isFinite, file.left >= 0, file.left <= file.length else {
            throw FocusStoreError.invalid("left \(file.left) and length \(file.length) are out of range "
                                          + "(0 < length <= \(Int(FocusCycle.maxLength)) s, 0 <= left <= length)")
        }
        // A running phase ends at most one phase length after now. One day
        // more is accepted for a system clock that was set back.
        if let endsAt, endsAt.timeIntervalSince(now) > file.length + 86_400 {
            throw FocusStoreError.invalid("endsAt \(file.endsAt ?? "") is more than the phase length after now")
        }
        guard file.done >= 0 else { throw FocusStoreError.invalid("done \(file.done) is negative") }
        guard file.day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
            throw FocusStoreError.invalid("day \"\(file.day)\" is not yyyy-MM-dd")
        }
        return FocusTimerState(phase: phase, endsAt: endsAt, left: file.left, length: file.length, done: file.done, day: file.day)
    }
}

public enum FocusStoreError: Error, CustomStringConvertible, Equatable {
    case invalid(String)

    public var description: String {
        switch self {
        case .invalid(let message): return message
        }
    }
}
