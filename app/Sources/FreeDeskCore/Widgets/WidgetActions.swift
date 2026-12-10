import Foundation

/// What a button on a widget item does, after FreeDesk looked its id up in
/// the configuration.
public enum ResolvedWidgetAction: Equatable, Sendable {
    /// Append an `action` record to the widget's outbox file.
    case outbox
    /// Only hide the item until it changes.
    case dismissOnly
    /// Run this program with these arguments (the placeholders are already
    /// replaced). Never run through a shell.
    case command([String])
    /// The widget file names an action id that `config.json` does not define;
    /// the button is shown disabled.
    case notConfigured(id: String)
    /// The configured command names a `{field:<key>}` that the button's
    /// editor does not have (or the button has no editor). Nothing runs: an
    /// empty value would clear that field.
    case missingField(key: String)
    /// A button of a local list (`source: "local-list"`) that FreeDesk
    /// answers itself (`LocalListAction`).
    case localList(LocalListAction)
}

public enum WidgetActionResolver {
    /// Looks `action` up. A widget file can only name an id; the command
    /// always comes from `config.json`. `fields` are the values of the
    /// button's editor (`ItemEditSession.arguments`).
    /// `localList`: the widget's `source` is `local-list`; only then do the
    /// `freedesk.list.*` ids name FreeDesk's own list actions.
    public static func resolve(_ action: WidgetItemAction, itemId: String, itemVersion: String?,
                               configured: [ConfiguredAction], fields: [String: String] = [:],
                               localList: Bool = false) -> ResolvedWidgetAction {
        switch action.id {
        case WidgetItemAction.outboxId: return .outbox
        case WidgetItemAction.dismissId: return .dismissOnly
        case let id where localList && id.hasPrefix(LocalListAction.prefix):
            guard let a = LocalListAction(rawValue: id) else { return .notConfigured(id: id) }
            return .localList(a)
        default:
            guard let c = configured.first(where: { $0.id == action.id }), !c.command.isEmpty else {
                return .notConfigured(id: action.id)
            }
            for arg in c.command {
                for token in ConfiguredAction.tokens(in: arg) {
                    if let key = ConfiguredAction.fieldKey(token), fields[key] == nil { return .missingField(key: key) }
                }
            }
            return .command(substitute(c.command, itemId: itemId, itemVersion: itemVersion, fields: fields))
        }
    }

    /// Replaces `{itemId}`, `{itemVersion}` and `{field:<key>}` inside each
    /// argument, in one pass: a replaced value is never read again for
    /// placeholders. Each argument stays one argument whatever the values
    /// contain, so an item id cannot add arguments or shell syntax. Other
    /// `{…}` text stays as it is.
    public static func substitute(_ command: [String], itemId: String, itemVersion: String?,
                                  fields: [String: String] = [:]) -> [String] {
        command.map { arg in
            var out = ""
            var rest = Substring(arg)
            while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
                out += rest[..<open]
                let token = String(rest[open...close])
                switch token {
                case "{itemId}": out += itemId
                case "{itemVersion}": out += itemVersion ?? ""
                default:
                    if let key = ConfiguredAction.fieldKey(token), let value = fields[key] { out += value } else { out += token }
                }
                rest = rest[rest.index(after: close)...]
            }
            return out + rest
        }
    }
}

/// Finds the program of a configured command. FreeDesk runs from launchd,
/// whose `PATH` holds only the system folders, so the search path also has
/// the usual folders for programs a person installs.
public enum CommandLocator {
    public static func searchPath(environmentPath: String?, home: String) -> [String] {
        var dirs = (environmentPath ?? "").split(separator: ":").map(String.init)
        for extra in ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        where !dirs.contains(extra) {
            dirs.append(extra)
        }
        // Only absolute folders: a relative entry would depend on the
        // working directory of whoever runs the program.
        return dirs.filter { $0.hasPrefix("/") }
    }

