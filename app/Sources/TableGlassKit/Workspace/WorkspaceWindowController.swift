import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A main window: one or more open workspaces, one of them in front.
@MainActor
final class WorkspaceWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    let workspaces: WindowWorkspaces
    /// The workspace in front.
    var model: WorkspaceModel { workspaces.current }
    private let appearanceStore: AppearanceStore
    private var tasksPopover: NSPopover?
    private var appearanceObservation: NSKeyValueObservation?
    private var infoPopover: NSPopover?

    /// Called when the window has closed, so that its owner can let go of it.
    var onClose: (WorkspaceWindowController) -> Void = { _ in }
    /// Opens the connection form for this window's connection.
    var onEditConnection: (UUID) -> Void = { _ in }
    /// Opens a connection from the sheet of ⇧⌘K; returns why it could not.
    var onOpenConnection: ((SavedConnection, ConnectionPickerModel.Place, WorkspaceWindowController) async -> String?)?
    /// Gives a workspace that left this window a window of its own.
    var onMoveOut: (WorkspaceModel, NSRect?) -> Void = { _, _ in }
    /// The saved connections, for the sheet.
    var connections: () -> ConnectionStore? = { nil }
    /// The colour of a tag, by its name.
    var tagColor: (String) -> HexColor? = { _ in nil }

    init(model: WorkspaceModel, appearanceStore: AppearanceStore) {
        workspaces = WindowWorkspaces(model)
        self.appearanceStore = appearanceStore

        let window = WorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = model.windowTitle
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.prepareForGlass()
        // The window is moved by its toolbar. Dragging in the content must stay free
        // for selecting text and rows.
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 760 + WorkspaceStrip.width + 1, height: 440)
        window.center()
        window.setFrameAutosaveName("WorkspaceWindow")
        window.tabbingMode = .disallowed
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debug.floatingWindows") {
            window.level = .floating
        }
        #endif

        super.init(window: window)
        window.delegate = self
        // The frame the window has now is the remembered one; the content may not change it.
        let frame = window.frame
        window.contentView = NSHostingView(rootView: WorkspaceShell(
            window: workspaces, appearance: appearanceStore, settings: model.settings ?? .shared,
            actions: StripActions(
                close: { [weak self] in self?.close($0) },
                closeOthers: { [weak self] in self?.closeOthers(than: $0) },
                moveOut: { [weak self] in self?.moveOut($0) },
                open: { [weak self] in self?.pickConnection(for: .thisWindow) },
                drag: { [weak self] in self?.drag($0, from: $1, to: $2) },
                drop: {
                    StripDrag.current?.drop()
                    StripDrag.current = nil
                }
            )
        ))
        window.setFrame(frame, display: false)

        let toolbar = NSToolbar(identifier: "WorkspaceToolbar2")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        toolbar.centeredItemIdentifiers = [Item.status]
        window.toolbar = toolbar

        followAppearance()
        followTitle()
        followChanges()
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.applyAppearance() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceWindowController is created in code")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.checkFile()
        // Queries may have been added to the folder with another program.
        model.library?.reloadSaved()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let names = WindowWorkspaces.unsaved(in: workspaces.all)
        guard !names.isEmpty else { return true }
        workspaces.showsOverview = false
        if model.unsavedNames.isEmpty, let first = workspaces.all.first(where: { !$0.unsavedNames.isEmpty }) { workspaces.select(first) }
        model.carefully("Close this window and lose the changes?", button: "Close and Discard", losing: names) { [weak self] in self?.window?.close() }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        infoPopover?.close()
        // The workspace goes on in another window.
        for model in workspaces.all where !isHandedOver {
            model.keepAllTexts()
            Task { await model.disconnect() }
        }
        onClose(self)
    }

    // MARK: The workspaces of the window (see WindowWorkspaces.swift)

    /// Closes one workspace, after a question when it has changes. The last one closes the window.
    func close(_ closing: WorkspaceModel, title: String = "Close this workspace and lose the changes?", button: String = "Close and Discard") {
        workspaces.showsOverview = false
        guard workspaces.contains(closing) else {
            // From the overview: it is in another window.
            workspaces.show(closing)
            (NSApp.windows.lazy.compactMap { $0.windowController as? WorkspaceWindowController }.first { $0.workspaces.contains(closing) })?.close(closing)
            return
        }
        let names = closing.unsavedNames
        if !names.isEmpty { workspaces.select(closing) }
        closing.carefully(title, button: button, losing: names) { [weak self] in self?.closeNow([closing]) }
    }

    func closeOthers(than kept: WorkspaceModel) {
        let others = workspaces.all.filter { $0 !== kept }
        workspaces.select(kept)
        kept.carefully("Close the other workspaces and lose their changes?", button: "Close and Discard", losing: WindowWorkspaces.unsaved(in: others)) { [weak self] in
            self?.closeNow(others)
        }
    }

    private func closeNow(_ closing: [WorkspaceModel]) {
        for model in closing {
            guard workspaces.remove(model) else {
                window?.close()
                return
            }
            model.keepAllTexts()
            Task { await model.disconnect() }
        }
    }

    func moveOut(_ model: WorkspaceModel, frame: NSRect? = nil) {
        guard workspaces.remove(model) else { return }
        onMoveOut(model, frame)
    }

    /// Set when the last workspace went to another window: this one closes and leaves the connection open.
    private var isHandedOver = false

    /// Puts a workspace into another window. Without any left, this window closes.
    func give(_ model: WorkspaceModel, to target: WorkspaceWindowController, at index: Int) {
        guard target !== self, workspaces.contains(model) else { return }
        if !workspaces.remove(model) {
            isHandedOver = true
            // Its views let go of the workspace before the other window's take it.
            window?.contentView = NSView()
            window?.close()
        }
        target.workspaces.add(model, at: index)
        target.workspaces.show(model)
    }

    // MARK: Dragging the strip's icons (see StripDrag.swift)

    private func drag(_ model: WorkspaceModel, from start: CGPoint, to point: CGPoint) {
        if StripDrag.current == nil { StripDrag.current = StripDrag(model, in: self, at: screenPoint(start)) }
        StripDrag.current?.move(to: screenPoint(point))
    }

    /// A place in the content, counted from its top left corner, on the screen.
    func screenPoint(_ point: CGPoint) -> NSPoint {
        guard let window, let content = window.contentView else { return .zero }
        let place = NSPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)
        return window.convertPoint(toScreen: content.convert(place, to: nil))
    }

    /// The strip on the screen, under the toolbar.
    var stripFrame: NSRect? {
        guard let window, (model.settings ?? .shared).showsStrip else { return nil }
        let content = window.contentLayoutRect
        return window.convertToScreen(NSRect(x: content.minX, y: content.minY, width: WorkspaceStrip.width, height: content.height))
    }

    func stripIndex(at point: NSPoint, leaving moved: WorkspaceModel?) -> Int {
        let top = screenPoint(.zero).y
        return workspaces.index(at: top - point.y, leaving: moved)
    }

    /// ⇧⌘K: the saved connections, in a sheet of this window.
    @objc func openConnection(_ sender: Any?) { pickConnection(for: .here) }

    private func pickConnection(for place: ConnectionPickerModel.Place) {
        guard let store = connections(), let onOpenConnection else { return }
        workspaces.showsOverview = false
        let asked = model
        let picker = ConnectionPickerModel(store: store, opens: place) { [weak self] connection, place in
            guard let self else { return "" }
            return await onOpenConnection(connection, place, self)
        }
        picker.onDone = { asked.connectionPicker = nil }
        asked.connectionPicker = picker
    }

    @objc func showWorkspaces(_ sender: Any?) { workspaces.openOverview() }

    // MARK: Look

    @objc private func displayOptionsChanged(_ notification: Notification) {
        applyAppearance()
    }

    private var isDark: Bool {
        AppearanceStore.isDark(model.connection.look)
    }

    /// The style of this connection's windows in the appearance that is on now.
    var style: AppStyle {
        appearanceStore.style(for: model.connection.look, dark: isDark)
    }

    private func applyAppearance() {
        window?.appearance = AppearanceStore.mode(of: model.connection.look)?.appearance
        window?.apply(appearanceStore.windowAppearance(for: model.connection.look), tint: style.background.nsColor)
    }

    private func followAppearance() {
        withObservationTracking {
            applyAppearance()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAppearance() }
        }
    }

    private func followTitle() {
        withObservationTracking {
            window?.title = model.windowTitle
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTitle() }
        }
    }

    /// Commit, Preview and Discard in the toolbar follow the changes at once, not only at the next event.
    private func followChanges() {
        withObservationTracking {
            _ = isAvailable(#selector(AppCommands.commitChanges(_:)))
            _ = isAvailable(#selector(AppCommands.discardChanges(_:)))
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.window?.toolbar?.validateVisibleItems()
                self?.followChanges()
            }
        }
    }

    // MARK: Toolbar

    private enum Item {
        static let left = NSToolbarItem.Identifier("left")
        static let connection = NSToolbarItem.Identifier("connection")
        static let commit = NSToolbarItem.Identifier("commit")
        static let safeMode = NSToolbarItem.Identifier("safeMode")
        static let status = NSToolbarItem.Identifier("status")
        static let database = NSToolbarItem.Identifier("database")
        static let sql = NSToolbarItem.Identifier("sql")
        static let reload = NSToolbarItem.Identifier("reload")
        static let metrics = NSToolbarItem.Identifier("metrics")
        static let command = NSToolbarItem.Identifier("command")
        static let panels = NSToolbarItem.Identifier("panels")
        static let notifications = NSToolbarItem.Identifier("notifications")
        static let user = NSToolbarItem.Identifier("user")
        static let connect = NSToolbarItem.Identifier("connect")
        static let workspaces = NSToolbarItem.Identifier("workspaces")
    }

    /// The shield says which level is on: its picture and its tooltip.
    private weak var safeModeItem: NSMenuToolbarItem?

    private func followSafeMode() {
        withObservationTracking {
            let mode = model.connection.safeMode
            safeModeItem?.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: "Safe Mode: \(mode.label)")
            safeModeItem?.toolTip = "Safe mode of this connection: \(mode.label)"
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSafeMode() }
        }
    }

    private var statusWidthConstraint: NSLayoutConstraint?
    private var statusResizeObserver: NSObjectProtocol?
    /// What is left of the toolbar beside the other items, between 240 and 720 points.
    private var statusWidth: CGFloat {
        min(720, max(240, (window?.frame.width ?? 1100) - 722))
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            // The order of the reference app: the status area sits between "SQL File" and the bell.
            Item.left, Item.connection, Item.commit, Item.safeMode, Item.database, Item.sql,
            .flexibleSpace, Item.status, .flexibleSpace,
            Item.notifications, Item.reload, Item.metrics, Item.command, Item.panels,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [Item.connect, Item.workspaces, Item.user, .space]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case Item.left:
            return button(identifier, "Left", "sidebar.left", "Show or hide the item list (⌘0)", #selector(AppCommands.toggleLeftSidebar(_:)))
        case Item.connection:
            return button(identifier, "Connection", "powerplug", "Open a connection (⇧⌘K)", #selector(AppCommands.openConnection(_:)))
        case Item.commit:
            return group(identifier, "Commit", [
                ("Discard", "arrow.uturn.backward", "Discard changes (⇧⌘⌫)", #selector(AppCommands.discardChanges(_:))),
                ("Preview", "eye", "Preview changes (⇧⌘P)", #selector(AppCommands.previewChanges(_:))),
                ("Commit", "checkmark", "Commit changes (⌘S)", #selector(AppCommands.commitChanges(_:))),
            ])
        case Item.safeMode:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Safe Mode"
            item.paletteLabel = "Safe Mode"
            item.toolTip = "Safe mode of this connection"
            item.showsIndicator = true
            safeModeItem = item
            followSafeMode()
            let menu = NSMenu()
            for mode in SafeMode.allCases {
                let entry = menu.addItem(withTitle: mode.label, action: #selector(AppCommands.chooseSafeMode(_:)), keyEquivalent: "")
                entry.representedObject = mode.rawValue
            }
            item.menu = menu
            return item
        case Item.status:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Status"
            item.paletteLabel = "Status"
            let host = NSHostingView(rootView: WindowStatusArea(
                window: workspaces, appearance: appearanceStore,
                // Asked each time: the owner sets `tagColor` after this item is made.
                tagColor: { [weak self] name in self?.tagColor(name) },
                showInfo: { [weak self] in self?.showConnectionInfo(nil) },
                reconnect: { [weak self] in self?.reconnect(nil) }
            ))
            // As wide as the window leaves room for, so the whole text shows where it can.
            host.translatesAutoresizingMaskIntoConstraints = false
            let width = host.widthAnchor.constraint(equalToConstant: statusWidth)
            NSLayoutConstraint.activate([width, host.heightAnchor.constraint(equalToConstant: 26)])
            statusWidthConstraint = width
            if statusResizeObserver == nil {
                statusResizeObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.statusWidthConstraint?.constant = self?.statusWidth ?? 340 }
                }
            }
            item.view = host
            // The status area draws its own capsule: without this the toolbar puts a second one of glass behind it.
            item.isBordered = false
            item.visibilityPriority = .high
            return item
        case Item.database:
            return button(identifier, "Database", "cylinder", "Open a database (⌘K)", #selector(AppCommands.openDatabase(_:)))
        case Item.sql:
            return button(identifier, "SQL File", "text.cursor", "Open a SQL editor (⌘E)", #selector(AppCommands.newQueryTab(_:)))
        case Item.reload:
            return button(identifier, "Reload", "arrow.clockwise", "Reload the workspace (⌘R)", #selector(AppCommands.reloadWorkspace(_:)))
        case Item.metrics:
            return button(identifier, "Metrics", "chart.bar", "Metrics Board", #selector(AppCommands.showMetricsBoard(_:)))
        case Item.command:
            return button(identifier, "Command", "command", "Open Anything (⌘P)", #selector(AppCommands.openAnything(_:)))
        case Item.panels:
            return group(identifier, "Panels", [
                ("Console", "rectangle.bottomthird.inset.filled", "Show or hide the console log (⌃⌘C)", #selector(AppCommands.toggleBottomSidebar(_:))),
                ("Row Detail", "sidebar.right", "Show or hide the row detail (Space)", #selector(AppCommands.toggleRightSidebar(_:))),
            ])
        case Item.notifications:
            return button(identifier, "Notifications", "bell", "Background tasks and notices", #selector(AppCommands.showNotifications(_:)))
        case Item.connect:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Connect"
            item.paletteLabel = "Connect"
            item.toolTip = "Open a database or a connection"
            item.image = NSImage(systemSymbolName: "bolt.horizontal", accessibilityDescription: "Connect")
            item.showsIndicator = true
            let menu = NSMenu()
            menu.addItem(withTitle: "Open a Database...", action: #selector(AppCommands.openDatabase(_:)), keyEquivalent: "k")
            menu.addItem(withTitle: "Open a Connection...", action: #selector(AppCommands.openConnection(_:)), keyEquivalent: "k").keyEquivalentModifierMask = [.command, .shift]
            menu.addItem(withTitle: "Open a Connection in a new Window...", action: #selector(AppCommands.newWorkspace(_:)), keyEquivalent: "n")
            item.menu = menu
            return item
        case Item.workspaces:
            return button(identifier, "Workspaces", "square.grid.2x2", "Show all workspaces (⇧⌘\\)", #selector(AppCommands.showWorkspaces(_:)))
        case Item.user:
            return button(identifier, "User", "person.2", "User management", #selector(AppCommands.showUserManagement(_:)))
        default:
            return nil
        }
    }

    private func button(
        _ identifier: NSToolbarItem.Identifier, _ label: String, _ symbol: String, _ tip: String, _ action: Selector
    ) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = tip
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        // No target: the command goes to the window (see `AppCommands`), and the
        // button is greyed out while nothing can carry it out.
        item.action = action
        return item
    }

    private func group(
        _ identifier: NSToolbarItem.Identifier, _ label: String, _ parts: [(String, String, String, Selector)]
    ) -> NSToolbarItemGroup {
        let group = NSToolbarItemGroup(itemIdentifier: identifier)
        group.label = label
        group.paletteLabel = label
        group.subitems = parts.map { part in
            button(NSToolbarItem.Identifier("\(identifier.rawValue).\(part.0)"), part.0, part.1, part.2, part.3)
        }
        return group
    }

    // MARK: What can be done now

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        item.action.map(isAvailable) ?? true
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return true }
        switch action {
        case #selector(AppCommands.chooseSafeMode(_:)):
            item.state = (item.representedObject as? String) == model.connection.safeMode.rawValue ? .on : .off
        case #selector(AppCommands.chooseStyle(_:)):
            let id = item.representedObject as? String
            item.state = id == appearanceStore.style(for: model.connection.look, dark: false).id
                || id == appearanceStore.style(for: model.connection.look, dark: true).id ? .on : .off
        case #selector(AppCommands.followSystemTheme(_:)):
            item.state = model.connection.look.mode == nil && appearanceStore.mode == .auto ? .on : .off
        case #selector(AppCommands.selectTabAtIndex(_:)):
            return model.activeTabs.indices.contains(item.tag - 1)
        case #selector(AppCommands.exportTables(_:)):
            return !model.exportableItems.isEmpty
        case #selector(AppCommands.copySelectedCells(_:)) where model.currentStructure != nil:
            return model.currentStructure?.currentCell != nil
        case #selector(paste(_:)) where model.currentStructure != nil:
            return model.currentStructure?.isEditable == true
        case #selector(AppCommands.pasteToSelectedCells(_:)) where model.currentStructure != nil:
            return model.currentStructure.map { $0.isEditable && $0.currentCell != nil } ?? false
        case #selector(AppCommands.copySelectedCells(_:)):
            return model.detailGrid.map { !$0.selectedRows.isEmpty && $0.currentColumn != nil } ?? false
        case #selector(paste(_:)):
            return model.detailGrid?.isEditable ?? false
        case #selector(AppCommands.pasteToSelectedCells(_:)):
            return model.detailGrid.map { $0.isEditable && !$0.selectedRows.isEmpty && $0.currentColumn != nil } ?? false
        case #selector(AppCommands.importCSV(_:)), #selector(AppCommands.importJSON(_:)):
            return model.canImportRows
        case #selector(AppCommands.importSQLDump(_:)):
            return model.canImportSQL
        case #selector(AppCommands.exportThisTable(_:)):
            return model.currentGrid.map { !$0.isQueryResult && !$0.columns.isEmpty } ?? false
        case #selector(AppCommands.addRow(_:)):
            // ⌘I adds a row in a table and lays out the SQL in an editor.
            item.title = model.currentQuery != nil ? "Beautify" : model.currentStructure.map { $0.section == .columns ? "Add Column" : "Add Index" } ?? "Add Row"
        case #selector(NSResponder.performTextFinderAction(_:)):
            if item.tag == NSTextFinder.Action.showReplaceInterface.rawValue {
                return model.currentStructure == nil && model.currentGrid?.columns.isEmpty == false
            }
            return item.tag == NSTextFinder.Action.showFindInterface.rawValue && (model.currentStructure != nil || model.detailGrid?.columns.isEmpty == false)
        default:
            break
        }
        return isAvailable(action)
    }

    /// Whether what is in front (the rows or the structure of the table) has changes that wait for Commit.
    private var pendingInFront: Bool {
        if let object = model.currentObject { return object.hasChanges }
        if let definition = model.currentDefinition { return definition.hasChanges }
        if let structure = model.currentStructure { return structure.hasChanges }
        return model.detailGrid?.hasChanges == true
    }

    private func isAvailable(_ action: Selector) -> Bool {
        switch action {
        case #selector(AppCommands.selectNextTab(_:)), #selector(AppCommands.selectPreviousTab(_:)):
            return model.activeTabs.count > 1
        case #selector(AppCommands.selectNextPane(_:)), #selector(AppCommands.selectPreviousPane(_:)):
            return model.isSplit
        case #selector(AppCommands.splitPaneRight(_:)):
            return !model.isSplit
        case #selector(AppCommands.openDatabase(_:)):
            return model.switchesDatabases
        case #selector(AppCommands.showProcessList(_:)):
            return model.listsProcesses
        case #selector(AppCommands.showDiagram(_:)):
            return model.hasDiagram
        case #selector(AppCommands.showMetricsBoard(_:)):
            return model.link == .connected && model.backend?.runner != nil
        case #selector(AppCommands.searchInDatabase(_:)):
            return model.searchesDatabase
        case #selector(AppCommands.goBack(_:)):
            return model.canGoBackInTab
        case #selector(AppCommands.goForward(_:)):
            return model.canGoForwardInTab
        case #selector(AppCommands.jump(_:)):
            return model.currentGrid?.columns.isEmpty == false
        case #selector(AppCommands.toggleQueryResultsPane(_:)):
            return model.currentQuery != nil
        case #selector(AppCommands.deleteSelection(_:)):
            if window?.firstResponder is NSText || isInItemList { return true }
            return model.detailGrid.map { $0.isEditable && !$0.selectedRows.isEmpty } ?? false
        case #selector(AppCommands.showUserManagement(_:)):
            return model.managesUsers
        case #selector(AppCommands.runCurrentQuery(_:)) where model.showsAnything:
            return true
        case #selector(AppCommands.commitChanges(_:)):
            // In an editor ⌘S saves the text.
            return pendingInFront || model.currentQuery != nil || model.hasPendingItemOperations || model.currentDefinition?.canSave == true || model.currentObject?.canSave == true
        case #selector(AppCommands.discardChanges(_:)), #selector(AppCommands.previewChanges(_:)):
            return pendingInFront || model.hasPendingItemOperations
        case #selector(AppCommands.showTableData(_:)):
            return model.currentGrid?.structure != nil || model.currentGrid?.documentView != nil
        case #selector(AppCommands.showTableStructure(_:)):
            return model.currentGrid?.structure != nil
        case #selector(AppCommands.saveAs(_:)):
            return model.currentQuery != nil
        case #selector(AppCommands.addRow(_:)):
            if let structure = model.currentStructure { return structure.isEditable }
            if let query = model.currentQuery { return query.isSQL }
            return model.currentGrid?.isEditable == true
        case #selector(AppCommands.beautifyQuery(_:)), #selector(AppCommands.uglifyQuery(_:)):
            return model.currentQuery?.isSQL == true
        case #selector(AppCommands.toggleLineComment(_:)), #selector(AppCommands.toggleBlockComment(_:)):
            return model.currentQuery != nil
        case #selector(AppCommands.increaseFontSize(_:)):
            return EditorSettings.shared.canIncrease
        case #selector(AppCommands.decreaseFontSize(_:)):
            return EditorSettings.shared.canDecrease
        case #selector(AppCommands.duplicateRows(_:)):
            return model.currentStructure == nil && model.detailGrid?.isEditable == true && model.detailGrid?.selectedRows.isEmpty == false
        case #selector(AppCommands.runCurrentQuery(_:)), #selector(AppCommands.runAllQueries(_:)):
            return model.selectedTab?.kind == .query && model.currentQuery?.isRunning == false
        case #selector(AppCommands.toggleFilterBar(_:)):
            return model.currentStructure == nil && model.currentGrid?.columns.isEmpty == false
        case #selector(AppCommands.reloadCurrentTab(_:)):
            return model.currentGrid != nil || model.currentDefinition != nil || model.currentObject != nil
        case #selector(AppCommands.closeAllTabs(_:)):
            return !model.tabs.isEmpty
        case #selector(AppCommands.reloadWorkspace(_:)):
            return model.link == .connected
        case #selector(AppCommands.reconnect(_:)):
            return model.canConnect
        case #selector(AppCommands.disconnect(_:)):
            return model.link != .notConnected
        default:
            return true
        }
    }

    // MARK: Commands (see `AppCommands`); only the ones that are built

    @objc func toggleLeftSidebar(_ sender: Any?) { model.showsSidebar.toggle() }
    @objc func toggleRightSidebar(_ sender: Any?) { model.showsDetail.toggle() }
    @objc func toggleBottomSidebar(_ sender: Any?) { model.showsConsole.toggle() }
    @objc func toggleConnectionStrip(_ sender: Any?) { model.settings?.showsStrip.toggle() }
    @objc func findItemsInSidebar(_ sender: Any?) { model.focusSidebarSearch() }

    @objc func newTab(_ sender: Any?) { model.newTab(model.settings?.newTabOpens == .empty ? .empty : .query) }
    @objc func newQueryTab(_ sender: Any?) {
        model.newTab(.query)
        // What is typed next goes into the new editor, wherever the keyboard was. The editor is there once the window has drawn it.
        let tab = model.selectedTabID
        Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(20))
                guard let self, let window, model.selectedTabID == tab else { return }
                if PaneFocus.focus(pane: model.activePane, in: window, editorOnly: true) { return }
            }
        }
    }
    @objc func openDatabase(_ sender: Any?) { model.openDatabasePicker() }
    @objc func showProcessList(_ sender: Any?) { model.openProcessList() }
    @objc func showDiagram(_ sender: Any?) { model.openDiagram() }
    @objc func showMetricsBoard(_ sender: Any?) { MetricsWindowController.show(from: model) }
    @objc func searchInDatabase(_ sender: Any?) { model.openDatabaseSearch() }
    @objc func newSQLViewer(_ sender: Any?) { SQLViewerWindows.choose(style: style) }

    /// The bell: the exports and imports of this run of the app, in a popover under the button.
    @objc func showNotifications(_ sender: Any?) {
        if let open = tasksPopover, open.isShown {
            open.close()
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: BackgroundTasksView(tasks: .shared))
        if let list = popover.contentViewController?.view { popover.contentSize = list.fittingSize }
        if let item = sender as? NSToolbarItem ?? window?.toolbar?.items.first(where: { $0.itemIdentifier == Item.notifications }), item.isVisible {
            popover.show(relativeTo: item)
        } else if let content = window?.contentView {
            popover.show(relativeTo: NSRect(x: content.bounds.maxX - 60, y: content.bounds.maxY - 4, width: 1, height: 1), of: content, preferredEdge: .minY)
        }
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { popover.contentViewController?.view.window?.level = DebugDriver.hiddenLevel }
        #endif
        tasksPopover = popover
    }

    @objc func goBack(_ sender: Any?) { model.goBackInTab() }
    @objc func goForward(_ sender: Any?) { model.goForwardInTab() }
    @objc func jump(_ sender: Any?) { model.currentGrid?.openJumpBar() }
    @objc func toggleQueryResultsPane(_ sender: Any?) { model.currentQuery?.showsResults.toggle() }

    /// "Edit > Delete" (⌘⌫): the selected text of a field, or the selected rows of the grid.
    /// The item list has the keyboard: the only table of the window's left side.
    var isInItemList: Bool {
        guard model.showsSidebar, model.sidebarMode == .items, model.rowSearch == nil, !model.selectedItemIDs.isEmpty,
              let table = window?.firstResponder as? NSTableView, !(table is GridTableView)
        else { return false }
        return table.convert(table.bounds, to: nil).minX < 60 + WorkspaceStrip.width
    }

    @objc func deleteSelection(_ sender: Any?) {
        if let text = window?.firstResponder as? NSText {
            text.delete(sender)
        } else if isInItemList {
            model.askSelected(.delete)
        } else if let grid = model.detailGrid, grid.isEditable, !grid.selectedRows.isEmpty {
            if let documents = grid.documentView, documents.shown != .data { documents.deleteSelection() } else { grid.deleteSelectedRows() }
        }
    }
    @objc func showUserManagement(_ sender: Any?) { model.openUserManagement() }

    /// The commands Open Anything offers: those that something in this window answers now.
    private static let anythingCommands: [AnythingCommand] = [
        AnythingCommand("Open a Connection...", "⇧⌘K", #selector(AppCommands.openConnection(_:))),
        AnythingCommand("Open a Database...", "⌘K", #selector(AppCommands.openDatabase(_:))),
        AnythingCommand("Workspace Overview", "⇧⌘\\", #selector(AppCommands.showWorkspaces(_:))),
        AnythingCommand("Diagram", "", #selector(AppCommands.showDiagram(_:))),
        AnythingCommand("Metrics Board", "", #selector(AppCommands.showMetricsBoard(_:))),
        AnythingCommand("New SQL Query", "⌘E", #selector(AppCommands.newQueryTab(_:))),
        AnythingCommand("Close All Tabs", "", #selector(AppCommands.closeAllTabs(_:))),
        AnythingCommand("Reload Workspace", "⌘R", #selector(AppCommands.reloadWorkspace(_:))),
        AnythingCommand("Reconnect", "⇧⌘R", #selector(AppCommands.reconnect(_:))),
        AnythingCommand("Disconnect", "", #selector(AppCommands.disconnect(_:))),
        AnythingCommand("Edit Connection...", "", #selector(AppCommands.editConnection(_:))),
        AnythingCommand("User Management", "", #selector(AppCommands.showUserManagement(_:))),
        AnythingCommand("Cancel Running Queries (Process List)", "⌘.", #selector(AppCommands.showProcessList(_:))),
        AnythingCommand("Sync Database", "", #selector(AppCommands.syncDatabase(_:))),
        AnythingCommand("Schedule Task History", "", #selector(AppCommands.showTaskHistory(_:))),
        AnythingCommand("MCP Server", "", #selector(AppCommands.showMCPServer(_:))),
        AnythingCommand("MCP Activity", "", #selector(AppCommands.showMCPActivity(_:))),
        AnythingCommand("Backup...", "", #selector(AppCommands.backupDatabase(_:))),
        AnythingCommand("Restore...", "", #selector(AppCommands.restoreDatabase(_:))),
        AnythingCommand("Customize Toolbar…", "", #selector(NSWindow.runToolbarCustomizationPalette(_:))),
        AnythingCommand("Preferences…", "⌘,", #selector(AppCommands.showPreferences(_:))),
        AnythingCommand("Check for Updates...", "", #selector(AppCommands.checkForUpdates(_:))),
    ]

    @objc func openAnything(_ sender: Any?) {
        if model.showsAnything {
            model.closeAnything()
            return
        }
        model.onCommand = { [weak self] action in
            // After the panel is gone, so the command meets the window as it was.
            DispatchQueue.main.async {
                self?.window?.makeFirstResponder(nil)
                NSApp.sendAction(action, to: nil, from: nil)
            }
        }
        let commands = Self.anythingCommands.filter { command in
            guard let target = NSApp.target(forAction: command.action, to: nil, from: nil) else { return false }
            if target as AnyObject === self { return isAvailable(command.action) }
            return true
        }
        model.openAnything(commands: commands)
    }
    @objc func splitPaneRight(_ sender: Any?) { model.splitPaneRight() }
    @objc func selectNextPane(_ sender: Any?) { selectOtherPane() }
    @objc func selectPreviousPane(_ sender: Any?) { selectOtherPane() }

    private func selectOtherPane() {
        guard let window, model.isSplit else { return }
        model.selectOtherPane()
        PaneFocus.focus(pane: model.activePane, in: window)
    }

    @objc func selectNextTab(_ sender: Any?) { model.selectNextTab() }
    @objc func selectPreviousTab(_ sender: Any?) { model.selectPreviousTab() }

    @objc func selectTabAtIndex(_ sender: Any?) {
        if let item = sender as? NSMenuItem {
            model.selectTab(number: item.tag)
        }
    }

    /// Closes the current tab; with no tab left, the window.
    @objc func closeTab(_ sender: Any?) {
        if model.selectedTabID != nil {
            model.closeCurrentTab()
        } else {
            window?.performClose(sender)
        }
    }

    @objc func chooseSafeMode(_ sender: Any?) {
        if let raw = (sender as? NSMenuItem)?.representedObject as? String, let mode = SafeMode(rawValue: raw) {
            Task { await model.requestSafeMode(mode) }
        }
    }

    @objc func chooseStyle(_ sender: Any?) {
        if let id = (sender as? NSMenuItem)?.representedObject as? String, let style = appearanceStore.themes.style(id) {
            // The theme shows at once: a dark one also while macOS is light, but only for this connection.
            let changes = style.isDark != isDark
            model.setStyle(style)
            if changes { model.setAppearance(style.isDark ? "dark" : "light") }
        }
    }

    @objc func followSystemTheme(_ sender: Any?) {
        model.setAppearance(nil)
        appearanceStore.mode = .auto
    }

    @objc func reloadWorkspace(_ sender: Any?) {
        model.reload(items: true)
    }

    @objc func closeAllTabs(_ sender: Any?) { model.closeAllTabs() }

    /// Edit > Find > Find… (⌘F) on a table tab shows or hides the filter bar, as in TablePlus.
    @objc override func performTextFinderAction(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag
        // ⌥⌘F outside an editor: the columns to show.
        if tag == NSTextFinder.Action.showReplaceInterface.rawValue, model.currentStructure == nil, let grid = model.currentGrid, !grid.columns.isEmpty {
            grid.showsColumnChooser = true
            return
        }
        guard tag == NSTextFinder.Action.showFindInterface.rawValue else { return }
        if let structure = model.currentStructure {
            structure.focusSearch()
            return
        }
        if let documents = model.currentGrid?.documentView, documents.shown != .data { return documents.focusSearch() }
        // A result has no filters: ⌘F searches in its rows.
        if model.currentGrid == nil, let result = model.currentQuery?.shownGrid { return result.find.isShown ? result.find.close() : result.find.open() }
        model.currentGrid?.toggleFilterBar()
    }

    @objc func runCurrentQuery(_ sender: Any?) {
        // ⌘↩ in Open Anything opens the picked table in a tab of its own.
        if model.showsAnything {
            model.openAnythingSelection(inNewTab: true)
            return
        }
        guard let query = model.currentQuery else { return }
        Task { await query.run(.current) }
    }

    @objc func runAllQueries(_ sender: Any?) {
        guard let query = model.currentQuery else { return }
        Task { await query.run(.all) }
    }

    @objc func openFile(_ sender: Any?) {
        Task {
            if let url = await chooseFile(saveAs: nil) {
                model.openFile(url)
            }
        }
    }

    @objc func openRecentFile(_ sender: Any?) {
        if let url = (sender as? NSMenuItem)?.representedObject as? URL { model.openFile(url) }
    }

    @objc func saveAs(_ sender: Any?) {
        guard let query = model.currentQuery else { return }
        let name = query.fileURL?.lastPathComponent ?? "\(model.selectedTab?.title ?? "Query").sql"
        Task {
            if let url = await chooseFile(saveAs: name) {
                model.save(query, to: url)
            }
        }
    }

    /// Asks for a `.sql` file: to save under `name`, or to open when `name` is `nil`.
    private func chooseFile(saveAs name: String?) async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() {
            return url
        }
        #endif
        let sql = UTType(filenameExtension: "sql") ?? .plainText
        let panel: NSSavePanel
        if let name {
            panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.allowedContentTypes = [sql]
        } else {
            let open = NSOpenPanel()
            open.allowsMultipleSelection = false
            open.canChooseDirectories = false
            open.allowedContentTypes = [sql, .plainText]
            panel = open
        }
        guard let window else { return await panel.begin() == .OK ? panel.url : nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }

    /// File > Export > Export Tables... (⇧⌘E)
    @objc func exportTables(_ sender: Any?) {
        model.exportTables()
    }

    // The grid answers these itself while it has the keyboard. Here they reach the table in the front tab
    // when the keyboard is elsewhere in the window, for example right after a commit.

    /// Edit > Copy Selected Cells (⇧⌘C)
    @objc func copySelectedCells(_ sender: Any?) {
        if let structure = model.currentStructure {
            guard let cell = structure.currentCell else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(structure.copyText(cellsFor: cell), forType: .string)
            return
        }
        guard let grid = model.detailGrid else { return }
        do {
            if let text = try grid.selectedCellsText() {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        } catch {
            grid.editProblem = error.localizedDescription
        }
    }

    /// Edit > Paste (⌘V): the clipboard's lines as new rows of the table in front.
    @objc func paste(_ sender: Any?) {
        if let structure = model.currentStructure {
            structure.pasteRows(NSPasteboard.general.string(forType: .string) ?? "")
            return
        }
        guard let grid = model.detailGrid else { return }
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            grid.pasteRows(text)
        } else {
            grid.editProblem = "The clipboard holds no text to paste."
        }
    }

    /// Edit > Paste to Selected Cells (⇧⌘V)
    @objc func pasteToSelectedCells(_ sender: Any?) {
        if let structure = model.currentStructure {
            guard let cell = structure.currentCell else { return }
            structure.paste(NSPasteboard.general.string(forType: .string) ?? "", into: cell)
            return
        }
        guard let grid = model.detailGrid else { return }
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            grid.pasteToSelectedCells(text)
        } else {
            grid.editProblem = "The clipboard holds no text to paste."
        }
    }

    /// File > Import > From CSV...
    @objc func importCSV(_ sender: Any?) {
        model.startImport(.csv)
    }

    /// File > Import > From JSON...
    @objc func importJSON(_ sender: Any?) {
        model.startImport(.json)
    }

    /// File > Import > From SQL Dump...
    @objc func importSQLDump(_ sender: Any?) {
        model.startImport(.sqlDump)
    }

    /// File > Export > Export this Table with Column Selection...
    @objc func exportThisTable(_ sender: Any?) {
        model.currentGrid?.startExport(.table)
    }

    @objc func commitChanges(_ sender: Any?) {
        // Tables marked in the item list are deleted or emptied by Commit, whatever tab is in front.
        if model.hasPendingItemOperations {
            Task { await model.commitItemOperations() }
            if model.currentQuery != nil { return }
        }
        if model.currentQuery != nil {
            // The changed rows of the result in front go first; without any, ⌘S saves the text.
            if let grid = model.detailGrid, grid.hasChanges {
                window?.makeFirstResponder(nil)
                Task { await grid.commitChanges() }
                return
            }
            if !model.saveCurrentQuery() { saveAs(sender) }
            return
        }
        if let object = model.currentObject {
            Task { await object.commit() }
            return
        }
        // A cell still being edited is finished first, so its text is part of the commit.
        if let definition = model.currentDefinition {
            Task { await definition.save() }
            return
        }
        // The text of a document is taken over by the commit itself and keeps the keyboard.
        if model.currentGrid?.shownRows != .json { window?.makeFirstResponder(nil) }
        if let structure = model.currentStructure {
            Task { await structure.commit() }
        } else if let grid = model.currentGrid {
            Task { await grid.commitChanges() }
        }
    }

    @objc func discardChanges(_ sender: Any?) {
        window?.makeFirstResponder(nil)
        model.discardItemOperations()
        if let object = model.currentObject {
            object.discard()
        } else if let definition = model.currentDefinition {
            definition.discard()
        } else if let structure = model.currentStructure {
            structure.discard()
        } else if let grid = model.detailGrid, grid.hasChanges, let window {
            let alert = NSAlert()
            alert.messageText = grid.changeCount == 1 ? "Discard the changes of 1 row?" : "Discard the changes of \(grid.changeCount) rows?"
            alert.informativeText = "They are not in the database yet and cannot be brought back."
            alert.addButton(withTitle: "Discard")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { answer in
                guard answer == .alertFirstButtonReturn else { return }
                Task {
                    grid.discardChanges()
                    await grid.reload()
                }
            }
        } else {
            model.detailGrid?.discardChanges()
        }
    }

    @objc func previewChanges(_ sender: Any?) {
        window?.makeFirstResponder(nil)
        if model.hasPendingItemOperations {
            model.previewItemOperations()
        } else if let object = model.currentObject {
            object.showPreview()
        } else if let structure = model.currentStructure {
            structure.showPreview()
        } else {
            model.detailGrid?.previewChanges()
        }
    }

    @objc func addRow(_ sender: Any?) {
        if let query = model.currentQuery {
            query.perform(.beautify)
        } else if let structure = model.currentStructure {
            structure.add()
        } else {
            model.currentGrid?.addRowInView()
        }
    }

    @objc func showTableData(_ sender: Any?) { model.showStructure(false) }
    @objc func showTableStructure(_ sender: Any?) { model.showStructure(true) }

    @objc func beautifyQuery(_ sender: Any?) { model.currentQuery?.perform(.beautify) }
    @objc func uglifyQuery(_ sender: Any?) { model.currentQuery?.perform(.uglify) }
    @objc func toggleLineComment(_ sender: Any?) { model.currentQuery?.perform(.toggleLineComment) }
    @objc func toggleBlockComment(_ sender: Any?) { model.currentQuery?.perform(.toggleBlockComment) }
    @objc func increaseFontSize(_ sender: Any?) { EditorSettings.shared.increaseFontSize() }
    @objc func decreaseFontSize(_ sender: Any?) { EditorSettings.shared.decreaseFontSize() }

    @objc func duplicateRows(_ sender: Any?) {
        model.detailGrid?.duplicateSelectedRows()
    }

    @objc func toggleFilterBar(_ sender: Any?) {
        // ⌘F looks in the Json and Tree views; the filter bar has its button there.
        if let documents = model.currentGrid?.documentView, documents.shown != .data { return documents.focusSearch() }
        model.currentGrid?.toggleFilterBar()
    }

    @objc func reloadCurrentTab(_ sender: Any?) {
        model.reload(items: false)
    }

    @objc func reconnect(_ sender: Any?) {
        let model = model
        Task { await model.connect() }
    }

    @objc func viewUsingEncoding(_ sender: Any?) {
        let model = model, encoding = (sender as? NSMenuItem)?.representedObject as? String
        Task { await model.view(using: encoding) }
    }

    @objc func disconnect(_ sender: Any?) {
        infoPopover?.close()
        close(model, title: "Disconnect and lose the changes?", button: "Disconnect and Discard")
    }

    @objc func editConnection(_ sender: Any?) {
        infoPopover?.close()
        onEditConnection(model.connection.id)
    }

    @objc func showConnectionInfo(_ sender: Any?) {
        if let open = infoPopover, open.isShown {
            open.close()
            return
        }
        guard let anchor = statusItem else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: ConnectionInfoView(
            model: model, appearance: appearanceStore,
            edit: { [weak self] in self?.editConnection(nil) },
            reconnect: { [weak self] in self?.reconnect(nil) },
            disconnect: { [weak self] in self?.disconnect(nil) }
        ))
        // The size first: a popover that learns it once it is open grows upwards, over the title.
        if let form = popover.contentViewController?.view { popover.contentSize = form.fittingSize }
        popover.show(relativeTo: anchor)
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { popover.contentViewController?.view.window?.level = DebugDriver.hiddenLevel }
        #endif
        infoPopover = popover
    }

    private var statusItem: NSToolbarItem? { window?.toolbar?.items.first { $0.itemIdentifier == Item.status } }

    /// Whether a place in the window is on the title in the toolbar.
    fileprivate func isOnTitle(_ point: NSPoint) -> Bool {
        guard let view = statusItem?.view, view.window === window else { return false }
        return view.convert(view.bounds, to: nil).contains(point)
    }
}

/// The workspace window. It adds the one key of the toolbar that has no menu item.
final class WorkspaceWindow: NSWindow {
    /// The title in the toolbar is a button; dragging it moves the window like the empty space beside it.
    /// Without a drag the title gets its click once the button is up.
    private func pressTitle(_ event: NSEvent) {
        while let next = nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp {
                super.sendEvent(event)
                super.sendEvent(next)
                return
            }
            if hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) >= 3 {
                performDrag(with: event)
                return
            }
        }
    }

    /// ⌥⌫ in the item list empties the selected tables; the list itself makes nothing of the key.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 51, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .option,
           let controller = windowController as? WorkspaceWindowController, controller.isInItemList {
            controller.model.askSelected(.truncate)
            return
        }
        if event.type == .leftMouseDown, let controller = windowController as? WorkspaceWindowController, controller.isOnTitle(event.locationInWindow) {
            return pressTitle(event)
        }
        // An icon of the strip can be taken from a window behind the front one with the first press.
        if event.type == .leftMouseDown, !isKeyWindow, NSApp.isActive, attachedSheet == nil,
           let strip = (windowController as? WorkspaceWindowController)?.stripFrame, strip.contains(convertPoint(toScreen: event.locationInWindow)) {
            makeKeyAndOrderFront(nil)
        }
        guard let model = (windowController as? WorkspaceWindowController)?.model else { return super.sendEvent(event) }
        if event.type == .keyDown, opensFromItemList(event) { return }
        guard model.isSplit else { return super.sendEvent(event) }
        // With two panes, a click in one makes it the active one, before the click does its own work.
        let clicks = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        if clicks, let pane = PaneFocus.pane(at: event.locationInWindow, in: self) { model.activate(pane: pane) }
        super.sendEvent(event)
        guard clicks || event.type == .keyDown, model.isSplit, let keyboard = PaneFocus.paneOfKeyboard(in: self), keyboard != model.activePane else { return }
        if clicks {
            // The click was on something that takes no keys: they may not go on to the other pane.
            PaneFocus.focus(pane: model.activePane, in: self)
        } else {
            model.activate(pane: keyboard)
        }
    }

    /// Space in the item list opens the selected item, to stay. Elsewhere it is the menu's key for the right sidebar.
    private func opensFromItemList(_ event: NSEvent) -> Bool {
        guard event.keyCode == 49, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              let controller = windowController as? WorkspaceWindowController, controller.isInItemList
        else { return false }
        return controller.model.openSelectedItems()
    }

    /// The column's (or the operator's) button in the filter line whose field has the keyboard.
    func filterPopup(second: Bool) -> NSPopUpButton? {
        guard let field = (firstResponder as? NSTextView)?.delegate as? NSView, let content = contentView else { return nil }
        let at = field.convert(field.bounds, to: nil)
        func buttons(_ view: NSView) -> [NSPopUpButton] { (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
        let line = buttons(content).map { ($0, $0.convert($0.bounds, to: nil)) }
            .filter { abs($0.1.midY - at.midY) < 8 && $0.1.maxX <= at.minX + 2 }
            .sorted { $0.1.minX < $1.1.minX }
        return line.count > (second ? 1 : 0) ? line[second ? 1 : 0].0 : nil
    }

    /// Space and the arrow keys on the rows of a structure, while no field has the keyboard.
    override func keyDown(with event: NSEvent) {
        let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if keys.isEmpty, firstResponder === self, let controller = windowController as? WorkspaceWindowController,
           let structure = controller.model.currentStructure {
            switch event.keyCode {
            case 49: return controller.toggleRightSidebar(nil)
            case 125: return structure.pickNext(1)
            case 126: return structure.pickNext(-1)
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if opensFromItemList(event) { return true }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.charactersIgnoringModifiers == "e" {
            // ⌘E: a SQL editor tab, as the toolbar's "SQL File" button.
            return NSApp.sendAction(#selector(AppCommands.newQueryTab(_:)), to: nil, from: self)
        }
        let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // ⇧⌘\: the menu does not know the key once Shift has made it "|".
        if keys == [.command, .shift], ["|", "\\"].contains(event.charactersIgnoringModifiers ?? "") {
            return NSApp.sendAction(#selector(AppCommands.showWorkspaces(_:)), to: windowController, from: self)
        }
        // ⌃G: the second key of the jump bar.
        if keys == .control, event.charactersIgnoringModifiers?.lowercased() == "g",
           let grid = (windowController as? WorkspaceWindowController)?.model.currentGrid, !grid.columns.isEmpty {
            grid.openJumpBar()
            return true
        }
        // ⌘Z and ⇧⌘Z in the Json and Tree views, also when nothing in the window has the keyboard.
        if keys == .command || keys == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z", !(firstResponder is NSText),
           let grid = (windowController as? WorkspaceWindowController)?.model.currentGrid, grid.shownRows != .data {
            keys == .command ? grid.undo() : grid.redo()
            return true
        }
        // ⌘⌫ in the item list.
        if keys == .command, event.keyCode == 51, let controller = windowController as? WorkspaceWindowController, controller.isInItemList {
            controller.model.askSelected(.delete)
            return true
        }
        // The keys of a filter line, while one of its fields has the keyboard.
        if keys.contains(.command), firstResponder is NSTextView,
           let grid = (windowController as? WorkspaceWindowController)?.model.currentGrid, grid.showsFilterBar, grid.keyboardLineID != nil {
            let letter = event.charactersIgnoringModifiers?.lowercased()
            let key: TableGridModel.FilterKey? = switch (keys, event.keyCode) {
            case ([.command], 123): .columns
            case ([.command], 124): .operators
            case ([.command], 126): .previous
            case ([.command], 125): .next
            case ([.command], 36): .applyAll
            case ([.command, .shift], 36): .applyAny
            case ([.command], _) where letter == "i": .clone
            case ([.command, .shift], _) where letter == "i": .remove
            case ([.command], _) where letter == "b": .toggle
            default: nil
            }
            if key == .columns || key == .operators {
                if let popup = filterPopup(second: key == .operators) { popup.performClick(nil) }
                return true
            }
            if let key {
                Task { await grid.filterKey(key) }
                return true
            }
        }
        if keys == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "i" {
            // ⇧⌘I: Uglify, in an editor.
            if NSApp.sendAction(#selector(AppCommands.uglifyQuery(_:)), to: nil, from: self) { return true }
        }
        // ⌘↩ with the keyboard in a data grid is the Quick Look Editor of the current cell, not a run key.
        if keys == .command, event.keyCode == 36, let grid = firstResponder as? GridTableView, grid.performKeyEquivalent(with: event) {
            return true
        }
        // Run Current Query and Run All Queries (⌘↩ and ⇧⌘↩ unless changed in Preferences > Keymap) are taken here:
        // the menu cannot tell Return with Shift from Return without it.
        if let pressed = Shortcut(event: event) {
            for action in [KeyAction.runCurrentQuery, .runAllQueries] where KeymapStore.shared.shortcut(for: action) == pressed {
                if NSApp.sendAction(action.selector, to: nil, from: self) { return true }
            }
            // Return with ⌘ that is no longer a run key is taken and does nothing, so the menu cannot guess the other one.
            let runs = [KeyAction.runCurrentQuery, .runAllQueries].compactMap { KeymapStore.shared.shortcut(for: $0) }
            if pressed.key == "\r", pressed.flags == .command || pressed.flags == [.command, .shift], !runs.contains(pressed),
               runs.contains(where: { $0.key == "\r" }) || firstResponder is NSTextView {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
