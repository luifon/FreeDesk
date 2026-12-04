import Foundation

/// Writes a `JSONValue` as indented text for files that people edit by hand.
///
/// Objects keep their key order. A list of plain values (strings, numbers,
/// true/false, null), or an object whose members are plain values or such
/// lists, is written on one line when the line
/// stays within `lineWidth` characters; everything else is written one member
/// per line with two spaces of indentation. The text ends with a newline.
public enum JSONPrinter {
    public static let lineWidth = 100

    public static func print(_ value: JSONValue) -> String {
        var out = ""
        write(value, indent: 0, firstLineUsed: 0, into: &out)
        out += "\n"
        return out
    }

    private static func write(_ value: JSONValue, indent: Int, firstLineUsed: Int, into out: inout String) {
        switch value {
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            if indent > 0, let inline = inlineForm(value), firstLineUsed + inline.count <= lineWidth {
                out += inline; return
            }
            out += "[\n"
            let pad = String(repeating: " ", count: indent + 2)
            for (n, item) in items.enumerated() {
                out += pad
                write(item, indent: indent + 2, firstLineUsed: indent + 2, into: &out)
                out += n == items.count - 1 ? "\n" : ",\n"
            }
            out += String(repeating: " ", count: indent) + "]"
        case .object(let object):
            if object.isEmpty { out += "{}"; return }
            if indent > 0, let inline = inlineForm(value), firstLineUsed + inline.count <= lineWidth {
                out += inline; return
            }
            out += "{\n"
            let pad = String(repeating: " ", count: indent + 2)
            for (n, member) in object.members.enumerated() {
                let keyText = quoted(member.key) + ": "
                out += pad + keyText
                write(member.value, indent: indent + 2, firstLineUsed: indent + 2 + keyText.count, into: &out)
                out += n == object.members.count - 1 ? "\n" : ",\n"
            }
            out += String(repeating: " ", count: indent) + "}"
        default:
            out += scalar(value)
        }
    }

    /// The one-line form of a list or object of plain values, or `nil` when it
    /// holds a nested list or object.
    private static func inlineForm(_ value: JSONValue) -> String? {
        switch value {
        case .array(let items):
            var parts: [String] = []
            for item in items {
                switch item {
                case .array, .object: return nil
                default: parts.append(scalar(item))
                }
            }
            return "[" + parts.joined(separator: ", ") + "]"
        case .object(let object):
            var parts: [String] = []
            for m in object.members {
                switch m.value {
                case .array(let inner) where inner.allSatisfy(isScalar):
                    parts.append(quoted(m.key) + ": " + scalar(m.value))
                case .array, .object: return nil
                default: parts.append(quoted(m.key) + ": " + scalar(m.value))
                }
            }
            return "{ " + parts.joined(separator: ", ") + " }"
        default:
            return scalar(value)
        }
    }

    private static func isScalar(_ v: JSONValue) -> Bool {
        switch v {
        case .array, .object: return false
        default: return true
        }
    }

    private static func scalar(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d):
            if d == d.rounded(), abs(d) < 1e15 { return String(Int(d)) }
            return String(d)
        case .string(let s): return quoted(s)
        case .array, .object: return inlineForm(value) ?? ""
        }
    }

    /// A JSON string literal. Only the characters JSON requires are escaped;
    /// `/` and non-ASCII text are written as they are.
    public static func quoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) }
                else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}
