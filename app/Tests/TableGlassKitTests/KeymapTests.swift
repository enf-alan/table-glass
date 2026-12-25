import AppKit
import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("Keymap")
struct KeymapTests {
    private func store() -> (KeymapStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: testSuite("keymap-tests-\(UUID().uuidString)"))!
        let store = KeymapStore(defaults: defaults)
        store.fixed = { [("Commit", Shortcut("s")), ("Save As...", Shortcut("s", [.command, .shift]))] }
        return (store, defaults)
    }

    @Test("A shortcut is shown with its signs, and only ⌘, ⌃ or a function key makes one")
    func shortcuts() {
        #expect(Shortcut("]", [.command, .control]).display == "⌃⌘]")
        #expect(Shortcut("\r", [.command, .shift]).display == "⇧⌘↩")
        #expect(Shortcut("L").display == "⌘L" && Shortcut("L") == Shortcut("l"))
        let f5 = Shortcut(String(UnicodeScalar(NSF5FunctionKey)!), [])
        #expect(f5.display == "F5" && f5.refusal == nil)
        #expect(Shortcut("a", [.option]).refusal == "A shortcut needs ⌘ or ⌃, or is a function key.")
        #expect(Shortcut("a", []).refusal != nil)
        #expect(Shortcut("\t", [.command]).refusal?.contains("switches between apps") == true)
        #expect(Shortcut("a", [.control]).refusal == nil)
        // Caps lock and the like are not part of a shortcut.
        #expect(Shortcut("a", [.command, .capsLock]) == Shortcut("a"))
    }

    @Test("Fifteen actions in three groups, each with its own default")
    func actions() {
        #expect(KeyAction.allCases.count == 15)
        #expect(KeyAction.allCases.filter { $0.group == .navigate }.count == 6)
        #expect(KeyAction.allCases.filter { $0.group == .grid }.map(\.title) == ["Show table data", "Show table structure", "Jump to Column or Row"])
        #expect(KeyAction.allCases.filter { $0.group == .editor }.count == 6)
        #expect(Set(KeyAction.allCases.map(\.defaultShortcut)).count == 15)
        #expect(Set(KeyAction.allCases.map(\.selector)).count == 15)
    }

    @Test("A new shortcut is kept between launches; one that is taken is refused and the user is named")
    func changing() {
        let (store, defaults) = store()
        var applied = 0
        store.onChange = { applied += 1 }
        #expect(store.text(for: .jump) == "⌘L" && !store.hasChanges)
        #expect(store.set(Shortcut("j", [.command, .control]), for: .jump) == nil)
        #expect(store.text(for: .jump) == "⌃⌘J" && store.isChanged(.jump) && applied == 1)
        #expect(KeymapStore(defaults: defaults).text(for: .jump) == "⌃⌘J")
        #expect(store.set(Shortcut("]"), for: .jump) == "⌘] is used by Select Next Tab.")
        #expect(store.set(Shortcut("s"), for: .jump) == "⌘S is used by the menu item Commit.")
        #expect(store.set(Shortcut("s", [.command, .shift]), for: .jump) == "⇧⌘S is used by the menu item Save As....")
        #expect(store.set(Shortcut("x", [.option]), for: .jump)?.contains("needs ⌘ or ⌃") == true)
        #expect(store.text(for: .jump) == "⌃⌘J" && applied == 1)
        // The default of an action that moved away is free for another.
        #expect(store.set(Shortcut("l"), for: .selectNextTab) == nil)
        #expect(store.reset(.jump) == "⌘L is used by Select Next Tab now. Change that one first.")
        #expect(store.reset(.selectNextTab) == nil && store.reset(.jump) == nil)
        #expect(!store.hasChanges && defaults.data(forKey: KeymapStore.key) == nil)
        // Setting the default again is not a change.
        #expect(store.set(Shortcut("l"), for: .jump) == nil && !store.isChanged(.jump))
    }

    @Test("Recording: keys set it, a refused one keeps recording, Delete clears, Esc leaves it")
    func recording() {
        let (store, defaults) = store()
        store.pressed(Shortcut("k", [.command, .control]))
        #expect(!store.hasChanges)
        store.startRecording(.runAllQueries)
        #expect(store.recording == .runAllQueries)
        store.pressed(Shortcut("s"))
        #expect(store.recording == .runAllQueries && store.message == "⌘S is used by the menu item Commit.")
        store.pressed(Shortcut("\r", [.control]))
        #expect(store.recording == nil && store.message == nil && store.text(for: .runAllQueries) == "⌃↩")
        store.startRecording(.runAllQueries)
        store.pressed(Shortcut("\u{1B}", []))
        #expect(store.recording == nil && store.text(for: .runAllQueries) == "⌃↩")
        store.startRecording(.runCurrentQuery)
        store.pressed(Shortcut("\u{7F}", []))
        #expect(store.recording == nil && store.shortcut(for: .runCurrentQuery) == nil && store.text(for: .runCurrentQuery) == "Not Set")
        #expect(KeymapStore(defaults: defaults).shortcut(for: .runCurrentQuery) == nil)
        // A second click on the same shortcut stops recording.
        store.startRecording(.jump)
        store.startRecording(.jump)
        #expect(store.recording == nil)
        store.restoreDefaults()
        #expect(store.text(for: .runCurrentQuery) == "⌘↩" && store.text(for: .runAllQueries) == "⇧⌘↩" && !store.hasChanges)
    }

    @Test("The menu follows the keymap, and its other items are the taken shortcuts")
    func menu() {
        let (store, _) = store()
        // The menu is built for the running app.
        _ = NSApplication.shared
        let menu = MainMenu.make()
        func item(_ action: KeyAction) -> NSMenuItem? {
            var found: NSMenuItem?
            func look(_ menu: NSMenu) {
                for item in menu.items {
                    if item.action == action.selector { found = item }
                    if let submenu = item.submenu { look(submenu) }
                }
            }
            look(menu)
            return found
        }
        // Out of the box the menu and the keymap agree.
        for action in KeyAction.allCases {
            guard let item = item(action) else { Issue.record("no menu item for \(action)"); continue }
            var flags = item.keyEquivalentModifierMask
            if item.keyEquivalent.first?.isUppercase == true { flags.insert(.shift) }
            #expect(Shortcut(item.keyEquivalent, flags) == action.defaultShortcut, "\(action)")
        }
        store.set(Shortcut("j", [.command, .shift]), for: .jump)
        store.clear(.toggleLineComment)
        MainMenu.apply(store, to: menu)
        #expect(item(.jump)?.keyEquivalent == "J" && item(.jump)?.keyEquivalentModifierMask == [.command, .shift])
        #expect(item(.toggleLineComment)?.keyEquivalent == "")
        let fixed = MainMenu.fixedShortcuts(in: menu)
        #expect(fixed.contains { $0.title == "Commit" && $0.shortcut == Shortcut("s") })
        #expect(fixed.contains { $0.title == "Save As..." && $0.shortcut == Shortcut("s", [.command, .shift]) })
        #expect(!fixed.contains { $0.title == "Jump..." })
    }

    @Test("Preferences has the Keymap pane, and a search for an action leads to it")
    func pane() {
        let model = SettingsModel()
        #expect(SettingsPane.allCases.map(\.rawValue) == ["General", "Table", "Editor", "Fonts & Themes", "Security", "Connections", "Keymap", "AI Agent", "MCP", "About"])
        model.search = "block comment"
        #expect(model.items == [.shortcuts])
        model.search = "shortcut"
        #expect(model.items.contains(.shortcuts))
    }

    @Test("The menu bar follows the reference app: Space on the right sidebar, braces on the workspace keys, the encoding lists")
    @MainActor func menuBar() {
        _ = NSApplication.shared
        let menu = MainMenu.make()
        MainMenu.apply(KeymapStore(defaults: UserDefaults(suiteName: testSuite("menu-\(UUID().uuidString)"))!), to: menu)
        func item(_ path: String...) -> NSMenuItem? {
            var items = menu.items
            var found: NSMenuItem?
            for title in path {
                found = items.first { $0.title == title }
                items = found?.submenu?.items ?? []
            }
            return found
        }
        let right = item("View", "Toggle sidebars", "Toggle Right Sidebar")
        #expect(right?.keyEquivalent == " " && right?.keyEquivalentModifierMask == [])
        #expect(item("Navigate", "Select Next Workspace")?.keyEquivalent == "}")
        #expect(item("Navigate", "Select Previous Workspace")?.keyEquivalent == "{")
        #expect(item("Navigate", "Select Next Tab")?.keyEquivalent == "]")
        #expect(item("Help", "Report bug & feedback")?.keyEquivalent == "?")
        // Space is shown but is not a fixed key of the menu, so it does not block the keymap.
        #expect(!MainMenu.fixedShortcuts(in: menu).contains { $0.shortcut.key == " " })
        let encodings = item("Connection", "View Using Encoding")?.submenu
        #expect(encodings?.items.first?.title == "utf8mb4 - UTF8 Full Unicode" && encodings?.items.first?.state == .on)
        EncodingList.fill(encodings!, for: .postgres)
        #expect(encodings?.items.first?.title == "Default" && encodings?.items.filter { !$0.isSeparatorItem }.count == 33)
        #expect(encodings?.items.allSatisfy { !$0.isEnabled || $0.isSeparatorItem } == true)
        let titles = item("Tools")?.submenu?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
        #expect(titles.suffix(6) == ["Search in Database...", "-", "Sync database...", "Schedule Task History…", "Backup database (Legacy)...", "Restore database (Legacy)..."])
    }
}
