import Foundation

/// A list that FreeDesk keeps itself (`source: "local-list"` on a
/// `widgets.custom` entry): the "Needs me" list of a new install. FreeDesk
/// stores it in `<widget id>.list.json` in the support folder, writes the
/// widget file from it (`LocalListWidget`), and answers the list's buttons
/// (`LocalListAction`). The format is in `docs/needs-me.md`.
public struct LocalList: Equatable, Sendable {
    public static let format = "freedesk.list/1"
    /// The most items a list file keeps (open and done together).
    public static let maxItems = 500
    public static let maxTitleLength = 1_000
    public static let maxBodyLength = 4_000
    public static let maxTagLength = 40

    public var items: [Item]

    public init(items: [Item] = []) { self.items = items }

    public enum Status: String, CaseIterable, Sendable {
        case open
        /// Waits on someone or something else.
        case waiting
        /// Put aside until `deferredUntil`; after that day it is open again.
        case deferred
        case done
    }

    public struct Item: Equatable, Sendable, Identifiable {
        /// A lowercase UUID.
        public var id: String
        public var title: String
        public var body: String?
        /// A short category; the panel's filter tags and card colors use it.
        public var tag: String?
        /// The day to do it ("Do on"), `YYYY-MM-DD`.
        public var plannedOn: String?
        /// The deadline, `YYYY-MM-DD`.
        public var due: String?
        public var status: Status
        /// The first day the item is open again; set only for `deferred`.
        public var deferredUntil: String?
        public var createdAt: Date
        /// The item's version: an edit names the version it was made on and
        /// is refused when the item changed since.
        public var updatedAt: Date
        public var doneAt: Date?

        public init(id: String, title: String, body: String? = nil, tag: String? = nil, plannedOn: String? = nil,
                    due: String? = nil, status: Status = .open, deferredUntil: String? = nil,
                    createdAt: Date, updatedAt: Date? = nil, doneAt: Date? = nil) {
            self.id = id
            self.title = title
            self.body = body
            self.tag = tag
            self.plannedOn = plannedOn
            self.due = due
            self.status = status
            self.deferredUntil = deferredUntil
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.doneAt = doneAt
        }

        /// The version string a widget item carries (`updatedAt` with
        /// milliseconds).
        public var version: String { LocalList.timestamp(updatedAt) }
    }

    /// The values of the add and edit form.
    public struct Draft: Equatable, Sendable {
        public var title: String
        public var body: String
        public var tag: String
        public var plannedOn: String?
        public var due: String?
        /// `open`, `waiting` or `deferred` (Done has its own button).
        public var status: Status
        public var deferredUntil: String?

        public init(title: String = "", body: String = "", tag: String = "", plannedOn: String? = nil, due: String? = nil,
                    status: Status = .open, deferredUntil: String? = nil) {
            self.title = title
            self.body = body
            self.tag = tag
            self.plannedOn = plannedOn
            self.due = due
            self.status = status
            self.deferredUntil = deferredUntil
        }

        public init(_ item: Item) {
            self.init(title: item.title, body: item.body ?? "", tag: item.tag ?? "", plannedOn: item.plannedOn,
                      due: item.due, status: item.status == .done ? .open : item.status, deferredUntil: item.deferredUntil)
        }
    }

    public enum EditError: Error, Equatable, CustomStringConvertible {
        case emptyTitle
        case tooLong(field: String, limit: Int)
        case notADay(String)
        case deferredWithoutDay
        case full
        case notFound
        case changed
        /// The widget file for the list would be larger than FreeDesk reads.
        case tooLarge(bytes: Int, limit: Int)

        public var description: String {
            switch self {
            case .emptyTitle: return "the title is empty"
            case .tooLong(let field, let limit): return "the \(field) has more than \(limit) characters"
            case .notADay(let s): return "\"\(s)\" is not a day such as 2026-12-05"
            case .deferredWithoutDay: return "a deferred item needs the day it is open again"
            case .full: return "the list has \(LocalList.maxItems) items; delete done items first"
            case .notFound: return "the item is no longer on the list"
            case .changed: return "the item changed since the panel showed it; the card now shows it as it is"
            case .tooLarge(let bytes, let limit):
                return "not saved: the list would need \(bytes / 1024) KiB and the widget file can have \(limit / 1024) KiB; "
                    + "shorten descriptions or delete done items"
            }
        }
    }

    // MARK: Edits

    /// Adds an item from `draft`. Returns the list with the item and the item.
    public func adding(_ draft: Draft, id: String = UUID().uuidString.lowercased(), now: Date) throws -> (LocalList, Item) {
        guard items.count < Self.maxItems else { throw EditError.full }
        var item = Item(id: id, title: "", createdAt: now)
        try Self.apply(draft, to: &item)
        var next = self
        next.items.append(item)
        return (next, item)
    }