    /// The full path of `program`: `~/…` is expanded; an absolute path is
    /// used as it is; a relative path with a `/` (`bin/backup.sh`) is taken
    /// from `home`; a plain name is searched in `searchPath` (absolute
    /// folders only). `nil` when no executable file is found.
    public static func locate(_ program: String, searchPath: [String], home: String,
                              isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        var p = program
        if p == "~" { p = home } else if p.hasPrefix("~/") { p = home + p.dropFirst(1) }
        if p.hasPrefix("/") { return isExecutable(p) ? p : nil }
        if p.contains("/") {
            let full = (home.hasSuffix("/") ? home : home + "/") + p
            return isExecutable(full) ? full : nil
        }
        for dir in searchPath where dir.hasPrefix("/") {
            let candidate = dir.hasSuffix("/") ? dir + p : dir + "/" + p
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }
}

// MARK: - Outbox

/// One line of a widget's outbox file `<id>.actions.jsonl`.
///
/// FreeDesk is the only writer; the widget's producer reads the file. A
/// producer finds the records it has not handled yet by `recordId` (or by
/// `at`), not by byte offset: FreeDesk removes records older than
/// `WidgetOutbox.retention` by rewriting the file.
public struct OutboxRecord: Equatable, Sendable, Codable {
    public enum Kind: String, Codable, Sendable {
        /// A button whose action id is `outbox`.
        case action
        /// An up or down vote in a ranked list (`vote` 1, -1, or 0 for
        /// cleared), with an optional `reason` and `note`.
        case vote
        /// An item's URL was opened.
        case open
    }

    public var recordId: String
    public var at: String
    public var widget: String
    public var type: Kind
    public var itemId: String
    public var itemVersion: String?
    /// For `action`: the action id (`outbox`) and the button's label, which
    /// tells the producer which button was clicked.
    public var actionId: String?
    public var label: String?
    public var vote: Int?
    public var reason: String?
    public var note: String?
    public var url: String?

    public init(recordId: String = UUID().uuidString, at: Date, widget: String, type: Kind, itemId: String,
                itemVersion: String? = nil, actionId: String? = nil, label: String? = nil, vote: Int? = nil, reason: String? = nil,
                note: String? = nil, url: String? = nil) {
        self.recordId = recordId
        self.at = WidgetDate.string(at)
        self.widget = widget
        self.type = type
        self.itemId = itemId
        self.itemVersion = itemVersion
        self.actionId = actionId
        self.label = label
        self.vote = vote
        self.reason = reason
        self.note = note
        self.url = url
    }

    public var date: Date? { WidgetDate.parse(at) }

    /// One line of JSON with a final newline.
    public func line() -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? e.encode(self)) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

public enum WidgetOutbox {
    public static let retention: TimeInterval = 14 * 24 * 3600

    /// Appends one record. The file is opened with `O_APPEND`, and the line
    /// is written completely (a short write continues where it stopped). When
    /// an earlier failed write left a last line without its newline, a newline
    /// is written first, so the new record never merges with that fragment;
    /// readers skip the fragment.
    public static func append(_ record: OutboxRecord, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { throw OutboxError(message: "cannot open \(url.lastPathComponent): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var bytes = Array(record.line().utf8)
        var st = stat()
        if fstat(fd, &st) == 0, st.st_size > 0 {
            var last: UInt8 = 0
            if pread(fd, &last, 1, st.st_size - 1) == 1, last != UInt8(ascii: "\n") {
                bytes.insert(UInt8(ascii: "\n"), at: 0)
            }
        }
        try writeAll(fd, bytes, name: url.lastPathComponent)
    }

    /// Writes every byte, retrying after a short write or an interrupted call.
    static func writeAll(_ fd: Int32, _ bytes: [UInt8], name: String,
                         write writeCall: (Int32, UnsafeRawPointer, Int) -> Int = { Darwin.write($0, $1, $2) }) throws {
        var offset = 0
        try bytes.withUnsafeBytes { buf in
            while offset < buf.count {
                let n = writeCall(fd, buf.baseAddress! + offset, buf.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw OutboxError(message: "cannot write \(name): \(String(cString: strerror(errno)))")
                }
                if n == 0 { throw OutboxError(message: "cannot write \(name): no bytes written") }
                offset += n
            }
        }
    }

    /// The records in file order. Lines that are not records are skipped.
    public static func read(_ url: URL) -> [OutboxRecord] {
        guard let data = FileManager.default.contents(atPath: url.path) else { return [] }
        return parse(data)
    }

    public static func parse(_ data: Data) -> [OutboxRecord] {
        let d = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? d.decode(OutboxRecord.self, from: Data($0)) }
    }

    /// Removes records older than `retention` (and lines that are not
    /// records) by writing the rest to a temporary file and renaming it over
    /// the outbox. Returns the number of lines removed.
    @discardableResult
    public static func prune(_ url: URL, now: Date) throws -> Int {
        guard let data = FileManager.default.contents(atPath: url.path) else { return 0 }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        let d = JSONDecoder()
        var kept = Data()
        var removed = 0
        for line in lines {
            if let r = try? d.decode(OutboxRecord.self, from: Data(line)), let at = r.date,
               now.timeIntervalSince(at) <= retention {
                kept.append(contentsOf: line)
                kept.append(UInt8(ascii: "\n"))
            } else {
                removed += 1
            }
        }
        guard removed > 0 else { return 0 }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try kept.write(to: temp)
        guard rename(temp.path, url.path) == 0 else {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temp)
            throw OutboxError(message: "cannot replace \(url.lastPathComponent): \(message)")
        }
        return removed
    }

