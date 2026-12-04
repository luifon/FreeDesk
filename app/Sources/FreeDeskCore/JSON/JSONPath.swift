/// The location of a value inside a JSON document, for example
/// `workspaces[0].name`.
public struct JSONPath: Hashable, Sendable, Comparable, CustomStringConvertible {
    public enum Component: Hashable, Sendable {
        case key(String)
        case index(Int)
    }

    public var components: [Component]

    public init(_ components: [Component] = []) {
        self.components = components
    }

    /// Builds a path from its written form, for example `"workspaces[0].name"`.
    /// Keys cannot contain `.` or `[` in this form.
    public init(_ text: String) {
        var result: [Component] = []
        for part in text.split(separator: ".", omittingEmptySubsequences: true) {
            var rest = Substring(part)
            if let bracket = rest.firstIndex(of: "[") {
                let key = rest[..<bracket]
                if !key.isEmpty { result.append(.key(String(key))) }
                rest = rest[bracket...]
                while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                    if let n = Int(rest[rest.index(after: rest.startIndex)..<close]) { result.append(.index(n)) }
                    rest = rest[rest.index(after: close)...]
                }
            } else {
                result.append(.key(String(rest)))
            }
        }
        components = result
    }

    public static let root = JSONPath()

    public func appending(_ key: String) -> JSONPath { JSONPath(components + [.key(key)]) }
    public func appending(_ index: Int) -> JSONPath { JSONPath(components + [.index(index)]) }

    public var parent: JSONPath? {
        components.isEmpty ? nil : JSONPath(Array(components.dropLast()))
    }

    /// True when `self` is `other` or lies inside it.
    public func hasPrefix(_ other: JSONPath) -> Bool {
        components.starts(with: other.components)
    }

    public var description: String {
        guard !components.isEmpty else { return "(top level)" }
        var s = ""
        for c in components {
            switch c {
            case .key(let k) where k.contains(where: { ".[] ".contains($0) }) || k.isEmpty:
                s += "[" + JSONPrinter.quoted(k) + "]"
            case .key(let k): s += s.isEmpty ? k : "." + k
            case .index(let i): s += "[\(i)]"
            }
        }
        return s
    }

    public static func < (a: JSONPath, b: JSONPath) -> Bool { a.description < b.description }
}