    /// Replaces the fields of item `id` with `draft`.
    public func updating(_ id: String, version: String?, with draft: Draft, now: Date) throws -> LocalList {
        try changing(id, version: version, now: now) { item in
            let wasDone = item.status == .done
            try Self.apply(draft, to: &item)
            if wasDone { item.status = .done }
        }
    }

    /// Sets or clears the "Do on" day and the deadline (the When editor; an
    /// empty string clears the day).
    public func settingDates(_ id: String, version: String?, plannedOn: String, due: String, now: Date) throws -> LocalList {
        let planned = try Self.day(plannedOn)
        let deadline = try Self.day(due)
        return try changing(id, version: version, now: now) { item in
            item.plannedOn = planned
            item.due = deadline
        }
    }

    public func markingDone(_ id: String, version: String?, now: Date) throws -> LocalList {
        try changing(id, version: version, now: now) { item in
            item.status = .done
            item.doneAt = now
        }
    }

    /// Puts a done item back on the list as open.
    public func reopening(_ id: String, version: String?, now: Date) throws -> LocalList {
        try changing(id, version: version, now: now) { item in
            item.status = .open
            item.doneAt = nil
            item.deferredUntil = nil
        }
    }

    /// Deletes item `id` from the file.
    public func deleting(_ id: String, version: String?) throws -> LocalList {
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw EditError.notFound }
        if let version, items[i].version != version { throw EditError.changed }
        var next = self
        next.items.remove(at: i)
        return next
    }

    private func changing(_ id: String, version: String?, now: Date, _ change: (inout Item) throws -> Void) throws -> LocalList {
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw EditError.notFound }
        if let version, items[i].version != version { throw EditError.changed }
        var next = self
        try change(&next.items[i])
        // The version must change with every edit, also within one millisecond.
        let previous = items[i].updatedAt
        next.items[i].updatedAt = now > previous ? now : previous.addingTimeInterval(0.001)
        return next
    }

    private static func apply(_ d: Draft, to item: inout Item) throws {
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw EditError.emptyTitle }
        guard title.count <= maxTitleLength else { throw EditError.tooLong(field: "title", limit: maxTitleLength) }
        let body = d.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count <= maxBodyLength else { throw EditError.tooLong(field: "description", limit: maxBodyLength) }
        let tag = d.tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard tag.count <= maxTagLength else { throw EditError.tooLong(field: "tag", limit: maxTagLength) }
        let planned = try day(d.plannedOn ?? "")
        let due = try day(d.due ?? "")
        var until: String?
        if d.status == .deferred {
            guard let u = try day(d.deferredUntil ?? "") else { throw EditError.deferredWithoutDay }
            until = u
        }
        item.title = title
        item.body = body.isEmpty ? nil : body
        item.tag = tag.isEmpty ? nil : tag
        item.plannedOn = planned
        item.due = due
        item.status = d.status == .done ? .open : d.status
        item.deferredUntil = until
    }

    /// `nil` for an empty string; the day for a valid `YYYY-MM-DD`.
    static func day(_ s: String) throws -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        guard ItemEditDay.parse(t) != nil else { throw EditError.notADay(t) }
        return t
    }

    // MARK: File

    public static func timestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    static func parseTimestamp(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// The file's JSON (keys in a fixed order, one item per line group).
    public func json() -> JSONValue {
        .object(JSONObject([
            ("format", .string(Self.format)),
            ("items", .array(items.map { i in
                var o = JSONObject([("id", .string(i.id)), ("title", .string(i.title))])
                if let b = i.body { o["body"] = .string(b) }
                if let t = i.tag { o["tag"] = .string(t) }
                if let p = i.plannedOn { o["plannedOn"] = .string(p) }
                if let d = i.due { o["due"] = .string(d) }
                o["status"] = .string(i.status.rawValue)
                if let u = i.deferredUntil { o["deferredUntil"] = .string(u) }
                o["createdAt"] = .string(Self.timestamp(i.createdAt))
                o["updatedAt"] = .string(Self.timestamp(i.updatedAt))
                if let d = i.doneAt { o["doneAt"] = .string(Self.timestamp(d)) }
                return .object(o)
            })),
        ]))
    }

    public struct ReadError: Error, Equatable, CustomStringConvertible {
        public var message: String
        public var description: String { message }
    }

    /// Reads a list file. Any problem refuses the whole file, so FreeDesk
    /// never writes over a file it could not read completely.
    public static func read(_ data: Data) -> Result<LocalList, ReadError> {
        let value: JSONValue
        do { value = try JSONParser.parse(data).0 } catch {
            return .failure(ReadError(message: "not valid JSON: \(error)"))
        }
        guard case .object(let root) = value else { return .failure(ReadError(message: "expected a JSON object")) }
        guard case .string(let format)? = root["format"], format == Self.format else {
            return .failure(ReadError(message: "\"format\" must be \"\(Self.format)\""))
        }
        guard case .array(let list)? = root["items"] else { return .failure(ReadError(message: "no \"items\" list")) }
        var items: [Item] = []
        var seen = Set<String>()
        for (n, v) in list.enumerated() {
            guard case .object(let o) = v else { return .failure(ReadError(message: "item \(n + 1) is not an object")) }
            func str(_ k: String) -> String? { if case .string(let s)? = o[k] { return s }; return nil }
            guard let id = str("id"), !id.isEmpty, seen.insert(id).inserted else {
                return .failure(ReadError(message: "item \(n + 1) has no id or a repeated id"))
            }
            guard let title = str("title"), let statusName = str("status"), let status = Status(rawValue: statusName),
                  let created = str("createdAt").flatMap(parseTimestamp),
                  let updated = str("updatedAt").flatMap(parseTimestamp) else {
                return .failure(ReadError(message: "item \(n + 1) needs title, status, createdAt and updatedAt"))
            }
            for k in ["plannedOn", "due", "deferredUntil"] {
                if let d = str(k), ItemEditDay.parse(d) == nil {
                    return .failure(ReadError(message: "item \(n + 1): \(k) \"\(d)\" is not a day"))
                }
            }
            items.append(Item(id: id, title: title, body: str("body"), tag: str("tag"), plannedOn: str("plannedOn"),
                              due: str("due"), status: status, deferredUntil: str("deferredUntil"),
                              createdAt: created, updatedAt: updated, doneAt: str("doneAt").flatMap(parseTimestamp)))
        }
        return .success(LocalList(items: items))
    }
}

