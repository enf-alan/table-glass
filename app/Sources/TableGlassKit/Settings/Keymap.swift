import AppKit
import Observation
import SwiftUI

/// A key with its modifiers.
public struct Shortcut: Codable, Equatable, Hashable, Sendable {
    /// The key without modifiers: a small letter, a digit, a sign, or one of the special characters AppKit uses.
    public var key: String
    /// The raw value of the modifier flags; only ⌃ ⌥ ⇧ ⌘ are kept.
    public var modifiers: UInt

    public static let kept: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    public init(_ key: String, _ flags: NSEvent.ModifierFlags = .command) {
        self.key = key.count == 1 ? key.lowercased() : key
        self.modifiers = flags.intersection(Self.kept).rawValue
    }

    /// The shortcut a key press stands for.
    public init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        var key = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
        // Return and the keypad's Enter are one key here.
        if event.keyCode == 36 || event.keyCode == 76 { key = "\r" }
        guard !key.isEmpty else { return nil }
        self.init(key, event.modifierFlags)
    }

    public var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    static let functionKeys: ClosedRange<UInt32> = UInt32(NSF1FunctionKey)...UInt32(NSF35FunctionKey)

    public var isFunctionKey: Bool {
        guard let scalar = key.unicodeScalars.first else { return false }
        return Self.functionKeys.contains(scalar.value)
    }

    /// "⌃⌘]", "⇧⌘↩", "F5".
    public var display: String {
        var out = ""
        if flags.contains(.control) { out += "⌃" }
        if flags.contains(.option) { out += "⌥" }
        if flags.contains(.shift) { out += "⇧" }
        if flags.contains(.command) { out += "⌘" }
        return out + Self.name(of: key)
    }

    static func name(of key: String) -> String {
        guard let scalar = key.unicodeScalars.first else { return "" }
        if functionKeys.contains(scalar.value) { return "F\(scalar.value - UInt32(NSF1FunctionKey) + 1)" }
        switch Int(scalar.value) {
        case 0x0D, 0x03: return "↩"
        case 0x08, 0x7F: return "⌫"
        case 0x09, 0x19: return "⇥"
        case 0x1B: return "⎋"
        case 0x20: return "Space"
        case NSLeftArrowFunctionKey: return "←"
        case NSRightArrowFunctionKey: return "→"
        case NSUpArrowFunctionKey: return "↑"
        case NSDownArrowFunctionKey: return "↓"
        case NSDeleteFunctionKey: return "⌦"
        default: return key.uppercased()
        }
    }

    /// Why this cannot be a shortcut; `nil` when it can.
    public var refusal: String? {
        if key == "\t" || key == "\u{19}", flags.contains(.command) { return "⌘⇥ switches between apps and cannot be used." }
        if !isFunctionKey, flags.isDisjoint(with: [.command, .control]) { return "A shortcut needs ⌘ or ⌃, or is a function key." }
        return nil
    }
}

public enum KeyGroup: String, CaseIterable, Sendable {
    case navigate = "Navigate"
    case grid = "Table grid"
    case editor = "SQL Editor"
}

/// The actions whose shortcut can be changed.
public enum KeyAction: String, CaseIterable, Sendable {
    case selectNextPane, selectPreviousPane, selectNextTab, selectPreviousTab, selectNextWorkspace, selectPreviousWorkspace
    case showTableData, showTableStructure, jump
    case toggleLineComment, toggleBlockComment, increaseFontSize, decreaseFontSize, runCurrentQuery, runAllQueries

    public var group: KeyGroup {
        switch self {
        case .selectNextPane, .selectPreviousPane, .selectNextTab, .selectPreviousTab, .selectNextWorkspace, .selectPreviousWorkspace: .navigate
        case .showTableData, .showTableStructure, .jump: .grid
        case .toggleLineComment, .toggleBlockComment, .increaseFontSize, .decreaseFontSize, .runCurrentQuery, .runAllQueries: .editor
        }
    }

