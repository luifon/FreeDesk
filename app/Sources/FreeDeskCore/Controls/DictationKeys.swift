import Foundation

/// The dictation hotkeys from the configuration and the matching of key
/// events against them.
///
/// macOS 15 and later can refuse a Carbon hotkey (`RegisterEventHotKey`)
/// whose only modifiers are Option and Shift, which is exactly ⌥Space and
/// ⌥⇧Space. FreeDesk then reads the keys with an event tap; the tap uses
/// `match(keyCode:flags:)` to find the language of a key-down event.
public struct DictationKeys: Equatable, Sendable {
    public var pt: Hotkey?
    public var en: Hotkey?
    /// Configuration texts that did not parse, with the reason.
    public var problems: [String]

    public init(pt: Hotkey?, en: Hotkey?, problems: [String] = []) {
        self.pt = pt
        self.en = en
        self.problems = problems
    }

    /// Reads `dictation.pt` and `dictation.en`. An empty text turns that key
    /// off. Two identical hotkeys keep only the Portuguese one.
    public init(_ settings: DictationSettings) {
        var problems: [String] = []
        func parse(_ text: String, _ name: String) -> Hotkey? {
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            do { return try Hotkey.parse(text) } catch {
                problems.append("dictation.\(name) \"\(text)\" \(error)")
                return nil
            }
        }
        let pt = parse(settings.pt, "pt")
        var en = parse(settings.en, "en")
        if let p = pt, let e = en, p == e {
            problems.append("dictation.en is the same hotkey as dictation.pt; only Portuguese uses it")
            en = nil
        }
        self.init(pt: pt, en: en, problems: problems)
    }

    public var all: [(DictationLanguage, Hotkey)] {
        var out: [(DictationLanguage, Hotkey)] = []
        if let pt { out.append((.pt, pt)) }
        if let en { out.append((.en, en)) }
        return out
    }

    public func hotkey(_ language: DictationLanguage) -> Hotkey? {
        language == .pt ? pt : en
    }

    /// The language whose hotkey is exactly this key and modifier set. Extra
    /// modifiers do not match (⌘⌥Space is not ⌥Space).
    public func match(keyCode: Int, modifiers: Hotkey.Modifiers) -> DictationLanguage? {
        for (language, hotkey) in all where hotkey.keyCode == keyCode && hotkey.modifiers == modifiers {
            return language
        }
        return nil
    }

    /// The same, from a `CGEventFlags` raw value.
    public func match(keyCode: Int, flags: UInt64) -> DictationLanguage? {
        match(keyCode: keyCode, modifiers: Self.modifiers(fromEventFlags: flags))
    }

    /// The four modifier bits of a `CGEventFlags` raw value
    /// (`maskShift` 0x20000, `maskControl` 0x40000, `maskAlternate` 0x80000,
    /// `maskCommand` 0x100000). Caps Lock, Fn and the numeric-pad bit are
    /// ignored.
    public static func modifiers(fromEventFlags flags: UInt64) -> Hotkey.Modifiers {
        var m: Hotkey.Modifiers = []
        if flags & 0x20000 != 0 { m.insert(.shift) }
        if flags & 0x40000 != 0 { m.insert(.control) }
        if flags & 0x80000 != 0 { m.insert(.option) }
        if flags & 0x100000 != 0 { m.insert(.command) }
        return m
    }

    /// The languages whose key FreeDesk pauses while macOS Secure Input is
    /// on: every configured key, on both paths. (On macOS 27.2 an event tap
    /// receives no keys then, while a Carbon hotkey still does; FreeDesk
    /// ignores it then, so a key never starts a recording while a password
    /// field has focus.)
    public var pausedBySecureInput: [DictationLanguage] { all.map(\.0) }
}

/// How FreeDesk receives the dictation keys.
public enum DictationKeyPath: String, Equatable, Sendable {
    /// Carbon `RegisterEventHotKey`; needs no permission.
    case hotkey
    /// A `CGEventTap` that removes the matching key events; needs
    /// Accessibility.
    case eventTap = "event tap"
    /// Neither works (the message says why).
    case none
}

/// macOS Secure Input: while an app has it on (a password field, some
/// terminals), the dictation keys do not start a recording
/// (`DictationMachine`), and no transcript is pasted (`DictationDelivery`).
/// FreeDesk shows that in the controls tile and panel.
public enum SecureInputText {
    /// The panel line. `holder` is the name of the app that turned Secure
    /// Input on, when macOS reports it; `paused` are the hotkeys that stop
    /// working.
    public static func message(holder: String?, paused: [Hotkey]) -> String {
        let who = holder.map { " (held by \($0))" } ?? ""
        let keys = paused.map(\.symbols).joined(separator: " and ")
        return "Secure Input on\(who): \(keys) paused. The pt and en buttons still work; nothing is pasted while it is on."
    }

    /// The notice when a dictation key was pressed during Secure Input.
    public static func refused(holder: String?) -> String {
        let who = holder.map { " (held by \($0))" } ?? ""
        return "Secure Input on\(who): the dictation key did not start a recording"
    }

    /// The process id in an `IOConsoleUsers` entry's
    /// `kCGSSessionSecureInputPID` value (a number, or text from `ioreg`).
    public static func holderPid(_ value: Any?) -> Int32? {
        switch value {
        case let n as NSNumber: return n.int32Value > 0 ? n.int32Value : nil
        case let s as String: return Int32(s.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
        default: return nil
        }
    }
}
