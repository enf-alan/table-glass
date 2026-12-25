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

    /// The menus while the app is locked: nothing that reaches a database.
    static func whileLocked() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu(title: appName)
        add(app, "Hide \(appName)", #selector(NSApplication.hide(_:)), "h")
        add(app, "Quit \(appName)", #selector(NSApplication.terminate(_:)), "q")
        main.addItem(submenu(app))
        let edit = NSMenu(title: "Edit")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        main.addItem(submenu(edit))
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
        add(menu, "Check for Updates...", #selector(AppCommands.checkForUpdates(_:)))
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
        recent.delegate = RecentFilesMenu.shared
        RecentFilesMenu.shared.menuNeedsUpdate(recent)
        menu.addItem(submenu(recent))
        menu.addItem(.separator())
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
        `import`.addItem(.separator())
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
        // The item shows Space as its key, as in the reference app. The key itself is given to it by
        // the data grid, not by the menu (see `QuietSpace`), so that a space can still be typed in a field.
        add(sidebars, "Toggle Right Sidebar", #selector(AppCommands.toggleRightSidebar(_:)), " ", [])
        add(sidebars, "Toggle Bottom Sidebar", #selector(AppCommands.toggleBottomSidebar(_:)), "c", [.command, .control])
        add(sidebars, "Toggle Connection Strip", #selector(AppCommands.toggleConnectionStrip(_:)))
        sidebars.addItem(.separator())
        add(sidebars, "Toggle Query Results Pane", #selector(AppCommands.toggleQueryResultsPane(_:)), "`", [.control])
        sidebars.delegate = QuietSpace.shared
        menu.addItem(submenu(sidebars))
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
        menu.addItem(.separator())
        add(menu, "Sync database...", #selector(AppCommands.syncDatabase(_:)))
        add(menu, "Schedule Task History…", #selector(AppCommands.showTaskHistory(_:)))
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
        // The list is filled when the menu opens, for the engine of the front workspace (see `EncodingList`).
        let encodings = NSMenu(title: "View Using Encoding")
        encodings.delegate = EncodingList.shared
        EncodingList.fill(encodings, for: nil)
        menu.addItem(submenu(encodings))
        menu.addItem(.separator())
        add(menu, "Reload Workspace", #selector(AppCommands.reloadWorkspace(_:)), "r")
        add(menu, "Reload Current Tab", #selector(AppCommands.reloadCurrentTab(_:)), "r", [.command, .option])
        add(menu, "Reconnect", #selector(AppCommands.reconnect(_:)), "r", [.command, .shift])
        menu.addItem(.separator())
        add(menu, "Disconnect", #selector(AppCommands.disconnect(_:)), ".", [.command, .option])
        return menu
    }

    /// The themes, made anew every time the menu opens. The chosen theme is remembered for the
    /// connection of the front workspace, or as the standard when none is in front.
    private static func themeMenu() -> NSMenu {
        let menu = NSMenu(title: "Theme")
        menu.delegate = ThemeMenuFiller.shared
        ThemeMenuFiller.shared.menuNeedsUpdate(menu)
        return menu
    }

    /// Fills the Theme menu: themes can be added and deleted while the app runs.
    @MainActor
    private final class ThemeMenuFiller: NSObject, NSMenuDelegate {
        static let shared = ThemeMenuFiller()

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            func item(_ style: AppStyle, in menu: NSMenu) {
                add(menu, style.name, #selector(AppCommands.chooseStyle(_:))).representedObject = style.id
            }
            add(menu, "Auto", #selector(AppCommands.followSystemTheme(_:)))
            for style in AppStyle.system { item(style, in: menu) }
            for (title, styles) in [("Light Themes", AppStyle.light), ("Dark Themes", AppStyle.dark)] {
                menu.addItem(.separator())
                menu.addItem(NSMenuItem.sectionHeader(title: title))
                for style in styles { item(style, in: menu) }
            }
            let themes = ThemeStore.shared
            let more = NSMenu(title: "More themes")
            for (title, styles) in [("Custom", themes.custom)] + themes.repositories.map({ ($0.name, $0.styles) }) where !styles.isEmpty {
                let own = NSMenu(title: title)
                for style in styles { item(style, in: own) }
                more.addItem(submenu(own))
            }
            menu.addItem(.separator())
            if more.items.isEmpty {
                let none = NSMenuItem(title: "None yet", action: nil, keyEquivalent: "")
                none.isEnabled = false
                more.addItem(none)
            }
            menu.addItem(submenu(more))
            menu.addItem(.separator())
            add(menu, "Import theme from Git…", #selector(AppCommands.importThemesFromGit(_:)))
            add(menu, "Import themes from file or folder…", #selector(AppCommands.importThemesFromFiles(_:)))
            menu.addItem(.separator())
            add(menu, "Theme Settings", #selector(AppCommands.showThemeSettings(_:)))
        }
    }

    private static func navigateMenu() -> NSMenu {
        let menu = NSMenu(title: "Navigate")
        add(menu, "Open Anything", #selector(AppCommands.openAnything(_:)), "p")
        add(menu, "Jump...", #selector(AppCommands.jump(_:)), "l")
        menu.addItem(.separator())
        add(menu, "New Tab", #selector(AppCommands.newTab(_:)), "t")
        add(menu, "Close Tab", #selector(AppCommands.closeTab(_:)), "w")
        add(menu, "Close All Tabs", #selector(AppCommands.closeAllTabs(_:)))
        menu.addItem(.separator())
        add(menu, "Show Table Data", #selector(AppCommands.showTableData(_:)), "[", [.command, .control])
        add(menu, "Show Table Structure", #selector(AppCommands.showTableStructure(_:)), "]", [.command, .control])
        menu.addItem(.separator())
        add(menu, "Select Next Pane", #selector(AppCommands.selectNextPane(_:)), "]", [.command, .option])
        add(menu, "Select Previous Pane", #selector(AppCommands.selectPreviousPane(_:)), "[", [.command, .option])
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
        add(menu, "Show All Workspaces", #selector(AppCommands.showWorkspaces(_:)), "\\", [.command, .shift])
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
        menu.addItem(.separator())
        add(menu, "Report bug & feedback", #selector(AppCommands.reportBug(_:)), "?")
        menu.addItem(.separator())
        add(menu, "Enable SSH & Bash Script Log", #selector(AppCommands.toggleSetupLog(_:)))
        add(menu, "Show SSH & Bash Script Log", #selector(AppCommands.showSetupLog(_:)))
        return menu
    }
}

/// Lets a menu show Space as the key of an item without taking the key: a bare key press is never
/// the menu's, so a space can be typed in any field. The other keys of the menu work as always.
@MainActor
final class QuietSpace: NSObject, NSMenuDelegate {
    static let shared = QuietSpace()

    func menuHasKeyEquivalent(
        _ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>
    ) -> Bool {
        let held = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !held.isEmpty, let typed = event.charactersIgnoringModifiers?.lowercased() else { return false }
        for item in menu.items where !item.keyEquivalent.isEmpty && item.keyEquivalentModifierMask == held && item.keyEquivalent.lowercased() == typed {
            target.pointee = item.target as AnyObject?
            action.pointee = item.action
            return true
        }
        return false
    }
}

/// The encodings of "Connection > View Using Encoding": the lists the reference app shows, in its order,
/// for MySQL and for PostgreSQL. The first one is the normal way.
@MainActor
final class EncodingList: NSObject, NSMenuDelegate {
    static let shared = EncodingList()

    static let mysql: [[String]] = [
        ["utf8mb4 - UTF8 Full Unicode", "utf8 - UTF8 Unicode BMP", "utf32 - UTF32 Unicode", "utf16le - UTF16 Unicode little-endian", "utf16 - UTF16 Unicode"],
        ["ucs2 - UCS_2 Unicode", "macroma - Mac Roman", "latin1 - ISO Latin 1", "ascii - US ASCII"],
        ["latin2 - ISO Latin 2", "cp1250 - Windows Latin 2"],
        ["latin5 - ISO Turkish", "hebrew - ISO Hebrew", "greek - ISO Greek", "cp1256 - Windows Arabic"],
        ["cp1257 - Windows Baltic", "cp1253 - Greek ANSI (WIN1253)", "cp1251 - Windows Cyrillic"],
        ["ujis - EUC_JP Japanese", "sjis - Shift_JIS Japanese", "euckr - EUC_KR Korean", "big5 - Big5 Traditional Chinese"],
    ]

    static let postgres: [[String]] = [
        ["Default"],
        ["UTF8 - all"],
        ["EUC_TW - Traditional Chinese, Taiwanese", "EUC_KR - Korean", "EUC_JP - Japanese", "EUC_JIS_2004 - Japanese", "EUC_CN - Simplified Chinese"],
        ["ISO_8859_8 - Latin/Hebrew", "ISO_8859_7 - Latin/Greek", "ISO_8859_6 - Latin/Arabic", "ISO_8859_5 - Latin/Cyrillic"],
        ["KOI8U - Cyrillic (Ukrainian)", "KOI8R - Cyrillic (Russian)"],
        [
            "LATIN9 - LATIN1 with Euro and accents", "LATIN8 - Celtic", "LATIN7 - Baltic", "LATIN6 - Nordic", "LATIN5 - Turkish", "LATIN4 - North European",
            "LATIN3 - South European", "LATIN2 - Central European", "LATIN10 - Romanian", "LATIN1 - Western European",
        ],
        [
            "WIN866 - Cyrillic", "WIN1258 - Vietnamese", "WIN1257 - Baltic", "WIN1256 - Arabic", "WIN1255 - Hebrew", "WIN1254 - Turkish", "WIN1253 - Greek",
            "WIN1252 - Western European", "WIN1251 - Cyrillic", "WIN1250 - Central European",
        ],
    ]

    /// The list for an engine; the MySQL one where the reference app's list is not known yet.
    static func groups(for driver: Driver?) -> [[String]] {
        driver == .postgres ? postgres : mysql
    }

    static func fill(_ menu: NSMenu, for driver: Driver?, chosen: String? = nil, isEnabled: Bool = false) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        for (index, group) in groups(for: driver).enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for name in group {
                let item = menu.addItem(withTitle: name, action: #selector(AppCommands.viewUsingEncoding(_:)), keyEquivalent: "")
                item.representedObject = Self.name(of: name, for: driver)
                item.isEnabled = isEnabled && isReadable(name, for: driver)
                item.state = Self.name(of: name, for: driver) == chosen ? .on : .off
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // In the background the app has no main window: the front workspace is then the first in window order.
        let window = NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.windowController is WorkspaceWindowController }
        let front = (window?.windowController as? WorkspaceWindowController)?.model
        Self.fill(menu, for: front?.connection.driver, chosen: front?.viewEncoding, isEnabled: front?.viewsEncodings == true)
    }
}

/// Fills File > Open Recent each time it is opened.
@MainActor
final class RecentFilesMenu: NSObject, NSMenuDelegate {
    static let shared = RecentFilesMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in RecentFiles.shared.urls {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(AppCommands.openRecentFile(_:)), keyEquivalent: "")
            item.representedObject = url
            item.toolTip = url.path
            menu.addItem(item)
        }
        if !RecentFiles.shared.urls.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(AppCommands.clearRecentFiles(_:)), keyEquivalent: "")
        menu.addItem(clear)
    }
}