/// The ids of the buttons that FreeDesk answers itself on a local list. A
/// widget file can name them only for a widget whose `source` is
/// `local-list`.
public enum LocalListAction: String, CaseIterable, Sendable {
    case add = "freedesk.list.add"
    case edit = "freedesk.list.edit"
    case done = "freedesk.list.done"
    case reopen = "freedesk.list.reopen"
    case when = "freedesk.list.when"

    public static let prefix = "freedesk.list."
}

/// Reads and writes `<id>.list.json`. FreeDesk is its only writer; it writes
/// a temporary file in the same folder and renames it over the list file.
public struct LocalListStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public init(paths: FreeDeskPaths, widgetId: String) {
        url = paths.supportDirectory.appendingPathComponent("\(widgetId).list.json")
    }

    public enum Loaded: Equatable, Sendable {
        case missing
        case list(LocalList)
        case invalid(String)
    }

    /// Only a file that does not exist counts as an empty list. A file that
    /// exists and cannot be read (permissions, an I/O error) or parsed is
    /// `invalid`: FreeDesk then refuses to write over it.
    public func load() -> Loaded {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            return .missing
        } catch let e as NSError where e.domain == NSPOSIXErrorDomain && e.code == Int(ENOENT) {
            return .missing
        } catch {
            return .invalid("\(url.lastPathComponent) cannot be read: \(error.localizedDescription)")
        }
        switch LocalList.read(data) {
        case .success(let l): return .list(l)
        case .failure(let e): return .invalid("\(url.lastPathComponent): \(e.message)")
        }
    }

    public enum ModifyError: Error, Equatable, CustomStringConvertible {
        /// The file exists and cannot be read; nothing was written.
        case unreadable(String)
        case edit(LocalList.EditError)
        case io(String)

        public var description: String {
            switch self {
            case .unreadable(let m): return "\(m); nothing was changed"
            case .edit(let e): return e.description
            case .io(let m): return m
            }
        }
    }

    /// Applies `change` to the list as the file has it now and writes the
    /// result. The whole step holds an exclusive lock on `<file>.lock`, so
    /// two writers cannot drop each other's change, and the file is read
    /// again inside the lock, so an edit made by hand after FreeDesk last
    /// read the file is kept. `change` checks item versions against that
    /// content. `check` can refuse the result (for example a widget that
    /// would be too large). Returns the list that was written.
    @discardableResult
    public func modify(_ change: (LocalList) throws -> LocalList,
                       check: (LocalList) -> LocalList.EditError? = { _ in nil }) throws(ModifyError) -> LocalList {
        let dir = url.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            throw .io("cannot create \(dir.path): \(error.localizedDescription)")
        }
        let lockPath = url.path + ".lock"
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw .io("cannot open \(lockPath): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw .io("cannot lock \(lockPath): \(String(cString: strerror(errno)))") }
        defer { flock(fd, LOCK_UN) }

        let current: LocalList
        switch load() {
        case .missing: current = LocalList()
        case .list(let l): current = l
        case .invalid(let m): throw .unreadable(m)
        }
        let next: LocalList
        do { next = try change(current) } catch let e as LocalList.EditError { throw .edit(e) } catch {
            throw .io("\(error)")
        }
        if let refusal = check(next) { throw .edit(refusal) }
        do { try save(next) } catch { throw .io("cannot save \(url.lastPathComponent): \(error.localizedDescription)") }
        return next
    }

    public func save(_ list: LocalList) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((JSONPrinter.print(list.json()) + "\n").utf8).write(to: url, options: .atomic)
    }
}
