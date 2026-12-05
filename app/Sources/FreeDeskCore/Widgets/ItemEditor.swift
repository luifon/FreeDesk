import CoreGraphics
import Foundation

/// An inline editor that a list item's button opens (version 1.3), for
/// example the "Do on" and "Deadline" dates of a task. A click on the button
/// shows the fields inside the item's card with Save and Cancel. Save runs
/// the button's action from `config.json` with each field's value in its
/// `{field:<key>}` placeholder; Cancel closes the editor and changes nothing.
public struct ItemEditor: Equatable, Sendable {
    public struct Field: Equatable, Sendable {
        public enum Kind: String, CaseIterable, Sendable {
            /// A day, written `YYYY-MM-DD`. The field can be empty.
            case date
        }

        /// The name in the `{field:<key>}` placeholder.
        public var key: String
        /// The text before the input, for example "Deadline".
        public var label: String
        public var kind: Kind
        /// The value when the editor opens; `nil` when the field is empty.
        public var value: String?

        public init(key: String, label: String, kind: Kind = .date, value: String? = nil) {
            self.key = key
            self.label = label
            self.kind = kind
            self.value = value
        }
    }

    public var fields: [Field]

    public init(fields: [Field]) { self.fields = fields }

    public static let maxFields = 4
    public static let maxKeyLength = 32

    /// A key has 1 to 32 characters from `A-Z a-z 0-9 _ -`.
    public static func isValidKey(_ key: String) -> Bool {
        guard !key.isEmpty, key.count <= maxKeyLength else { return false }
        return key.unicodeScalars.allSatisfy { s in
            (s >= "a" && s <= "z") || (s >= "A" && s <= "Z") || (s >= "0" && s <= "9") || s == "_" || s == "-"
        }
    }
}

