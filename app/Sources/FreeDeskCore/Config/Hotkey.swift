import Foundation

/// A global hotkey written as text, for example `cmd+opt+1` or
/// `opt+shift+space`.
///
/// The text form has modifier names and one key name joined by `+`. The
/// canonical order of modifiers is `cmd`, `ctrl`, `opt`, `shift`. Key codes
/// are the macOS virtual key codes (`kVK_*` in Carbon's `Events.h`), so the
/// Dock and workspace features can register the hotkey without a second table.
public struct Hotkey: Equatable, Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 0)
        public static let control = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let shift = Modifiers(rawValue: 1 << 3)
    }

    public var modifiers: Modifiers
    /// Key name from `Hotkey.keyCodes`, for example `1`, `space`, `f5`.
    public var key: String

    public init(modifiers: Modifiers, key: String) {
        self.modifiers = modifiers
        self.key = key
    }

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case empty
        case unknownPart(String)
        case noKey
        case twoKeys(String, String)
        case repeatedModifier(String)
        case noModifier

        public var description: String {
            switch self {
            case .empty: return "is empty"
            case .unknownPart(let p): return "\"\(p)\" is not a modifier (cmd, ctrl, opt, shift) or a key name"
            case .noKey: return "has no key, only modifiers"
            case .twoKeys(let a, let b): return "has two keys (\"\(a)\" and \"\(b)\"); use one"
            case .repeatedModifier(let m): return "names \"\(m)\" twice"
            case .noModifier: return "needs at least one modifier (cmd, ctrl, opt or shift)"
            }
        }
    }

    private static let modifierNames: [String: Modifiers] = [
        "cmd": .command, "command": .command, "⌘": .command,
        "ctrl": .control, "control": .control, "⌃": .control,
        "opt": .option, "option": .option, "alt": .option, "⌥": .option,
        "shift": .shift, "⇧": .shift,
    ]

    public static func parse(_ text: String) throws(ParseError) -> Hotkey {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard !(parts.count == 1 && parts[0].isEmpty) else { throw .empty }
        var mods: Modifiers = []
        var key: String?
        for (n, part) in parts.enumerated() {
            // A trailing "+" means the plus key itself ("cmd++").
            let name = part.isEmpty && n == parts.count - 1 ? "=" : part
            if let m = modifierNames[name] {
                if mods.contains(m) { throw .repeatedModifier(name) }
                mods.insert(m)
            } else if let canonical = canonicalKey(name) {
                if let existing = key { throw .twoKeys(existing, canonical) }
                key = canonical
            } else {
                throw .unknownPart(part)
            }
        }
        guard let key else { throw .noKey }
        guard !mods.isEmpty else { throw .noModifier }
        return Hotkey(modifiers: mods, key: key)
    }

    /// The canonical text form, for example `cmd+opt+1`.
    public var description: String {
        var parts: [String] = []
        if modifiers.contains(.command) { parts.append("cmd") }
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("opt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    /// The form macOS menus use, for example `⌥⇧Space`.
    public var symbols: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + (Hotkey.keySymbols[key] ?? key.uppercased())
    }

    /// The macOS virtual key code of `key`.
    public var keyCode: Int { Hotkey.keyCodes[key] ?? -1 }

    /// The key name for a virtual key code, for recording a hotkey from a key
    /// press.
    public static func keyName(forKeyCode code: Int) -> String? {
        keyNamesByCode[code]
    }

    private static func canonicalKey(_ name: String) -> String? {
        if keyCodes[name] != nil { return name }
        return keyAliases[name]
    }

    private static let keyAliases: [String: String] = [
        "spacebar": "space", "enter": "return", "esc": "escape", "del": "delete", "backspace": "delete",
        "plus": "=", "minus": "-", "comma": ",", "period": ".", "slash": "/",
    ]

    private static let keySymbols: [String: String] = [
        "space": "Space", "return": "↩", "tab": "⇥", "escape": "⎋", "delete": "⌫", "forwarddelete": "⌦",
        "left": "←", "right": "→", "up": "↑", "down": "↓", "home": "↖", "end": "↘",
        "pageup": "⇞", "pagedown": "⇟",
    ]

    /// macOS virtual key codes (US ANSI layout positions), from Carbon's
    /// `HIToolbox/Events.h`.
    public static let keyCodes: [String: Int] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18,
        "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20,
        "[": 0x21, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "'": 0x27, "k": 0x28, ";": 0x29,
        "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F, "`": 0x32,
        "return": 0x24, "tab": 0x30, "space": 0x31, "delete": 0x33, "escape": 0x35,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64,
        "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F, "f13": 0x69, "f14": 0x6B, "f15": 0x71,
        "f16": 0x6A, "f17": 0x40, "f18": 0x4F, "f19": 0x50, "f20": 0x5A,
        "home": 0x73, "pageup": 0x74, "forwarddelete": 0x75, "end": 0x77, "pagedown": 0x79,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
    ]

    private static let keyNamesByCode: [Int: String] = {
        var out: [Int: String] = [:]
        for (name, code) in keyCodes { out[code] = name }
        return out
    }()
}
