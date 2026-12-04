import Foundation

/// The keys of a configuration file that this FreeDesk version does not know,
/// with their values.
///
/// A file can hold keys from a newer FreeDesk version, or from a part that a
/// build does not contain yet. Reading such a file keeps the known values,
/// lists each unknown key as a warning, and keeps the key and its value here.
/// Writing the document (`json()`) puts each kept key back into its object
/// with the value unchanged, so a save from Settings does not remove it.
///
/// An object inside a list is found again by its identity member (`id` in
/// `config.json`, `workspace` in `layouts.json`) when every item of that list
/// has a different string value there: a key kept in the workspace `work`
/// stays with `work` when Settings moves the workspace in the list. In other
/// lists the item is found by its position.
/// When the object that held a key no longer exists (its workspace was
/// removed), the key is not written back.
public struct UnknownKeys: Equatable, Sendable {
    /// One step from an object to the object that holds a kept key.
    public enum Step: Equatable, Hashable, Sendable, CustomStringConvertible {
        case key(String)
        /// A list item by position.
        case index(Int)
        /// A list item by the value of its identity member.
        case id(String)

        public var description: String {
            switch self {
            case .key(let k): return ".\(k)"
            case .index(let i): return "[\(i)]"
            case .id(let id): return "[id=\(id)]"
            }
        }
    }

    public struct Entry: Equatable, Sendable {
        /// The steps from the document root to the object that holds the key.
        public var container: [Step]
        public var key: String
        /// The value as it was in the file.
        public var value: JSONValue
        /// The warning text, for example `unknown key "x"; did you mean "y"?`.
        public var message: String

        public init(container: [Step], key: String, value: JSONValue, message: String) {
            self.container = container
            self.key = key
            self.value = value
            self.message = message
        }
    }

    public private(set) var entries: [Entry]
    /// The member that identifies an object in a list.
    public let identityKey: String

    public init(_ entries: [Entry] = [], identityKey: String = "id") {
        self.entries = entries
        self.identityKey = identityKey
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// The kept keys of a document that was read from `root`. `found` are the
    /// unknown members that `ObjectReader.finish()` reported to the sink.
    public init(found: [IssueSink.UnknownMember], root: JSONValue, identityKey: String = "id") {
        self.identityKey = identityKey
        entries = found.map { m in
            Entry(container: UnknownKeys.steps(for: m.container, in: root, identityKey: identityKey),
                  key: m.key, value: m.value, message: m.message)
        }
    }

    /// `document` with every kept key put back into its object. A key that
    /// the object already has is not replaced; a key whose object does not
    /// exist is left out.
    public func applied(to document: JSONValue) -> JSONValue {
        var out = document
        for e in entries { insert(e, at: e.container[...], into: &out) }
        return out
    }

    /// One warning per kept key whose object exists in `document` (the
    /// document as written), with the key's path in that document. `map`
    /// adds line numbers when `document` was parsed from text.
    public func warnings(in document: JSONValue, map: JSONSourceMap? = nil) -> [ConfigIssue] {
        entries.compactMap { e in
            guard let container = path(of: e.container[...], in: document, at: .root) else { return nil }
            let path = container.appending(e.key)
            return ConfigIssue(path: path, message: e.message, line: map?.line(for: path))
        }
    }

    // MARK: Paths

    /// Steps for a path of the parsed file. A list index becomes an `id`
    /// step when the list's items have distinct string identity values.
    static func steps(for path: JSONPath, in root: JSONValue, identityKey: String) -> [Step] {
        var steps: [Step] = []
        var current: JSONValue? = root
        for component in path.components {
            switch component {
            case .key(let k):
                steps.append(.key(k))
                current = current?[k]
            case .index(let i):
                guard case .array(let items)? = current, items.indices.contains(i) else {
                    steps.append(.index(i))
                    current = nil
                    continue
                }
                if let ids = distinctIds(items, identityKey), case .string(let id)? = items[i][identityKey], ids.contains(id) {
                    steps.append(.id(id))
                } else {
                    steps.append(.index(i))
                }
                current = items[i]
            }
        }
        return steps
    }

    /// The identity values of `items` when every item is an object with a
    /// string value at `key` and no two values are equal.
    static func distinctIds(_ items: [JSONValue], _ key: String) -> Set<String>? {
        var ids: Set<String> = []
        for item in items {
            guard case .string(let id)? = item[key], ids.insert(id).inserted else { return nil }
        }
        return ids
    }

    private func index(of step: Step, in items: [JSONValue]) -> Int? {
        switch step {
        case .index(let i): return items.indices.contains(i) ? i : nil
        case .id(let id): return items.firstIndex { $0[identityKey] == .string(id) }
        case .key: return nil
        }
    }

    private func path(of steps: ArraySlice<Step>, in value: JSONValue, at path: JSONPath) -> JSONPath? {
        guard let step = steps.first else {
            if case .object = value { return path }
            return nil
        }
        switch (step, value) {
        case (.key(let k), .object(let o)):
            guard let child = o[k] else { return nil }
            return self.path(of: steps.dropFirst(), in: child, at: path.appending(k))
        case (.index, .array(let items)), (.id, .array(let items)):
            guard let i = index(of: step, in: items) else { return nil }
            return self.path(of: steps.dropFirst(), in: items[i], at: path.appending(i))
        default:
            return nil
        }
    }

    private func insert(_ entry: Entry, at steps: ArraySlice<Step>, into value: inout JSONValue) {
        guard let step = steps.first else {
            guard case .object(var o) = value, o[entry.key] == nil else { return }
            o[entry.key] = entry.value
            value = .object(o)
            return
        }
        switch (step, value) {
        case (.key(let k), .object(var o)):
            guard var child = o[k] else { return }
            insert(entry, at: steps.dropFirst(), into: &child)
            o[k] = child
            value = .object(o)
        case (.index, .array(var items)), (.id, .array(var items)):
            guard let i = index(of: step, in: items) else { return }
            insert(entry, at: steps.dropFirst(), into: &items[i])
            value = .array(items)
        default:
            return
        }
    }
}