/// A day as `YYYY-MM-DD` (the value of a `date` field).
public enum ItemEditDay {
    /// The year, month and day of `s`; `nil` unless `s` is exactly
    /// `YYYY-MM-DD` and names a day that exists.
    public static func parse(_ s: String) -> (year: Int, month: Int, day: Int)? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), d >= 1 else { return nil }
        let days = [31, isLeap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
        return d <= days ? (y, m, d) : nil
    }

    private static func isLeap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }

    public static func string(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// Noon of the day in `calendar` (noon: a daylight-saving change never
    /// moves it to another day).
    public static func date(_ s: String, calendar: Calendar) -> Date? {
        guard let p = parse(s) else { return nil }
        return calendar.date(from: DateComponents(year: p.year, month: p.month, day: p.day, hour: 12))
    }

    /// The day that contains `date` in `calendar`.
    public static func string(from date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return string(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }
}

/// An open editor: the item and button it belongs to, the item's version
/// when it opened, and the values the person set so far.
public struct ItemEditSession: Equatable, Sendable {
    public let itemId: String
    public let action: WidgetItemAction
    /// The item's `version` when the editor opened. Save passes this version,
    /// so a producer that checks versions refuses the edit when the item
    /// changed meanwhile.
    public let version: String?
    public let fields: [ItemEditor.Field]
    /// The value of each field by key; `nil` is an empty field.
    public private(set) var values: [String: String?]

    /// `nil` when `action` has no editor.
    public init?(item: ListPanel.Item, action: WidgetItemAction) {
        guard let editor = action.edit else { return nil }
        itemId = item.id
        self.action = action
        version = item.version
        fields = editor.fields
        var v: [String: String?] = [:]
        for f in editor.fields { v[f.key] = .some(f.value) }
        values = v
    }

    public func value(_ key: String) -> String? { values[key] ?? nil }

    /// Sets a field. A value that is not a valid day is ignored.
    public mutating func set(_ key: String, _ value: String?) {
        guard values[key] != nil else { return }
        if let value, ItemEditDay.parse(value) == nil { return }
        values[key] = .some(value)
    }

    /// True when a value differs from the value the editor opened with.
    public var changed: Bool { fields.contains { value($0.key) != $0.value } }

    /// What Save passes to the action: each key's value, or an empty string
    /// for an empty field.
    public var arguments: [String: String] {
        var out: [String: String] = [:]
        for f in fields { out[f.key] = value(f.key) ?? "" }
        return out
    }

    /// The item to run the action for: the current item with the version the
    /// editor opened with.
    public func item(from current: ListPanel.Item) -> ListPanel.Item {
        var i = current
        i.version = version
        return i
    }

    /// What happens to an open editor when new data for the panel arrives:
    /// it stays open while its item is listed with the same version, and
    /// closes when the item left the list or changed (the card then shows
    /// the item's new values).
    public func survives(_ panel: ListPanel) -> Bool {
        guard let item = panel.allItems.first(where: { $0.id == itemId }) else { return false }
        return item.version == version
    }
}

/// The geometry of an open inline editor (coordinates relative to the
/// editor's area, y grows downward). One line per field: the label, the date
/// input (or "none" for an empty field), and a "Clear" button ("Set" for an
/// empty field). Below the fields, Save and Cancel at the right.
public struct ItemEditorLayout: Equatable, Sendable {
    public enum Metrics {
        /// Space between the line above (the card's info line) and the first field.
        public static let padTop: CGFloat = 8
        public static let fieldLine: CGFloat = 26
        public static let inputH: CGFloat = 22
        public static let inputW: CGFloat = 132
        public static let buttonH: CGFloat = 20
        public static let buttonPadX: CGFloat = 7
        public static let gap: CGFloat = 8
        /// Space between the last field and Save / Cancel.
        public static let buttonsGap: CGFloat = 6
    }

    public struct FieldRects: Equatable, Sendable {
        public var label: CGRect
        public var input: CGRect
        /// "Clear", or "Set" when the field is empty.
        public var toggle: CGRect
    }

    public var height: CGFloat
    public var fields: [FieldRects]
    public var save: CGRect
    public var cancel: CGRect

    public static let saveLabel = "Save"
    public static let cancelLabel = "Cancel"
    public static let clearLabel = "Clear"
    public static let setLabel = "Set"
    public static let emptyText = "none"

    /// The layout for `labels` (one per field) in `width`. `measure` gives
    /// the width of a label (`.meta`) or a button text (`.button`).
    public static func layout(labels: [String], width: CGFloat, measure m: ListCardLayout.Measure) -> ItemEditorLayout {
        let labelW = ceil(labels.map { m.width($0, .meta) }.max() ?? 0)
        let toggleW = ceil(max(m.width(clearLabel, .button), m.width(setLabel, .button))) + Metrics.buttonPadX * 2
        var y = Metrics.padTop
        var fields: [FieldRects] = []
        for _ in labels {
            let mid = y + Metrics.fieldLine / 2
            let label = CGRect(x: 0, y: y, width: labelW, height: Metrics.fieldLine)
            let inputX = labelW + Metrics.gap
            let input = CGRect(x: inputX, y: mid - Metrics.inputH / 2, width: Metrics.inputW, height: Metrics.inputH)
            let toggle = CGRect(x: input.maxX + Metrics.gap, y: mid - Metrics.buttonH / 2, width: toggleW, height: Metrics.buttonH)
            fields.append(FieldRects(label: label, input: input, toggle: toggle))
            y += Metrics.fieldLine
        }
        y += Metrics.buttonsGap
        let saveW = ceil(m.width(saveLabel, .button)) + Metrics.buttonPadX * 2
        let cancelW = ceil(m.width(cancelLabel, .button)) + Metrics.buttonPadX * 2
        let cancel = CGRect(x: width - cancelW, y: y, width: cancelW, height: Metrics.buttonH)
        let save = CGRect(x: cancel.minX - Metrics.gap / 2 - saveW, y: y, width: saveW, height: Metrics.buttonH)
        y += Metrics.buttonH
        return ItemEditorLayout(height: y, fields: fields, save: save, cancel: cancel)
    }
}
