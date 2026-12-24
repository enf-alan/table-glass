import AppKit

/// The menu bar: the same menus, items, order and keys as the reference app
/// (PARITY.md, area MENU).
///
/// Left out on purpose, as the plan says: the licence item, the update check and
/// the plugin items. An item whose function is not built yet is in its place and
/// greyed out (see `AppCommands`).
@MainActor
enum MainMenu {
    static let appName = "TableGlass"

    static func make() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(toolsMenu()))
        main.addItem(submenu(connectionMenu()))
        main.addItem(submenu(themeMenu()))
        main.addItem(submenu(navigateMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = helpMenu()
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    // MARK: Building blocks

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @discardableResult
    private static func add(
        _ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0
    ) -> NSMenuItem {
        // A letter with Shift is written as a capital: AppKit takes a small letter with the Shift
        // mask for the plain shortcut too, so ⇧⌘S "Save As..." would swallow ⌘S "Commit".
        let shifted = modifiers.contains(.shift) && key.count == 1 && key.first?.isLetter == true
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: shifted ? key.uppercased() : key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        item.tag = tag
        return item
    }

    private enum Key {
        static let backspace = "\u{8}"
        static let enter = "\r"
        static let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        static let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
    }

    // MARK: Menus

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: appName)
        add(menu, "About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        menu.addItem(.separator())
        add(menu, "Preferences…", #selector(AppCommands.showPreferences(_:)), ",")
        menu.addItem(.separator())
        let services = NSMenu(title: "Services")
        menu.addItem(submenu(services))
        NSApp.servicesMenu = services
        menu.addItem(.separator())
        add(menu, "Hide \(appName)", #selector(NSApplication.hide(_:)), "h")
        add(menu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(menu, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        menu.addItem(.separator())
        add(menu, "Quit \(appName)", #selector(NSApplication.terminate(_:)), "q")
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        add(menu, "Open...", #selector(AppCommands.openFile(_:)), "o")
        let recent = NSMenu(title: "Open Recent")
        add(recent, "Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)))
        menu.addItem(submenu(recent))
        add(menu, "Save As...", #selector(AppCommands.saveAs(_:)), "s", [.command, .shift])
        menu.addItem(.separator())
        add(menu, "New Workspace", #selector(AppCommands.newWorkspace(_:)), "n")
        add(menu, "New SQL Viewer", #selector(AppCommands.newSQLViewer(_:)), "o", [.command, .shift])
        menu.addItem(.separator())
        let export = NSMenu(title: "Export")
        add(export, "Export Tables...", #selector(AppCommands.exportTables(_:)), "e", [.command, .shift])
        add(export, "Export this Table with Column Selection...", #selector(AppCommands.exportThisTable(_:)))
        menu.addItem(submenu(export))
        let `import` = NSMenu(title: "Import")
        add(`import`, "From CSV...", #selector(AppCommands.importCSV(_:)))
        add(`import`, "From JSON...", #selector(AppCommands.importJSON(_:)))
        add(`import`, "From SQL Dump...", #selector(AppCommands.importSQLDump(_:)))
        menu.addItem(submenu(`import`))
        menu.addItem(.separator())
        add(menu, "Close", #selector(NSWindow.performClose(_:)))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        add(menu, "Undo", Selector(("undo:")), "z")
        add(menu, "Redo", Selector(("redo:")), "z", [.command, .shift])
        menu.addItem(.separator())
        add(menu, "Commit", #selector(AppCommands.commitChanges(_:)), "s")
        add(menu, "Discard", #selector(AppCommands.discardChanges(_:)), Key.backspace, [.command, .shift])
        add(menu, "Preview", #selector(AppCommands.previewChanges(_:)), "p", [.command, .shift])
        menu.addItem(.separator())
        add(menu, "Add Row", #selector(AppCommands.addRow(_:)), "i")
        add(menu, "Duplicate Rows", #selector(AppCommands.duplicateRows(_:)), "d")
        menu.addItem(.separator())
        add(menu, "Cut", #selector(NSText.cut(_:)), "x")
        add(menu, "Copy", #selector(NSText.copy(_:)), "c")
        add(menu, "Copy Selected Cells", #selector(AppCommands.copySelectedCells(_:)), "c", [.command, .shift])
        add(menu, "Paste", #selector(NSText.paste(_:)), "v")
        add(menu, "Paste to Selected Cells", #selector(AppCommands.pasteToSelectedCells(_:)), "v", [.command, .shift])
        add(menu, "Select Word", #selector(AppCommands.selectCurrentWord(_:)))
        add(menu, "Select all Words", #selector(AppCommands.selectAllWords(_:)), "g", [.command, .control])
        add(menu, "Delete", #selector(AppCommands.deleteSelection(_:)), Key.backspace)
        add(menu, "Select All", #selector(NSText.selectAll(_:)), "a")
        menu.addItem(.separator())
        add(menu, "Toggle Line Comment", #selector(AppCommands.toggleLineComment(_:)), "/")
        add(menu, "Toggle Block Comment", #selector(AppCommands.toggleBlockComment(_:)), "/", [.command, .option])
        menu.addItem(.separator())
        add(menu, "Increase Font Size", #selector(AppCommands.increaseFontSize(_:)), "=")
        add(menu, "Decrease Font Size", #selector(AppCommands.decreaseFontSize(_:)), "-")
        menu.addItem(.separator())

        let find = NSMenu(title: "Find")
        let finder = #selector(NSResponder.performTextFinderAction(_:))
        add(find, "Find…", finder, "f", tag: NSTextFinder.Action.showFindInterface.rawValue)
        add(find, "Find and Replace…", finder, "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue)
        add(find, "Find Next", finder, "g", tag: NSTextFinder.Action.nextMatch.rawValue)
        add(find, "Find Previous", finder, "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue)
        add(find, "Use Selection for Find", finder, tag: NSTextFinder.Action.setSearchString.rawValue)
        add(find, "Jump to Selection", #selector(NSResponder.centerSelectionInVisibleArea(_:)), "j")
        find.addItem(.separator())
        add(find, "Find Items in left sidebar...", #selector(AppCommands.findItemsInSidebar(_:)), "f", [.command, .shift])
        menu.addItem(submenu(find))

        let transformations = NSMenu(title: "Transformations")
        add(transformations, "Make Upper Case", #selector(NSResponder.uppercaseWord(_:)))
        add(transformations, "Make Lower Case", #selector(NSResponder.lowercaseWord(_:)))
        add(transformations, "Capitalize", #selector(NSResponder.capitalizeWord(_:)))
        menu.addItem(submenu(transformations))

        let speech = NSMenu(title: "Speech")
        add(speech, "Start Speaking", #selector(NSTextView.startSpeaking(_:)))
        add(speech, "Stop Speaking", #selector(NSTextView.stopSpeaking(_:)))
        menu.addItem(submenu(speech))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        let sidebars = NSMenu(title: "Toggle sidebars")
        add(sidebars, "Toggle Left Sidebar", #selector(AppCommands.toggleLeftSidebar(_:)), "0")
        // The reference app shows Space as this item's key. Space is given to it by
        // the data grid, not by the menu, so that a space can still be typed in a field.
        add(sidebars, "Toggle Right Sidebar", #selector(AppCommands.toggleRightSidebar(_:)))
        add(sidebars, "Toggle Bottom Sidebar", #selector(AppCommands.toggleBottomSidebar(_:)), "c", [.command, .control])
        add(sidebars, "Toggle Query Results Pane", #selector(AppCommands.toggleQueryResultsPane(_:)), "`", [.control])
        menu.addItem(submenu(sidebars))
        menu.addItem(.separator())
        add(menu, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        return menu
    }

    private static func toolsMenu() -> NSMenu {
        let menu = NSMenu(title: "Tools")
        add(menu, "Process List", #selector(AppCommands.showProcessList(_:)), ".")
        add(menu, "Show Diagram", #selector(AppCommands.showDiagram(_:)))
        add(menu, "Show Metrics Board", #selector(AppCommands.showMetricsBoard(_:)))
        add(menu, "User Management", #selector(AppCommands.showUserManagement(_:)))
        menu.addItem(.separator())
        add(menu, "Search in Database...", #selector(AppCommands.searchInDatabase(_:)))
        add(menu, "Sync database...", #selector(AppCommands.syncDatabase(_:)))
        menu.addItem(.separator())
        add(menu, "Backup database (Legacy)...", #selector(AppCommands.backupDatabase(_:)))
        add(menu, "Restore database (Legacy)...", #selector(AppCommands.restoreDatabase(_:)))
        return menu
    }

    private static func connectionMenu() -> NSMenu {
        let menu = NSMenu(title: "Connection")
        add(menu, "New...", #selector(AppCommands.newConnection(_:)))
        add(menu, "Edit...", #selector(AppCommands.editConnection(_:)))
        menu.addItem(.separator())
        add(menu, "Open a Database...", #selector(AppCommands.openDatabase(_:)), "k")
        add(menu, "Open a Connection...", #selector(AppCommands.openConnection(_:)), "k", [.command, .shift])
        menu.addItem(.separator())
        add(menu, "Run Current Query", #selector(AppCommands.runCurrentQuery(_:)), Key.enter)
        add(menu, "Run All Queries", #selector(AppCommands.runAllQueries(_:)), Key.enter, [.command, .shift])
        menu.addItem(.separator())
        menu.addItem(submenu(NSMenu(title: "View Using Encoding")))
        menu.addItem(.separator())
        add(menu, "Reload Workspace", #selector(AppCommands.reloadWorkspace(_:)), "r")
        add(menu, "Reload Current Tab", #selector(AppCommands.reloadCurrentTab(_:)), "r", [.command, .option])
        add(menu, "Reconnect", #selector(AppCommands.reconnect(_:)), "r", [.command, .shift])
        add(menu, "Disconnect", #selector(AppCommands.disconnect(_:)), ".", [.command, .option])
        return menu
    }

    /// The ten styles, light ones first. The chosen style is remembered for the
    /// connection of the front workspace, or as the standard when none is in front.
    private static func themeMenu() -> NSMenu {
        let menu = NSMenu(title: "Theme")
        for (index, group) in [AppStyle.light, AppStyle.dark].enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            let header = NSMenuItem.sectionHeader(title: index == 0 ? "Light" : "Dark")
            menu.addItem(header)
            for style in group {
                let item = add(menu, style.name, #selector(AppCommands.chooseStyle(_:)))
                item.representedObject = style.id
            }
        }
        menu.addItem(.separator())
        add(menu, "Theme Settings", #selector(AppCommands.showThemeSettings(_:)))
        return menu
    }

    private static func navigateMenu() -> NSMenu {
        let menu = NSMenu(title: "Navigate")
        add(menu, "Open Anything", #selector(AppCommands.openAnything(_:)), "p")
        add(menu, "Jump...", #selector(AppCommands.jump(_:)), "l")
        menu.addItem(.separator())
        add(menu, "New Tab", #selector(AppCommands.newTab(_:)), "t")
        add(menu, "Close Tab", #selector(AppCommands.closeTab(_:)), "w")
        menu.addItem(.separator())
        add(menu, "Show Table Data", #selector(AppCommands.showTableData(_:)), "[", [.command, .control])
        add(menu, "Show Table Structure", #selector(AppCommands.showTableStructure(_:)), "]", [.command, .control])
        menu.addItem(.separator())
        add(menu, "Select Next Pane", #selector(AppCommands.selectNextPane(_:)), "]", [.command, .option])
        add(menu, "Select Previous Pane", #selector(AppCommands.selectPreviousPane(_:)), "[", [.command, .option])
        menu.addItem(.separator())
        add(menu, "Go Back", #selector(AppCommands.goBack(_:)), Key.left, [.command, .control])
        add(menu, "Go Forward", #selector(AppCommands.goForward(_:)), Key.right, [.command, .control])
        menu.addItem(.separator())
        add(menu, "Select Next Tab", #selector(AppCommands.selectNextTab(_:)), "]")
        add(menu, "Select Previous Tab", #selector(AppCommands.selectPreviousTab(_:)), "[")
        let byIndex = NSMenu(title: "Select Tab at Index")
        for number in 1...9 {
            add(byIndex, "Tab \(number)", #selector(AppCommands.selectTabAtIndex(_:)), "\(number)", tag: number)
        }
        menu.addItem(submenu(byIndex))
        menu.addItem(.separator())
        add(menu, "Select Next Workspace", #selector(AppCommands.selectNextWorkspace(_:)), "]", [.command, .shift])
        add(menu, "Select Previous Workspace", #selector(AppCommands.selectPreviousWorkspace(_:)), "[", [.command, .shift])
        menu.addItem(.separator())
        add(menu, "Split Pane Right", #selector(AppCommands.splitPaneRight(_:)), "d", [.command, .shift])
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        add(menu, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(menu, "Zoom", #selector(NSWindow.performZoom(_:)))
        menu.addItem(.separator())
        add(menu, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        return menu
    }

    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        add(menu, "Changelogs", #selector(AppCommands.openChangelogs(_:)))
        add(menu, "Report bug & feedback", #selector(AppCommands.reportBug(_:)), "?")
        return menu
    }
}
