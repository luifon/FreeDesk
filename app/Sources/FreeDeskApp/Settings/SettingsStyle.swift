import AppKit
import SwiftUI
import FreeDeskCore

/// Colors and type of the Settings window, from the approved mock
/// (`freedesk-template.html`, `:root` variables).
enum SettingsStyle {
    static let bg = Color(hex: 0x0a0a0a)
    static let field = Color(hex: 0x1b1b1b)
    static let line = Color(hex: 0x2a2a2a)
    static let line2 = Color(hex: 0x303030)
    static let ink = Color(hex: 0xe5e5e5)
    static let muted = Color(hex: 0xababab)
    static let faint = Color(hex: 0x707070)
    /// The app's one accent (`Theme.amber`).
    static let amber = Color(hex: 0xe6b450)
    /// The warning state color (`Theme.warn`).
    static let warn = Color(hex: 0xe6b72e)
    static let bad = Color(hex: 0xd24b3b)
    static let ok = Color(hex: 0x4d9fff)
    static let json = Color(hex: 0x9fd3a0)
    static let jsonBg = Color(hex: 0x050505)

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if NSFont(name: "JetBrains Mono", size: size) != nil {
            return .custom("JetBrains Mono", size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }

    static let body = mono(12)
    static let control = mono(11)
    static let labelWidth: CGFloat = 200
}

extension Color {
    init(hex: Int) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: 1)
    }
}

// MARK: - Pointer cursor

extension View {
    /// The pointing-hand cursor over a clickable control.
    func pointerCursor() -> some View {
        modifier(PointerCursor())
    }
}

private struct PointerCursor: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(.link)
        } else {
            content.onHover { inside in
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
    }
}

// MARK: - Buttons

/// The mock's button: dark field, 1-point border that turns amber on hover;
/// a selected button has amber text and border.
struct FDButtonStyle: ButtonStyle {
    var selected = false
    var destructive = false
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        FDButtonBody(configuration: configuration, selected: selected, destructive: destructive, fullWidth: fullWidth)
    }
}

private struct FDButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let destructive: Bool
    let fullWidth: Bool
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .font(SettingsStyle.control)
            .foregroundStyle(!enabled ? SettingsStyle.faint
                             : selected ? SettingsStyle.amber
                             : destructive && hover ? SettingsStyle.bad : SettingsStyle.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(selected ? SettingsStyle.amber.opacity(0.08) : SettingsStyle.field))
            .overlay(RoundedRectangle(cornerRadius: 5)
                .stroke(borderColor, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .pointerCursor()
    }

    private var borderColor: Color {
        guard enabled else { return SettingsStyle.line }
        if selected { return SettingsStyle.amber }
        if hover { return destructive ? SettingsStyle.bad : SettingsStyle.amber }
        return SettingsStyle.line2
    }
}

/// A small square button with an SF Symbol (remove, move).
struct IconButton: View {
    let symbol: String
    let help: String
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 12, height: 14)
        }
        .buttonStyle(FDButtonStyle(destructive: destructive))
        .help(help)
    }
}

// MARK: - Fields

/// A text field in the mock's style. The border turns amber on hover and
/// while editing; a field with a problem has a red border.
struct FDTextField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat? = nil
    var invalid = false
    /// Runs when the edit is finished: Return, or the field loses focus.
    var onCommit: (() -> Void)? = nil
    @FocusState private var focused: Bool
    @State private var hover = false

    init(_ placeholder: String = "", text: Binding<String>, width: CGFloat? = nil, invalid: Bool = false,
         onCommit: (() -> Void)? = nil) {
        self.placeholder = placeholder
        _text = text
        self.width = width
        self.invalid = invalid
        self.onCommit = onCommit
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(SettingsStyle.control)
            .foregroundStyle(SettingsStyle.ink)
            .focused($focused)
            .onSubmit { onCommit?() }
            .onChange(of: focused) { _, now in if !now { onCommit?() } }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(width: width)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: 5).fill(SettingsStyle.field))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(
                invalid ? SettingsStyle.bad : (focused || hover) ? SettingsStyle.amber : SettingsStyle.line2, lineWidth: 1))
            .onHover { hover = $0 }
    }
}

/// A whole-number field. The text is parsed on every change; the value
/// changes only while the text is a number.
struct IntField: View {
    @Binding var value: Int
    var width: CGFloat = 56
    var invalid = false
    @State private var text = ""

    var body: some View {
        FDTextField(text: $text, width: width, invalid: invalid || Int(text.trimmingCharacters(in: .whitespaces)) == nil)
            .onAppear { text = String(value) }
            .onChange(of: text) { _, new in
                if let n = Int(new.trimmingCharacters(in: .whitespaces)), n != value { value = n }
            }
            .onChange(of: value) { _, new in
                if Int(text.trimmingCharacters(in: .whitespaces)) != new { text = String(new) }
            }
    }
}

/// A command list (`["program", "arg"]`) edited as one line with shell-style
/// quoting (`CommandText`).
struct CommandField: View {
    @Binding var command: [String]
    var placeholder = "program argument…"
    var invalid = false
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            FDTextField(placeholder, text: $text, invalid: invalid || error != nil)
            if let error { FieldMessage(text: error) }
        }
        .onAppear { text = CommandText.join(command) }
        .onChange(of: text) { _, new in
            do {
                let words = try CommandText.split(new)
                error = nil
                if words != command { command = words }
            } catch {
                self.error = "\(error)"
            }
        }
        .onChange(of: command) { _, new in
            if (try? CommandText.split(text)) != new { text = CommandText.join(new) }
        }
    }
}