    public var title: String {
        switch self {
        case .selectNextPane: "Select Next Pane"
        case .selectPreviousPane: "Select Previous Pane"
        case .selectNextTab: "Select Next Tab"
        case .selectPreviousTab: "Select Previous Tab"
        case .selectNextWorkspace: "Select Next Workspace"
        case .selectPreviousWorkspace: "Select Previous Workspace"
        case .showTableData: "Show table data"
        case .showTableStructure: "Show table structure"
        case .jump: "Jump to Column or Row"
        case .toggleLineComment: "Toggle Line Comment"
        case .toggleBlockComment: "Toggle Block Comment"
        case .increaseFontSize: "Increase Font Size"
        case .decreaseFontSize: "Decrease Font Size"
        case .runCurrentQuery: "Run Current Query"
        case .runAllQueries: "Run All Queries"
        }
    }

    public var defaultShortcut: Shortcut {
        switch self {
        case .selectNextPane: Shortcut("]", [.command, .option])
        case .selectPreviousPane: Shortcut("[", [.command, .option])
        case .selectNextTab: Shortcut("]")
        case .selectPreviousTab: Shortcut("[")
        case .selectNextWorkspace: Shortcut("]", [.command, .shift])
        case .selectPreviousWorkspace: Shortcut("[", [.command, .shift])
        case .showTableData: Shortcut("[", [.command, .control])
        case .showTableStructure: Shortcut("]", [.command, .control])
        case .jump: Shortcut("l")
        case .toggleLineComment: Shortcut("/")
        case .toggleBlockComment: Shortcut("/", [.command, .option])
        case .increaseFontSize: Shortcut("=")
        case .decreaseFontSize: Shortcut("-")
        case .runCurrentQuery: Shortcut("\r")
        case .runAllQueries: Shortcut("\r", [.command, .shift])
        }
    }

    /// The menu item that carries the shortcut.
    @MainActor var selector: Selector {
        switch self {
        case .selectNextPane: #selector(AppCommands.selectNextPane(_:))
        case .selectPreviousPane: #selector(AppCommands.selectPreviousPane(_:))
        case .selectNextTab: #selector(AppCommands.selectNextTab(_:))
        case .selectPreviousTab: #selector(AppCommands.selectPreviousTab(_:))
        case .selectNextWorkspace: #selector(AppCommands.selectNextWorkspace(_:))
        case .selectPreviousWorkspace: #selector(AppCommands.selectPreviousWorkspace(_:))
        case .showTableData: #selector(AppCommands.showTableData(_:))
        case .showTableStructure: #selector(AppCommands.showTableStructure(_:))
        case .jump: #selector(AppCommands.jump(_:))
        case .toggleLineComment: #selector(AppCommands.toggleLineComment(_:))
        case .toggleBlockComment: #selector(AppCommands.toggleBlockComment(_:))
        case .increaseFontSize: #selector(AppCommands.increaseFontSize(_:))
        case .decreaseFontSize: #selector(AppCommands.decreaseFontSize(_:))
        case .runCurrentQuery: #selector(AppCommands.runCurrentQuery(_:))
        case .runAllQueries: #selector(AppCommands.runAllQueries(_:))
        }
    }
}

/// The shortcuts as the user set them, kept between launches.
@MainActor
@Observable
public final class KeymapStore {
    public static let shared = KeymapStore()
    static let key = "keymap.shortcuts"

    @ObservationIgnored private let defaults: UserDefaults
    /// What differs from the defaults: a shortcut, or an empty key for "Not Set".
    private var changed: [String: Shortcut]
    /// The shortcuts of menu items that cannot be changed, with the item's title.
    @ObservationIgnored public var fixed: () -> [(title: String, shortcut: Shortcut)] = { [] }
    /// Called after every change, to bring the menu in line.
    @ObservationIgnored public var onChange: (() -> Void)?

