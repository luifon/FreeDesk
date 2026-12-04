import Foundation

/// One problem found in a configuration file: where it is and what is wrong.
public struct ConfigIssue: Equatable, Hashable, Sendable, CustomStringConvertible {
    public var path: JSONPath
    public var message: String
    /// The 1-based line in the file, when the file was parsed from text and
    /// the value (or its nearest enclosing value) exists there.
    public var line: Int?

    public init(path: JSONPath, message: String, line: Int? = nil) {
        self.path = path
        self.message = message
        self.line = line
    }

    public var description: String {
        var parts: [String] = []
        if let line { parts.append("line \(line)") }
        if !path.components.isEmpty { parts.append(path.description) }
        return parts.isEmpty ? message : parts.joined(separator: ", ") + ": " + message
    }
}

/// Collects issues while a document is read. Reading never stops at the first
/// problem: a wrong value is reported and replaced by its default, so one pass
/// reports every problem in the file.
///
/// Keys that no reader asked for are not problems: they go to `unknown`, and
/// the document keeps them (`UnknownKeys`).
public final class IssueSink {
    /// A member of an object that the reader does not know.
    public struct UnknownMember: Equatable, Sendable {
        /// The path of the object that holds the member.
        public var container: JSONPath
        public var key: String
        public var value: JSONValue
        public var message: String
    }

    public private(set) var issues: [ConfigIssue] = []
    public private(set) var unknown: [UnknownMember] = []

    public init() {}

    public func add(_ path: JSONPath, _ message: String) {
        let issue = ConfigIssue(path: path, message: message)
        if !issues.contains(issue) { issues.append(issue) }
    }

    public func addUnknown(_ member: UnknownMember) {
        if !unknown.contains(member) { unknown.append(member) }
    }
}

/// Reads the members of one JSON object with type checks. Every member that is
/// read is marked as known; `finish()` reports the members that were not read
/// as unknown keys (`IssueSink.unknown`), with a suggestion when one known key
/// is close in spelling.
public final class ObjectReader {
    public let path: JSONPath
    public let sink: IssueSink
    private let object: JSONObject
    private var known: [String] = []

    public init(_ object: JSONObject, path: JSONPath, sink: IssueSink) {
        self.object = object
        self.path = path
        self.sink = sink
    }

    /// A reader for `value` when it is an object; otherwise reports the type
    /// and returns `nil`.
    public static func make(_ value: JSONValue, path: JSONPath, sink: IssueSink) -> ObjectReader? {
        guard case .object(let o) = value else {
            sink.add(path, "expected an object, found \(value.typeName)")
            return nil
        }
        return ObjectReader(o, path: path, sink: sink)
    }

    public func has(_ key: String) -> Bool { object[key] != nil }

    /// The raw value of `key`, marked as known.
    public func raw(_ key: String) -> JSONValue? {
        known.append(key)
        return object[key]
    }

    private func typed<T>(_ key: String, _ expected: String, _ extract: (JSONValue) -> T?) -> T?? {
        guard let v = raw(key) else { return .none }
        if let t = extract(v) { return .some(t) }
        sink.add(path.appending(key), "expected \(expected), found \(v.typeName)")
        return .some(nil)
    }

    // MARK: Required values (missing → issue)

    public func string(_ key: String) -> String {
        switch typed(key, "a string", { if case .string(let s) = $0 { s } else { nil } }) {
        case .none: sink.add(path.appending(key), "missing; expected a string"); return ""
        case .some(let s): return s ?? ""
        }
    }

    // MARK: Values with a default (missing → default, wrong type → issue + default)

    public func string(_ key: String, default d: String) -> String {
        typed(key, "a string", { if case .string(let s) = $0 { s } else { nil } }).flatMap { $0 } ?? d
    }

    public func optionalString(_ key: String) -> String? {
        if case .null? = object[key] { known.append(key); return nil }
        return typed(key, "a string", { if case .string(let s) = $0 { s } else { nil } }).flatMap { $0 }
    }

    public func bool(_ key: String, default d: Bool) -> Bool {
        typed(key, "true or false", { if case .bool(let b) = $0 { b } else { nil } }).flatMap { $0 } ?? d
    }

    public func int(_ key: String, default d: Int) -> Int {
        typed(key, "a whole number", ObjectReader.intValue).flatMap { $0 } ?? d
    }

    public func stringList(_ key: String, default d: [String]) -> [String] {
        guard let v = raw(key) else { return d }
        return ObjectReader.stringList(v, path: path.appending(key), sink: sink) ?? d
    }

    public func intList(_ key: String, default d: [Int]) -> [Int] {
        guard let v = raw(key) else { return d }
        guard case .array(let items) = v else {
            sink.add(path.appending(key), "expected a list of whole numbers, found \(v.typeName)")
            return d
        }
        var out: [Int] = []
        for (n, item) in items.enumerated() {
            guard let i = ObjectReader.intValue(item) else {
                sink.add(path.appending(key).appending(n), "expected a whole number, found \(item.typeName)")
                return d
            }
            out.append(i)
        }
        return out
    }

    /// A nested object; `nil` when missing or not an object (the latter is
    /// reported).
    public func object(_ key: String) -> ObjectReader? {
        guard let v = raw(key) else { return nil }
        return ObjectReader.make(v, path: path.appending(key), sink: sink)
    }

    /// The items of a list with their paths; empty when missing or not a list
    /// (the latter is reported).
    public func list(_ key: String) -> [(JSONPath, JSONValue)]? {
        guard let v = raw(key) else { return nil }
        guard case .array(let items) = v else {
            sink.add(path.appending(key), "expected a list, found \(v.typeName)")
            return []
        }
        let p = path.appending(key)
        return items.enumerated().map { (p.appending($0.offset), $0.element) }
    }

    /// Reports every member that no read asked for, with its value, so the
    /// document can keep it.
    public func finish() {
        for key in object.keys where !known.contains(key) {
            var message = "unknown key \"\(key)\""
            if let near = ObjectReader.closest(to: key, in: known) { message += "; did you mean \"\(near)\"?" }
            message += "; not used by this FreeDesk version, kept in the file"
            sink.addUnknown(.init(container: path, key: key, value: object[key] ?? .null, message: message))
        }
    }

    /// Marks keys as known without reading them (for keys that a caller reads
    /// through `raw` in a different way, or that are accepted and ignored).
    public func accept(_ keys: String...) { known.append(contentsOf: keys) }

    // MARK: Helpers

    public static func intValue(_ v: JSONValue) -> Int? {
        switch v {
        case .int(let i): return i
        case .double(let d) where d == d.rounded() && abs(d) < 1e15: return Int(d)
        default: return nil
        }
    }

    public static func stringList(_ v: JSONValue, path: JSONPath, sink: IssueSink) -> [String]? {
        guard case .array(let items) = v else {
            sink.add(path, "expected a list of strings, found \(v.typeName)")
            return nil
        }
        var out: [String] = []
        for (n, item) in items.enumerated() {
            guard case .string(let s) = item else {
                sink.add(path.appending(n), "expected a string, found \(item.typeName)")
                return nil
            }
            out.append(s)
        }
        return out
    }

    /// The known key nearest in spelling (edit distance at most 2, or 3 for
    /// keys longer than 8 characters).
    static func closest(to key: String, in candidates: [String]) -> String? {
        let limit = key.count > 8 ? 3 : 2
        var best: (String, Int)?
        for c in Set(candidates) {
            let d = editDistance(key.lowercased(), c.lowercased())
            if d <= limit, d < (best?.1 ?? Int.max) { best = (c, d) }
        }
        return best?.0
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }
}