/// A hotkey field: the text form (`cmd+opt+1`) with its symbols, and a button
/// that records the next key press.
struct HotkeyField: View {
    @Binding var text: String
    var invalid = false
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            FDTextField("cmd+opt+1", text: $text, width: 150, invalid: invalid)
            Text((try? Hotkey.parse(text))?.symbols ?? "")
                .font(SettingsStyle.mono(12, .semibold))
                .foregroundStyle(SettingsStyle.amber)
                .frame(minWidth: 54, alignment: .leading)
            Button(recording ? "Press keys… (Esc cancels)" : "Record") { recording ? stop() : start() }
                .buttonStyle(FDButtonStyle(selected: recording))
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 0x35, flags.intersection([.command, .control, .option, .shift]).isEmpty {
                stop(); return nil
            }
            guard let key = Hotkey.keyName(forKeyCode: Int(event.keyCode)) else { return nil }
            var mods: Hotkey.Modifiers = []
            if flags.contains(.command) { mods.insert(.command) }
            if flags.contains(.control) { mods.insert(.control) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.shift) { mods.insert(.shift) }
            guard !mods.isEmpty else { return nil }
            text = Hotkey(modifiers: mods, key: key).description
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}

/// A check box with a label; the box border turns amber on hover.
struct FDCheckbox: View {
    let label: String
    @Binding var isOn: Bool
    @State private var hover = false

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3).fill(isOn ? SettingsStyle.amber.opacity(0.15) : SettingsStyle.field)
                    RoundedRectangle(cornerRadius: 3).stroke(isOn || hover ? SettingsStyle.amber : SettingsStyle.line2, lineWidth: 1)
                    if isOn {
                        Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(SettingsStyle.amber)
                    }
                }
                .frame(width: 13, height: 13)
                Text(label).font(SettingsStyle.control).foregroundStyle(SettingsStyle.ink)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .pointerCursor()
    }
}

/// A pop-up menu for a fixed set of choices, drawn like the mock's `select`.
struct FDPicker<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var width: CGFloat? = nil
    @State private var hover = false

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                Button(options[i].1) { selection = options[i].0 }
            }
        } label: {
            HStack {
                Text(options.first { $0.0 == selection }?.1 ?? "\(selection)")
                    .font(SettingsStyle.control)
                    .foregroundStyle(SettingsStyle.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8)).foregroundStyle(SettingsStyle.muted)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: 5).fill(SettingsStyle.field))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(hover ? SettingsStyle.amber : SettingsStyle.line2, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hover = $0 }
        .pointerCursor()
    }
}

/// A toggle chip (the mock's `.chips span`): amber border and text when on.
struct Chip: View {
    let label: String
    let isOn: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(SettingsStyle.control)
                .foregroundStyle(isOn ? SettingsStyle.amber : SettingsStyle.ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(isOn ? SettingsStyle.amber.opacity(0.08) : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(
                    isOn ? SettingsStyle.amber : hover ? SettingsStyle.muted : SettingsStyle.line2, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .pointerCursor()
    }
}

// MARK: - Layout pieces

/// A tab title (the mock's `h2`): amber, letter-spaced capitals.
struct TabTitle: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(SettingsStyle.mono(13, .semibold))
            .tracking(1)
            .foregroundStyle(SettingsStyle.amber)
            .padding(.bottom, 4)
    }
}

/// A section heading inside a tab (the mock's `h3`).
struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(SettingsStyle.mono(11.5, .semibold))
            .foregroundStyle(SettingsStyle.ink)
            .padding(.top, 12)
            .padding(.bottom, 2)
    }
}

/// One labelled row (the mock's `.f`): a muted label of fixed width, then the
/// control.
struct FieldRow<Content: View>: View {
    let label: String
    var issues: [ConfigIssue] = []
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 8) {
                Text(label)
                    .font(SettingsStyle.control)
                    .foregroundStyle(SettingsStyle.muted)
                    .frame(width: SettingsStyle.labelWidth, alignment: .leading)
                content()
            }
            ForEach(issues, id: \.self) { issue in
                FieldMessage(text: issue.message).padding(.leading, SettingsStyle.labelWidth + 8)
            }
        }
        .padding(.vertical, 2)
    }
}

/// A problem with one field, in red under the field.
struct FieldMessage: View {
    let text: String
    var body: some View {
        Text(text)
            .font(SettingsStyle.mono(10.5))
            .foregroundStyle(SettingsStyle.bad)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// An explanatory note (the mock's `.note`).
struct Note: View {
    let text: String
    var body: some View {
        Text(text)
            .font(SettingsStyle.mono(10.5))
            .foregroundStyle(SettingsStyle.faint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
    }
}

/// A group of items with a slightly lighter background and a border, for one
/// entry of a list (a workspace, an instance rule, a quick action).
struct Card<Content: View>: View {
    var highlighted = false
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content() }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0x141414)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(highlighted ? SettingsStyle.amber.opacity(0.6) : SettingsStyle.line, lineWidth: 1))
    }
}

/// Lays out children left to right and wraps them onto new lines.
struct WrapLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Safe list bindings

extension Binding {
    /// A binding to element `i` of a list. Reading out of range gives
    /// `fallback` (a row that SwiftUI still draws while its item is being
    /// removed); writing out of range is ignored.
    func element<E>(_ i: Int, fallback: E) -> Binding<E> where Value == [E] {
        Binding<E>(
            get: { wrappedValue.indices.contains(i) ? wrappedValue[i] : fallback },
            set: { if wrappedValue.indices.contains(i) { wrappedValue[i] = $0 } })
    }
}
