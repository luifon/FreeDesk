import Foundation

/// A syntax error in a JSON text, with the 1-based line and column of the
/// character where parsing stopped.
public struct JSONSyntaxError: Error, Equatable, Sendable, CustomStringConvertible {
    public let line: Int
    public let column: Int
    public let message: String
    /// True when the text is valid JSON so far but exceeds a `JSONParser.Limits`
    /// value; the message then names the limit.
    public let isLimit: Bool

    public init(line: Int, column: Int, message: String, isLimit: Bool = false) {
        self.line = line
        self.column = column
        self.message = message
        self.isLimit = isLimit
    }

    public var description: String { "line \(line), column \(column): \(message)" }
}

/// The line on which each value of a parsed document starts.
///
/// For an object member the recorded line is the line of its key, because
/// that is the line a reader looks for.
public struct JSONSourceMap: Equatable, Sendable {
    public private(set) var lines: [JSONPath: Int] = [:]

    public init() {}

    mutating func record(_ path: JSONPath, line: Int) {
        if lines[path] == nil { lines[path] = line }
    }

    /// The line of `path`; for a path that has no value (a missing key), the
    /// line of the nearest enclosing value that exists.
    public func line(for path: JSONPath) -> Int? {
        var p: JSONPath? = path
        while let current = p {
            if let l = lines[current] { return l }
            p = current.parent
        }
        return nil
    }
}

/// A strict JSON parser (RFC 8259) that keeps key order and records the line
/// of every value.
///
/// It rejects duplicate keys, because a hand-edited file with the same key
/// twice is almost always a mistake, and the result would depend on which copy
/// wins.
public enum JSONParser {
    /// Nesting limit. FreeDesk's files nest at most 6 levels; the limit keeps a
    /// damaged file from exhausting the stack.
    public static let maxDepth = 128

    /// Hard limits that stop parsing as soon as a text exceeds them, so the
    /// work for a damaged or unexpected file stays bounded. Files written by
    /// other programs (widget files) use tight limits; FreeDesk's own files
    /// use `standard`.
    public struct Limits: Equatable, Sendable {
        public var maxDepth: Int
        /// Members of one object.
        public var maxMembersPerObject: Int
        /// Values in the whole document (objects, lists, strings, numbers…).
        public var maxValues: Int

        public init(maxDepth: Int, maxMembersPerObject: Int, maxValues: Int) {
            self.maxDepth = maxDepth
            self.maxMembersPerObject = maxMembersPerObject
            self.maxValues = maxValues
        }

        public static let standard = Limits(maxDepth: JSONParser.maxDepth, maxMembersPerObject: 10_000, maxValues: 1_000_000)
    }

    public static func parse(_ text: String, limits: Limits = .standard) throws(JSONSyntaxError) -> (JSONValue, JSONSourceMap) {
        var p = Parser(bytes: Array(text.utf8), limits: limits)
        let value = try p.parseDocument()
        return (value, p.map)
    }

    public static func parse(_ data: Data, limits: Limits = .standard) throws(JSONSyntaxError) -> (JSONValue, JSONSourceMap) {
        guard let text = String(data: data, encoding: .utf8) else {
            throw JSONSyntaxError(line: 1, column: 1, message: "the file is not UTF-8 text")
        }
        return try parse(text, limits: limits)
    }
}

private struct Parser {
    let bytes: [UInt8]
    var i = 0
    var line = 1
    var lineStart = 0
    var map = JSONSourceMap()
    let limits: JSONParser.Limits
    var valueCount = 0

