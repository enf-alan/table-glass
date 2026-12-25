import AppKit

/// Every command of the menu bar and the toolbar that is the app's own.
///
/// A menu or toolbar item names one of these as its action and has no target, so
/// the command goes to whatever in front can carry it out (the window, then the
/// app). An item whose command nothing in front implements is greyed out by
/// AppKit: that is how a function that is not built yet, or does not apply to the
/// front window, shows as unavailable.
@objc protocol AppCommands {
    // File
    func openFile(_ sender: Any?)
    func saveAs(_ sender: Any?)
    func openRecentFile(_ sender: Any?)
    func clearRecentFiles(_ sender: Any?)
    func newWorkspace(_ sender: Any?)
    func newSQLViewer(_ sender: Any?)
    func exportTables(_ sender: Any?)
    func exportThisTable(_ sender: Any?)
    func importCSV(_ sender: Any?)
    func importJSON(_ sender: Any?)
    func importSQLDump(_ sender: Any?)

    // Edit
    func commitChanges(_ sender: Any?)
    func discardChanges(_ sender: Any?)
    func previewChanges(_ sender: Any?)
    func addRow(_ sender: Any?)
    func duplicateRows(_ sender: Any?)
    func copySelectedCells(_ sender: Any?)
    func pasteToSelectedCells(_ sender: Any?)
    func selectCurrentWord(_ sender: Any?)
    func selectAllWords(_ sender: Any?)
    func deleteSelection(_ sender: Any?)
    func beautifyQuery(_ sender: Any?)
    func uglifyQuery(_ sender: Any?)
    func toggleLineComment(_ sender: Any?)
    func toggleBlockComment(_ sender: Any?)
    func increaseFontSize(_ sender: Any?)
    func decreaseFontSize(_ sender: Any?)
    func findItemsInSidebar(_ sender: Any?)

    // View
    func toggleLeftSidebar(_ sender: Any?)
    func toggleRightSidebar(_ sender: Any?)
    func toggleBottomSidebar(_ sender: Any?)
    func toggleConnectionStrip(_ sender: Any?)
    func toggleQueryResultsPane(_ sender: Any?)

    // Tools
    func showProcessList(_ sender: Any?)
    func showDiagram(_ sender: Any?)
    func showMetricsBoard(_ sender: Any?)
    func showUserManagement(_ sender: Any?)
    func searchInDatabase(_ sender: Any?)
    func syncDatabase(_ sender: Any?)
    func showTaskHistory(_ sender: Any?)
    func showMCPServer(_ sender: Any?)
    func showMCPActivity(_ sender: Any?)
    func backupDatabase(_ sender: Any?)
    func restoreDatabase(_ sender: Any?)

    // Connection
    func newConnection(_ sender: Any?)
    func editConnection(_ sender: Any?)
    func openDatabase(_ sender: Any?)
    func openConnection(_ sender: Any?)
    func runCurrentQuery(_ sender: Any?)
    func runAllQueries(_ sender: Any?)
    func reloadWorkspace(_ sender: Any?)
    func reloadCurrentTab(_ sender: Any?)
    func toggleFilterBar(_ sender: Any?)
    func reconnect(_ sender: Any?)
    func disconnect(_ sender: Any?)
    func viewUsingEncoding(_ sender: Any?)

    // Theme
    func chooseStyle(_ sender: Any?)
    func followSystemTheme(_ sender: Any?)
    func importThemesFromGit(_ sender: Any?)
    func importThemesFromFiles(_ sender: Any?)
    func showThemeSettings(_ sender: Any?)
    func showKeymapSettings(_ sender: Any?)

    // Navigate
    func openAnything(_ sender: Any?)
    func jump(_ sender: Any?)
    func newTab(_ sender: Any?)
    func closeTab(_ sender: Any?)
    func closeAllTabs(_ sender: Any?)
    func showTableData(_ sender: Any?)
    func showTableStructure(_ sender: Any?)
    func selectNextPane(_ sender: Any?)
    func selectPreviousPane(_ sender: Any?)
    func goBack(_ sender: Any?)
    func goForward(_ sender: Any?)
    func selectNextTab(_ sender: Any?)
    func selectPreviousTab(_ sender: Any?)
    func selectTabAtIndex(_ sender: Any?)
    func selectNextWorkspace(_ sender: Any?)
    func selectPreviousWorkspace(_ sender: Any?)
    func showWorkspaces(_ sender: Any?)
    func splitPaneRight(_ sender: Any?)

    // Toolbar only
    func newQueryTab(_ sender: Any?)
    func chooseSafeMode(_ sender: Any?)
    func showNotifications(_ sender: Any?)
    func showConnectionInfo(_ sender: Any?)

    // Application and Help
    func showPreferences(_ sender: Any?)
    func checkForUpdates(_ sender: Any?)
    func openChangelogs(_ sender: Any?)
    func reportBug(_ sender: Any?)
    func toggleSetupLog(_ sender: Any?)
    func showSetupLog(_ sender: Any?)
}
