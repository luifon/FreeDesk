import Foundation

/// Converts between a command list (`["program", "arg one", "arg2"]`) and one
/// line of text that a person can edit, with the quoting rules of a POSIX
/// shell for words: spaces separate words, `'…'` keeps everything literal,
/// `"…"` keeps spaces and allows `\"` and `\\`, and `\` outside quotes keeps
/// the next character.
///
/// FreeDesk never runs this text through a shell. It only splits the line into
/// the list that the configuration stores.
public enum CommandText {
    public enum SplitError: Error, Equatable, CustomStringConvertible {
        case unclosedQuote(Character)
        case trailingBackslash

        public var description: String {
            switch self {
            case .unclosedQuote(let q): return "a \(q) quote is not closed"
            case .trailingBackslash: return "the line ends with a \\"
            }
        }
    }

    public static func split(_ line: String) throws(SplitError) -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        let it = Array(line)
        var i = 0
        while i < it.count {
            let c = it[i]
            switch c {
            case " ", "\t", "\n":
                if inWord { words.append(current); current = ""; inWord = false }
                i += 1
            case "'":
                inWord = true
                i += 1
                guard let close = it[i...].firstIndex(of: "'") else { throw .unclosedQuote("'") }
                current += String(it[i..<close])
                i = close + 1
            case "\"":
                inWord = true
                i += 1
                var closed = false
                while i < it.count {
                    let d = it[i]
                    if d == "\"" { closed = true; i += 1; break }
                    if d == "\\", i + 1 < it.count, it[i + 1] == "\"" || it[i + 1] == "\\" {
                        current.append(it[i + 1]); i += 2; continue
                    }
                    current.append(d); i += 1
                }
                if !closed { throw .unclosedQuote("\"") }
            case "\\":
                guard i + 1 < it.count else { throw .trailingBackslash }
                inWord = true
                current.append(it[i + 1])
                i += 2
            default:
                inWord = true
                current.append(c)
                i += 1
            }
        }
        if inWord { words.append(current) }
        return words
    }

    /// The line for a command list. Words that need it are put in single
    /// quotes, so `split(join(x)) == x` for every list.
    public static func join(_ words: [String]) -> String {
        words.map(quote).joined(separator: " ")
    }

    static func quote(_ word: String) -> String {
        if word.isEmpty { return "''" }
        let plain = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./~:=,@%+{}")
        if word.unicodeScalars.allSatisfy({ plain.contains($0) }) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