    /// The action whose new shortcut is being recorded.
    public private(set) var recording: KeyAction?
    public private(set) var message: String?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let data = defaults.data(forKey: Self.key) ?? Data()
        changed = (try? JSONDecoder().decode([String: Shortcut].self, from: data)) ?? [:]
    }

    private func save() {
        if changed.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(changed) {
            defaults.set(data, forKey: Self.key)
        }
        onChange?()
    }

    /// The shortcut of an action now; `nil` when it has none.
    public func shortcut(for action: KeyAction) -> Shortcut? {
        guard let own = changed[action.rawValue] else { return action.defaultShortcut }
        return own.key.isEmpty ? nil : own
    }

    public func isChanged(_ action: KeyAction) -> Bool { changed[action.rawValue] != nil }
    public var hasChanges: Bool { !changed.isEmpty }

    public func text(for action: KeyAction) -> String { shortcut(for: action)?.display ?? "Not Set" }

    /// What already uses a shortcut, other than `action`.
    public func user(of shortcut: Shortcut, except action: KeyAction) -> String? {
        if let other = KeyAction.allCases.first(where: { $0 != action && self.shortcut(for: $0) == shortcut }) { return other.title }
        return fixed().first { $0.shortcut == shortcut }.map { "the menu item \($0.title)" }
    }

    private func put(_ shortcut: Shortcut?, for action: KeyAction) {
        if shortcut == action.defaultShortcut {
            changed[action.rawValue] = nil
        } else {
            changed[action.rawValue] = shortcut ?? Shortcut("", [])
        }
        save()
    }

    /// Gives `action` a shortcut. Answers why not when it is refused.
    @discardableResult
    public func set(_ shortcut: Shortcut, for action: KeyAction) -> String? {
        if let refusal = shortcut.refusal { return refusal }
        if let other = user(of: shortcut, except: action) { return "\(shortcut.display) is used by \(other)." }
        put(shortcut, for: action)
        return nil
    }

    public func clear(_ action: KeyAction) { put(nil, for: action) }

    /// Puts one shortcut back. Answers why not when something else took its default meanwhile.
    @discardableResult
    public func reset(_ action: KeyAction) -> String? {
        if let other = user(of: action.defaultShortcut, except: action) {
            message = "\(action.defaultShortcut.display) is used by \(other) now. Change that one first."
            return message
        }
        changed[action.rawValue] = nil
        message = nil
        save()
        return nil
    }

    public func restoreDefaults() {
        changed = [:]
        recording = nil
        message = nil
        save()
    }

    // MARK: Recording

    public func startRecording(_ action: KeyAction) {
        recording = recording == action ? nil : action
        message = nil
    }

    public func stopRecording() {
        recording = nil
    }

    /// A key pressed while recording: Esc leaves, Delete clears, anything else is tried as the new shortcut.
    public func pressed(_ shortcut: Shortcut) {
        guard let action = recording else { return }
        let plain = shortcut.flags.isEmpty
        if plain, shortcut.key == "\u{1B}" {
            recording = nil
            message = nil
            return
        }
        if plain, ["\u{8}", "\u{7F}"].contains(shortcut.key) {
            clear(action)
            recording = nil
            message = nil
            return
        }
        if let problem = set(shortcut, for: action) {
            message = problem
        } else {
            recording = nil
            message = nil
        }
    }
}

extension MainMenu {
    private static func walk(_ menu: NSMenu, _ visit: (NSMenuItem) -> Void) {
        for item in menu.items {
            visit(item)
            if let submenu = item.submenu { walk(submenu, visit) }
        }
    }

    static func setKey(_ item: NSMenuItem, _ shortcut: Shortcut?) {
        guard let shortcut else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            return
        }
        // A letter with Shift is written as a capital (see `add`).
        let shifted = shortcut.flags.contains(.shift) && shortcut.key.count == 1 && shortcut.key.first?.isLetter == true
        // A bracket with Shift is written as the brace on the same key: the menu then reads ⇧⌘} as in the reference app.
        let braces = ["]": "}", "[": "{"]
        if shortcut.flags.contains(.shift), let brace = braces[shortcut.key] {
            item.keyEquivalent = brace
        } else {
            item.keyEquivalent = shifted ? shortcut.key.uppercased() : shortcut.key
        }
        item.keyEquivalentModifierMask = shortcut.flags
    }

    /// Gives the menu items of the changeable actions their shortcuts.
    static func apply(_ keymap: KeymapStore, to menu: NSMenu) {
        let actions = Dictionary(uniqueKeysWithValues: KeyAction.allCases.map { ($0.selector, $0) })
        walk(menu) { item in
            guard let selector = item.action, let action = actions[selector] else { return }
            setKey(item, keymap.shortcut(for: action))
        }
    }

    /// The shortcuts of every menu item that is not a changeable action.
    static func fixedShortcuts(in menu: NSMenu) -> [(title: String, shortcut: Shortcut)] {
        let changeable = Set(KeyAction.allCases.map(\.selector))
        var out: [(title: String, shortcut: Shortcut)] = [("New SQL Query", Shortcut("e"))]
        walk(menu) { item in
            guard !item.keyEquivalent.isEmpty, item.keyEquivalent != " ", item.action.map({ !changeable.contains($0) }) ?? false else { return }
            var flags = item.keyEquivalentModifierMask
            if item.keyEquivalent.count == 1, item.keyEquivalent.first?.isUppercase == true { flags.insert(.shift) }
            out.append((item.title, Shortcut(item.keyEquivalent, flags)))
        }
        return out
    }
}