    init(bytes: [UInt8], limits: JSONParser.Limits) {
        self.bytes = bytes
        self.limits = limits
        // A UTF-8 byte order mark is allowed before the document.
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3; lineStart = 3 }
    }

    func error(_ message: String) -> JSONSyntaxError {
        JSONSyntaxError(line: line, column: i - lineStart + 1, message: message)
    }

    func limitError(_ message: String) -> JSONSyntaxError {
        JSONSyntaxError(line: line, column: i - lineStart + 1, message: message, isLimit: true)
    }

    var current: UInt8? { i < bytes.count ? bytes[i] : nil }

    mutating func skipSpace() {
        while let c = current {
            switch c {
            case 0x20, 0x09, 0x0D: i += 1
            case 0x0A: i += 1; line += 1; lineStart = i
            default: return
            }
        }
    }

    mutating func parseDocument() throws(JSONSyntaxError) -> JSONValue {
        skipSpace()
        guard current != nil else { throw error("the file is empty") }
        let v = try parseValue(path: .root, depth: 0)
        skipSpace()
        if current != nil { throw error("unexpected text after the end of the document") }
        return v
    }

    mutating func parseValue(path: JSONPath, depth: Int) throws(JSONSyntaxError) -> JSONValue {
        guard depth <= limits.maxDepth else {
            throw limits.maxDepth < JSONParser.maxDepth
                ? limitError("values are nested more than \(limits.maxDepth) levels deep")
                : error("values are nested too deeply")
        }
        valueCount += 1
        guard valueCount <= limits.maxValues else {
            throw limitError("the document has more than \(limits.maxValues) values")
        }
        skipSpace()
        map.record(path, line: line)
        guard let c = current else { throw error("unexpected end of the file, expected a value") }
        switch c {
        case UInt8(ascii: "{"): return try parseObject(path: path, depth: depth)
        case UInt8(ascii: "["): return try parseArray(path: path, depth: depth)
        case UInt8(ascii: "\""): return .string(try parseString())
        case UInt8(ascii: "t"): try expectWord("true"); return .bool(true)
        case UInt8(ascii: "f"): try expectWord("false"); return .bool(false)
        case UInt8(ascii: "n"): try expectWord("null"); return .null
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return try parseNumber()
        case UInt8(ascii: "/"): throw error("comments are not allowed in JSON")
        case UInt8(ascii: "'"): throw error("strings need double quotes (\")")
        default: throw error("unexpected character \(describe(c)), expected a value")
        }
    }

    mutating func parseObject(path: JSONPath, depth: Int) throws(JSONSyntaxError) -> JSONValue {
        i += 1  // {
        // Members are collected in a list with a set of their keys, so a
        // large object costs linear time (JSONObject's subscript searches).
        var members: [(key: String, value: JSONValue)] = []
        var keys = Set<String>()
        skipSpace()
        if current == UInt8(ascii: "}") { i += 1; return .object(JSONObject(members)) }
        while true {
            skipSpace()
            guard current == UInt8(ascii: "\"") else {
                if current == UInt8(ascii: "}") { throw error("a comma before } is not allowed in JSON") }
                if current == nil { throw error("unexpected end of the file inside an object") }
                throw error("expected a key in double quotes")
            }
            let keyLine = line
            let key = try parseString()
            if !keys.insert(key).inserted { throw error("the key \"\(key)\" appears twice in this object") }
            if keys.count > limits.maxMembersPerObject {
                throw limitError("an object has more than \(limits.maxMembersPerObject) keys")
            }
            skipSpace()
            guard current == UInt8(ascii: ":") else { throw error("expected : after the key \"\(key)\"") }
            i += 1
            let memberPath = path.appending(key)
            map.record(memberPath, line: keyLine)
            let value = try parseValue(path: memberPath, depth: depth + 1)
            members.append((key, value))
            skipSpace()
            switch current {
            case UInt8(ascii: ","): i += 1
            case UInt8(ascii: "}"): i += 1; return .object(JSONObject(members))
            case nil: throw error("unexpected end of the file, expected , or }")
            default: throw error("expected , or } after the value of \"\(key)\"")
            }
        }
    }

    mutating func parseArray(path: JSONPath, depth: Int) throws(JSONSyntaxError) -> JSONValue {
        i += 1  // [
        var items: [JSONValue] = []
        skipSpace()
        if current == UInt8(ascii: "]") { i += 1; return .array(items) }
        while true {
            skipSpace()
            if current == UInt8(ascii: "]") { throw error("a comma before ] is not allowed in JSON") }
            items.append(try parseValue(path: path.appending(items.count), depth: depth + 1))
            skipSpace()
            switch current {
            case UInt8(ascii: ","): i += 1
            case UInt8(ascii: "]"): i += 1; return .array(items)
            case nil: throw error("unexpected end of the file, expected , or ]")
            default: throw error("expected , or ] after a list item")
            }
        }
    }

    mutating func expectWord(_ word: String) throws(JSONSyntaxError) {
        let w = Array(word.utf8)
        guard i + w.count <= bytes.count, Array(bytes[i..<i + w.count]) == w else {
            throw error("unexpected word, expected \(word)")
        }
        i += w.count
    }

    mutating func parseNumber() throws(JSONSyntaxError) -> JSONValue {
        let start = i
        var isInteger = true
        if current == UInt8(ascii: "-") { i += 1 }
        guard let first = current, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first) else {
            throw error("expected a digit")
        }
        if first == UInt8(ascii: "0") {
            i += 1
            if let c = current, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) {
                throw error("numbers cannot start with 0")
            }
        } else {
            skipDigits()
        }
        if current == UInt8(ascii: ".") {
            isInteger = false
            i += 1
            guard let c = current, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) else {
                throw error("expected a digit after the decimal point")
            }
            skipDigits()
        }
        if current == UInt8(ascii: "e") || current == UInt8(ascii: "E") {
            isInteger = false
            i += 1
            if current == UInt8(ascii: "+") || current == UInt8(ascii: "-") { i += 1 }
            guard let c = current, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) else {
                throw error("expected a digit in the exponent")
            }
            skipDigits()
        }
        let text = String(decoding: bytes[start..<i], as: UTF8.self)
        if isInteger, let n = Int(text) { return .int(n) }
        guard let d = Double(text), d.isFinite else { throw error("the number \(text) is out of range") }
        return .double(d)
    }

    mutating func skipDigits() {
        while let c = current, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) { i += 1 }
    }

    mutating func parseString() throws(JSONSyntaxError) -> String {
        i += 1  // opening quote
        var out: [UInt8] = []
        while true {
            guard let c = current else { throw error("unexpected end of the file inside a string") }
            switch c {
            case UInt8(ascii: "\""):
                i += 1
                return String(decoding: out, as: UTF8.self)
            case UInt8(ascii: "\\"):
                i += 1
                guard let e = current else { throw error("unexpected end of the file inside a string") }
                i += 1
                switch e {
                case UInt8(ascii: "\""): out.append(0x22)
                case UInt8(ascii: "\\"): out.append(0x5C)
                case UInt8(ascii: "/"): out.append(0x2F)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var scalar = try parseHex4()
                    if (0xD800...0xDBFF).contains(scalar) {
                        guard current == UInt8(ascii: "\\"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "u") else {
                            throw error("a \\u escape for a high surrogate needs a low surrogate after it")
                        }
                        i += 2
                        let low = try parseHex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw error("invalid low surrogate in a \\u escape") }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(scalar) {
                        throw error("a \\u escape cannot start with a low surrogate")
                    }
                    guard let u = Unicode.Scalar(scalar) else { throw error("invalid \\u escape") }
                    out.append(contentsOf: Array(String(Character(u)).utf8))
                default:
                    i -= 1
                    throw error("unknown escape \\\(describe(e)) in a string")
                }
            case 0x0A:
                throw error("a string cannot continue on the next line; close it with \"")
            case 0x00..<0x20:
                throw error("control characters must be escaped in a string")
            default:
                out.append(c)
                i += 1
            }
        }
    }

    mutating func parseHex4() throws(JSONSyntaxError) -> UInt32 {
        guard i + 4 <= bytes.count, let n = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else {
            throw error("expected 4 hexadecimal digits after \\u")
        }
        i += 4
        return n
    }

    func describe(_ c: UInt8) -> String {
        if c >= 0x20 && c < 0x7F { return "'\(Character(Unicode.Scalar(c)))'" }
        return String(format: "0x%02X", c)
    }
}