    public struct OutboxError: Error, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }
}

// MARK: - Ranked list state

/// The vote an item shows, with its reason.
public struct RankedVote: Equatable, Sendable {
    public var vote: Int
    public var reason: String?
    public var note: String?
    public init(vote: Int, reason: String? = nil, note: String? = nil) {
        self.vote = vote
        self.reason = reason
        self.note = note
    }
    public static let none = RankedVote(vote: 0)
}

/// Combines the votes and opens in a ranked-list document with the records in
/// FreeDesk's outbox that the producer may not have read yet.
public enum RankedListOverlay {
    /// The vote each item shows. A vote record wins over the document's value
    /// when it was recorded after the document's `asOf`; among records, the
    /// latest wins, and of two records with the same time the later line
    /// wins.
    public static func votes(_ panel: RankedListPanel, asOf: Date?, records: [OutboxRecord]) -> [String: RankedVote] {
        var latest: [String: (Date, OutboxRecord)] = [:]
        for r in records where r.type == .vote {
            guard let at = r.date, let v = r.vote else { continue }
            guard [-1, 0, 1].contains(v) else { continue }
            if let current = latest[r.itemId], current.0 > at { continue }
            latest[r.itemId] = (at, r)
        }
        let cutoff = asOf ?? .distantPast
        var out: [String: RankedVote] = [:]
        for item in panel.items {
            var state = RankedVote(vote: item.vote, reason: item.voteReason, note: item.voteNote)
            if let (at, r) = latest[item.id], at > cutoff {
                state = RankedVote(vote: r.vote ?? 0, reason: r.reason, note: r.note)
            }
            out[item.id] = state
        }
        return out
    }

    /// Items opened: the document's `opened` flags and every open record.
    public static func opened(_ panel: RankedListPanel, records: [OutboxRecord]) -> Set<String> {
        var out = Set(records.filter { $0.type == .open }.map(\.itemId))
        for item in panel.items where item.opened { out.insert(item.id) }
        return out
    }

    /// The vote after a click on the up (1) or down (-1) button: the same
    /// button again clears the vote.
    public static func toggled(current: Int, clicked: Int) -> Int {
        current == clicked ? 0 : clicked
    }

    /// The header text when the panel gives none: the item count and the time
    /// of `asOf` (a clock time for today, an age in days before today).
    public static func defaultHeader(count: Int, asOf: Date?, now: Date, calendar: Calendar = .current) -> String? {
        guard let asOf else { return count == 0 ? nil : "\(count)" }
        let stamp: String
        if calendar.isDate(asOf, inSameDayAs: now) {
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = "HH:mm"
            stamp = f.string(from: asOf)
        } else {
            stamp = "\(max(1, Int(now.timeIntervalSince(asOf) / 86400)))d"
        }
        return "\(count) · \(stamp)"
    }
}

// MARK: - Freshness

public enum WidgetFreshness {
    /// True when the document has `asOf` and `staleAfter` and more than
    /// `staleAfter` seconds passed since `asOf`.
    public static func isStale(_ doc: WidgetDocument, now: Date) -> Bool {
        guard let asOf = doc.asOf, let limit = doc.staleAfter else { return false }
        return now.timeIntervalSince(asOf) > TimeInterval(limit)
    }

    /// A short age: `now`, `42m`, `3h`, `2d`.
    public static func ageText(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }
}