/// Catches the keys pressed while a shortcut is recorded.
struct KeyRecorder: NSViewRepresentable {
    let isRecording: Bool
    let pressed: (Shortcut) -> Void

    final class Catcher: NSView {
        var isRecording = false
        var pressed: ((Shortcut) -> Void)?

        override var acceptsFirstResponder: Bool { isRecording }

        private func take(_ event: NSEvent) -> Bool {
            guard isRecording, let shortcut = Shortcut(event: event) else { return false }
            pressed?(shortcut)
            return true
        }

        // Keys with ⌘ or ⌃ come here before the menu sees them.
        override func performKeyEquivalent(with event: NSEvent) -> Bool { take(event) || super.performKeyEquivalent(with: event) }

        override func keyDown(with event: NSEvent) {
            if !take(event) { super.keyDown(with: event) }
        }

        // Esc reaches a view as "cancel".
        override func cancelOperation(_ sender: Any?) {
            if isRecording { pressed?(Shortcut("\u{1B}", [])) }
        }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) {
        view.pressed = pressed
        let was = view.isRecording
        view.isRecording = isRecording
        if isRecording, !was {
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        } else if !isRecording, was, view.window?.firstResponder === view {
            view.window?.makeFirstResponder(nil)
        }
    }
}

/// The Keymap pane of Preferences.
struct KeymapPane: View {
    @Bindable var keymap: KeymapStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(KeyGroup.allCases, id: \.self) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(KeyAction.allCases.filter { $0.group == group }, id: \.self) { row($0) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
            .background(KeyRecorder(isRecording: keymap.recording != nil) { keymap.pressed($0) }.frame(width: 0, height: 0))
            HStack(alignment: .top) {
                let text = keymap.message
                    ?? (keymap.recording != nil ? "Press the new keys. Esc leaves it as it is; Delete removes the shortcut." : "Click a shortcut, then press the new keys.")
                Text(text)
                    .font(.callout)
                    .foregroundStyle(keymap.message == nil ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("keymap.message", text: text)
                Spacer()
                Button("Restore Defaults") { keymap.restoreDefaults() }
                    .disabled(!keymap.hasChanges)
                    .uiID("keymap.restore")
            }
        }
        .uiID("keymap.all", text: KeyAction.allCases.map { "\($0.rawValue)=\(keymap.text(for: $0))" }.joined(separator: " "))
    }

    private func row(_ action: KeyAction) -> some View {
        let recording = keymap.recording == action
        let text = recording ? "Press keys…" : keymap.text(for: action)
        return HStack(spacing: 10) {
            Text(action.title)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { keymap.startRecording(action) } label: {
                Text(text)
                    .font(.system(.body, design: .rounded))
                    .foregroundStyle(keymap.shortcut(for: action) == nil && !recording ? Color.secondary : Color.primary)
                    .frame(width: 130)
                    .padding(.vertical, 4)
                    .background(recording ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(recording ? Color.accentColor : .clear, lineWidth: 1.5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(recording ? "Press the new keys" : "Click, then press the new keys")
            .uiID("keymap.key.\(action.rawValue)", text: "\(text)\(keymap.isChanged(action) ? " changed" : "")")
            Button { keymap.reset(action) } label: {
                Image(systemName: "arrow.uturn.backward")
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!keymap.isChanged(action))
            .opacity(keymap.isChanged(action) ? 1 : 0.25)
            .help("Reset to \(action.defaultShortcut.display)")
            .accessibilityLabel("Reset")
            .uiID("keymap.reset.\(action.rawValue)")
        }
    }
}
